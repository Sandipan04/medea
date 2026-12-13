import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../catalog/catalog_models.dart';
import '../catalog/catalog_repository.dart';
import '../config/integrations_config.dart';
import '../metadata/anilist_client.dart';
import '../metadata/metadata_models.dart';
import '../metadata/tmdb_client.dart';
import '../s3/s3_client.dart';
import '../sources/local_override_store.dart';
import '../sources/source_models.dart';
import '../sources/source_registry.dart';

/// Resolves metadata search and persistence across every source kind.
///
/// * A [MedeaServerSource] prefers the server's `/api/metadata/search` proxy and
///   only falls back to the global TMDB token when the proxy is unavailable.
/// * [RawS3Source] and [LocalFolderSource] use the single app-wide
///   [IntegrationsConfig].
///
/// Edits persist per source: Medea servers via `POST /api/catalog/items` (admin
/// only), raw S3 straight into `meta/catalog.json` on that bucket, and local
/// folders into `<appSupportDir>/medea/local_overrides.json`.
/// Stores any external `http(s)://` poster/backdrop URLs in the `*Key` fields.
///
/// Sources that persist only keys (a Medea server mints image URLs from keys and
/// passes `http(s)://` keys straight through) keep the freshly fetched artwork
/// after a catalog refresh instead of losing it. Real object keys are preserved
/// and the original `posterUrl`/`backdropUrl` remain populated as well.
MediaItem keyifyExternalImages(MediaItem item) {
  final rawPosterKey = item.posterKey;
  final hasPosterKey = rawPosterKey != null && rawPosterKey.isNotEmpty;
  final rawBackdropKey = item.backdropKey;
  final hasBackdropKey = rawBackdropKey != null && rawBackdropKey.isNotEmpty;

  final posterKey = hasPosterKey ? rawPosterKey : item.posterUrl;
  final backdropKey = hasBackdropKey ? rawBackdropKey : item.backdropUrl;
  if (posterKey == item.posterKey && backdropKey == item.backdropKey) {
    return item;
  }
  return item.copyWith(posterKey: posterKey, backdropKey: backdropKey);
}

class MetadataService {
  MetadataService({
    required this.runtime,
    required this.integrations,
    this.localOverrideStore,
    this.cacheDirectory,
  });

  final SourceRuntime runtime;
  final IntegrationsConfig integrations;
  final LocalOverrideStore? localOverrideStore;
  final Directory? cacheDirectory;

  /// Searches external metadata for [query].
  ///
  /// Returns an empty list for an empty query or when no provider is available.
  Future<List<MetadataSearchResult>> search({
    required String? sourceId,
    required String query,
    required bool isTv,
    bool anilist = false,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      return const <MetadataSearchResult>[];
    }

    // A Medea server proxies metadata itself; fall back to TMDB if it cannot.
    final entry = sourceId == null ? null : runtime.registry.byId(sourceId);
    if (!anilist && entry is MedeaServerSource) {
      final client = runtime.serverFor(entry.id);
      if (client != null) {
        try {
          final results = await client.metadataSearch(
            trimmed,
            isTv: isTv,
            sourceId: entry.id,
          );
          if (results.isNotEmpty) {
            return results;
          }
        } catch (error) {
          debugPrint(
            'MetadataService: server proxy failed, falling back: $error',
          );
        }
      }
    }

    if (anilist) {
      final client = AniListClient();
      try {
        return await client.searchAnime(trimmed);
      } catch (error) {
        debugPrint('MetadataService: AniList search failed: $error');
        return const <MetadataSearchResult>[];
      } finally {
        client.dispose();
      }
    }

    if (!integrations.hasTmdb) {
      return const <MetadataSearchResult>[];
    }
    final client = TmdbClient(readToken: integrations.tmdbReadToken!);
    try {
      return await client.search(trimmed, isTv: isTv);
    } catch (error) {
      debugPrint('MetadataService: TMDB search failed: $error');
      return const <MetadataSearchResult>[];
    } finally {
      client.dispose();
    }
  }

  /// Fetches per-episode metadata for [item]'s [seasonNumber] from the best
  /// available provider.
  ///
  /// * Anime with an `anilistId` resolves through AniList's streaming episode
  ///   list.
  /// * Otherwise a `tmdbId` plus a configured TMDB token resolves through
  ///   `/tv/{id}/season/{season}`.
  ///
  /// Returns an empty list when no provider/id is available.
  Future<List<EpisodeMetadata>> fetchEpisodeDetails(
    MediaItem item, {
    required int seasonNumber,
  }) async {
    final anilistId = item.anilistId;
    final preferAniList =
        anilistId != null &&
        (item.libraryId == 'anime' || item.tmdbId == null);
    if (preferAniList) {
      final client = AniListClient();
      try {
        return await client.fetchStreamingEpisodes(anilistId);
      } catch (error) {
        debugPrint('MetadataService: AniList episode lookup failed: $error');
      } finally {
        client.dispose();
      }
    }

    final tmdbId = item.tmdbId;
    if (tmdbId != null && integrations.hasTmdb) {
      final client = TmdbClient(readToken: integrations.tmdbReadToken!);
      try {
        return await client.fetchSeasonDetails(
          tvId: tmdbId,
          seasonNumber: seasonNumber,
        );
      } catch (error) {
        debugPrint('MetadataService: TMDB season lookup failed: $error');
      } finally {
        client.dispose();
      }
    }

    return const <EpisodeMetadata>[];
  }
  ///
  /// When [sourceId] is unknown, the owning source is inferred from
  /// [MediaItem.sourceType] so a locally edited item still lands in the right
  /// place.
  Future<MediaItem> saveItem({
    required String? sourceId,
    required MediaItem item,
  }) async {
    final entry = _resolveEntry(sourceId, item.sourceType);

    if (entry is MedeaServerSource) {
      if (!entry.isAdmin) {
        throw StateError('Only an admin can edit server metadata.');
      }
      final client = runtime.serverFor(entry.id);
      if (client == null) {
        throw StateError('The Medea server is not reachable.');
      }
      // The server persists only the key fields and mints image URLs from them
      // (passing `http(s)://` keys straight through). There is no admin image
      // upload endpoint, so store any newly fetched external URL in the key so
      // it survives every catalog refresh instead of vanishing.
      final normalized = keyifyExternalImages(item);
      await client.saveCatalogItem(normalized, sourceId: entry.id);
      return normalized.copyWith(sourceId: entry.id);
    }

    if (entry is RawS3Source) {
      final s3 = runtime.s3For(entry.id);
      // Best-effort: upload newly fetched external posters/backdrops into the
      // item folder so they live alongside the media. When upload is not
      // possible (missing folder / network error) the `https://` URL is kept in
      // the catalog document as a durable fallback.
      final persisted = await _uploadExternalImages(item, s3);
      final repository = CatalogRepository(
        s3: s3,
        cacheDirectory: await _cacheDirFor(entry.id),
      );
      final catalog = await repository.loadCatalog();
      final items = <MediaItem>[
        for (final existing in catalog.items)
          existing.id == persisted.id ? persisted : existing,
      ];
      if (!items.any((existing) => existing.id == persisted.id)) {
        items.add(persisted);
      }
      await repository.saveCatalog(catalog.copyWith(items: items));
      return persisted.copyWith(sourceId: entry.id);
    }

    // Local folders (and any unknown source) persist as an override file.
    final store = localOverrideStore ?? LocalOverrideStore();
    await store.saveOverride(item);
    return entry == null ? item : item.copyWith(sourceId: entry.id);
  }

  /// Stores any external `http(s)://` poster/backdrop URLs in the key fields so
  /// a server that only persists keys keeps the image after a refresh.
  MediaItem _keyifyExternalImages(MediaItem item) => keyifyExternalImages(item);

  /// Uploads external `http(s)://` posters/backdrops into the item folder,
  /// falling back to the URL (stored in the key) when the upload is impossible.
  Future<MediaItem> _uploadExternalImages(
    MediaItem item,
    S3Client? s3,
  ) async {
    final folder = _itemFolder(item);
    if (s3 == null || folder == null || folder.isEmpty) {
      return _keyifyExternalImages(item);
    }
    var result = item;
    result = await _maybeUpload(
      result,
      s3,
      folder,
      isPoster: true,
    );
    result = await _maybeUpload(
      result,
      s3,
      folder,
      isPoster: false,
    );
    // Anything we could not upload falls back to a durable URL-in-key record.
    return _keyifyExternalImages(result);
  }

  Future<MediaItem> _maybeUpload(
    MediaItem item,
    S3Client s3,
    String folder, {
    required bool isPoster,
  }) async {
    final url = isPoster ? item.posterUrl : item.backdropUrl;
    if (url == null || !_isHttpUrl(url)) {
      return item;
    }
    final existingKey = isPoster ? item.posterKey : item.backdropKey;
    if (existingKey != null &&
        existingKey.isNotEmpty &&
        !_isHttpUrl(existingKey)) {
      // Already points at a real object; nothing to do.
      return item;
    }
    try {
      final bytes = await _downloadImage(url);
      if (bytes == null || bytes.isEmpty) {
        return item;
      }
      final key = '$folder/${isPoster ? 'poster' : 'backdrop'}.jpg';
      await s3.putObject(key, bytes, contentType: 'image/jpeg');
      return isPoster
          ? item.copyWith(posterKey: key, posterUrl: null)
          : item.copyWith(backdropKey: key, backdropUrl: null);
    } catch (error) {
      debugPrint('MetadataService: image upload failed: $error');
      return item;
    }
  }


  /// The per-item folder that holds `poster.jpg`/`backdrop.jpg`.
  ///
  /// * Movies: the folder of the video key.
  /// * Series/anime: the folder of the first episode, walking up out of a
  ///   `season-<NN>` subfolder when present.
  String? _itemFolder(MediaItem item) {
    String? key = item.storageKey;
    if (key == null || key.isEmpty) {
      for (final episode in item.episodes) {
        if (episode.storageKey.isNotEmpty) {
          key = episode.storageKey;
          break;
        }
      }
    }
    if (key == null || key.isEmpty) {
      return null;
    }
    var folder = _dirname(key);
    final last = folder.split('/').last;
    if (last.startsWith('season-')) {
      folder = _dirname(folder);
    }
    return folder;
  }

  static String _dirname(String path) {
    final index = path.lastIndexOf('/');
    return index <= 0 ? '' : path.substring(0, index);
  }

  static bool _isHttpUrl(String value) {
    return value.startsWith('http://') || value.startsWith('https://');
  }

  Future<Uint8List?> _downloadImage(String url) async {
    try {
      final response = await http.get(Uri.parse(url));
      if (response.statusCode != 200 || response.bodyBytes.isEmpty) {
        return null;
      }
      return response.bodyBytes;
    } catch (error) {
      debugPrint('MetadataService: failed to download image: $error');
      return null;
    }
  }

  MediaSourceEntry? _resolveEntry(String? sourceId, MediaSourceType type) {
    if (sourceId != null) {
      final entry = runtime.registry.byId(sourceId);
      if (entry != null) {
        return entry;
      }
    }
    final candidates = switch (type) {
      MediaSourceType.medeaServer => runtime.serverSources,
      MediaSourceType.rawS3 => runtime.rawS3Sources,
      MediaSourceType.local => runtime.localSources,
    };
    return candidates.isEmpty ? null : candidates.first;
  }

  Future<Directory> _cacheDirFor(String sourceId) async {
    final base = cacheDirectory;
    if (base != null) {
      return Directory('${base.path}/sources/$sourceId');
    }
    final support = await getApplicationSupportDirectory();
    return Directory('${support.path}/medea/sources/$sourceId');
  }
}
