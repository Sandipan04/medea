import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../s3/s3_client.dart';
import '../sources/source_models.dart';
import '../sources/source_registry.dart';
import 'catalog_models.dart';
import 'catalog_repository.dart';

/// Raised when a delete is not permitted by the current configuration (the
/// source is not an admin server, or a raw bucket has `allowDelete` disabled).
class DeletionNotAllowedException implements Exception {
  const DeletionNotAllowedException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Raised when a Garage bucket rejects a delete with `403 Forbidden`, which
/// almost always means the configured key is read-only for those objects.
class BucketReadOnlyException implements Exception {
  const BucketReadOnlyException(this.sourceLabel, this.key);

  final String sourceLabel;
  final String key;

  String get message =>
      'The bucket “$sourceLabel” rejected deleting “$key” (HTTP 403). '
      'Its Garage access key is read-only for these objects. Grant it '
      'write/delete permissions, or leave "Allow deletion" disabled.';

  @override
  String toString() => message;
}

/// Describes a pending delete so the UI can show an explicit confirmation.
class DeleteRequest {
  const DeleteRequest({
    required this.title,
    required this.sourceLabel,
    required this.targets,
  });

  /// What is being removed, e.g. the item or episode title.
  final String title;

  /// Human-readable source, e.g. `Raw S3 "family"` or `Local folder "/media"`.
  final String sourceLabel;

  /// The concrete object keys / file paths that will be removed.
  final List<String> targets;
}

/// Executes destructive operations across all three source kinds:
///
/// * **Medea server** — admin-only; delegates to the server so it removes the
///   SQLite rows *and* the matching S3 objects.
/// * **Local folder** — deletes the on-disk file(s) then triggers a rescan.
/// * **Raw S3** — allowed only when the source has `allowDelete == true`;
///   deletes the objects then rewrites `meta/catalog.json`.
class ItemDeletionService {
  ItemDeletionService({
    required this.runtime,
    required this.refreshCatalog,
  });

  final SourceRuntime runtime;

  /// Re-scans and reloads the unified catalog after a local delete.
  final Future<void> Function() refreshCatalog;

  // ---------------------------------------------------------------------------
  // Availability / descriptions
  // ---------------------------------------------------------------------------

  bool canDeleteItem(MediaItem item) {
    switch (item.sourceType) {
      case MediaSourceType.local:
        return true;
      case MediaSourceType.medeaServer:
        final source = _serverSourceFor(item);
        return source != null && source.isAdmin;
      case MediaSourceType.rawS3:
        final source = _rawSourceFor(item);
        return source != null && source.allowDelete;
    }
  }

  bool canDeleteEpisode(MediaItem item, EpisodeItem episode) {
    switch (item.sourceType) {
      case MediaSourceType.local:
        return (episode.localFilePath ?? '').isNotEmpty;
      case MediaSourceType.medeaServer:
        final source = _serverSourceFor(item);
        return source != null && source.isAdmin;
      case MediaSourceType.rawS3:
        final source = _rawSourceFor(item);
        return source != null && source.allowDelete;
    }
  }

  /// Builds the confirmation payload for deleting a whole item.
  DeleteRequest describeItem(MediaItem item) {
    return DeleteRequest(
      title: item.title,
      sourceLabel: _sourceLabel(item),
      targets: switch (item.sourceType) {
        MediaSourceType.local => _localTargetsForItem(item),
        MediaSourceType.medeaServer => _serverTargetsForItem(item),
        MediaSourceType.rawS3 => _s3KeysForItem(item),
      },
    );
  }

  /// Builds the confirmation payload for deleting a single episode.
  DeleteRequest describeEpisode(MediaItem item, EpisodeItem episode) {
    final label = 'S${episode.seasonNumber.toString().padLeft(2, '0')}'
        'E${episode.episodeNumber.toString().padLeft(2, '0')}';
    return DeleteRequest(
      title: '${item.title} • $label',
      sourceLabel: _sourceLabel(item),
      targets: switch (item.sourceType) {
        MediaSourceType.local => _localTargetsForEpisode(episode),
        MediaSourceType.medeaServer => _serverTargetsForEpisode(item, episode),
        MediaSourceType.rawS3 => _s3KeysForEpisode(episode),
      },
    );
  }

  // ---------------------------------------------------------------------------
  // Deletion
  // ---------------------------------------------------------------------------

  /// Deletes [item] (and, for series, every episode) from its source.
  Future<void> deleteItem(MediaItem item) async {
    switch (item.sourceType) {
      case MediaSourceType.local:
        await _deleteLocalFiles(_localTargetsForItem(item));
        await refreshCatalog();
      case MediaSourceType.medeaServer:
        final source = _serverSourceFor(item);
        if (source == null || !source.isAdmin) {
          throw const DeletionNotAllowedException(
            'Only a server admin can delete items from this server.',
          );
        }
        final client = runtime.serverFor(item.sourceId);
        if (client == null) {
          throw const DeletionNotAllowedException(
            'Not connected to the selected server.',
          );
        }
        await client.deleteCatalogItem(item.id, deleteFiles: true);
        await refreshCatalog();
      case MediaSourceType.rawS3:
        final source = _rawSourceFor(item);
        if (source == null || !source.allowDelete) {
          throw const DeletionNotAllowedException(
            'Deleting from this bucket is disabled. Enable "Allow deletion" '
            'for the source in Settings first.',
          );
        }
        final s3 = runtime.s3For(item.sourceId);
        if (s3 == null) {
          throw const DeletionNotAllowedException(
            'The raw S3 bucket is not reachable.',
          );
        }
        await _deleteS3Keys(s3, _s3KeysForItem(item), source.label);
        final repository = await _repositoryFor(item.sourceId);
        final catalog = await repository.loadCatalog();
        final items = <MediaItem>[
          for (final entry in catalog.items)
            if (entry.id != item.id) entry,
        ];
        await repository.saveCatalog(catalog.copyWith(items: items));
        await refreshCatalog();
    }
  }

  /// Deletes a single [episode] of a series [item].
  Future<void> deleteEpisode(MediaItem item, EpisodeItem episode) async {
    switch (item.sourceType) {
      case MediaSourceType.local:
        await _deleteLocalFiles(_localTargetsForEpisode(episode));
        await refreshCatalog();
      case MediaSourceType.medeaServer:
        final source = _serverSourceFor(item);
        if (source == null || !source.isAdmin) {
          throw const DeletionNotAllowedException(
            'Only a server admin can delete episodes from this server.',
          );
        }
        final client = runtime.serverFor(item.sourceId);
        if (client == null) {
          throw const DeletionNotAllowedException(
            'Not connected to the selected server.',
          );
        }
        await client.deleteEpisode(episode.id, deleteFiles: true);
        await refreshCatalog();
      case MediaSourceType.rawS3:
        final source = _rawSourceFor(item);
        if (source == null || !source.allowDelete) {
          throw const DeletionNotAllowedException(
            'Deleting from this bucket is disabled. Enable "Allow deletion" '
            'for the source in Settings first.',
          );
        }
        final s3 = runtime.s3For(item.sourceId);
        if (s3 == null) {
          throw const DeletionNotAllowedException(
            'The raw S3 bucket is not reachable.',
          );
        }
        await _deleteS3Keys(s3, _s3KeysForEpisode(episode), source.label);
        final repository = await _repositoryFor(item.sourceId);
        final catalog = await repository.loadCatalog();
        final items = <MediaItem>[
          for (final entry in catalog.items)
            if (entry.id == item.id)
              entry.copyWith(
                episodes: <EpisodeItem>[
                  for (final existing in entry.episodes)
                    if (existing.id != episode.id) existing,
                ],
              )
            else
              entry,
        ];
        await repository.saveCatalog(catalog.copyWith(items: items));
        await refreshCatalog();
    }
  }

  // ---------------------------------------------------------------------------
  // Source resolution & labels
  // ---------------------------------------------------------------------------

  RawS3Source? _rawSourceFor(MediaItem item) {
    final entry = runtime.registry.byId(item.sourceId ?? '');
    if (entry is RawS3Source) {
      return entry;
    }
    if (item.sourceId == null || item.sourceId!.isEmpty) {
      final all = runtime.rawS3Sources;
      return all.isEmpty ? null : all.first;
    }
    return null;
  }

  MedeaServerSource? _serverSourceFor(MediaItem item) {
    final entry = runtime.registry.byId(item.sourceId ?? '');
    if (entry is MedeaServerSource) {
      return entry;
    }
    if (item.sourceId == null || item.sourceId!.isEmpty) {
      final all = runtime.serverSources;
      return all.isEmpty ? null : all.first;
    }
    return null;
  }

  String _sourceLabel(MediaItem item) {
    switch (item.sourceType) {
      case MediaSourceType.local:
        return 'Local folder';
      case MediaSourceType.medeaServer:
        final source = _serverSourceFor(item);
        return source == null
            ? 'Medea server'
            : 'Medea server "${source.label}"';
      case MediaSourceType.rawS3:
        final source = _rawSourceFor(item);
        return source == null ? 'Raw S3' : 'Raw S3 "${source.label}"';
    }
  }

  Future<CatalogRepository> _repositoryFor(String? sourceId) async {
    final Directory cacheDir;
    try {
      final support = await getApplicationSupportDirectory();
      cacheDir = Directory('${support.path}/medea/sources/${sourceId ?? 'raw'}');
    } on Object {
      // Tests / unsupported platforms: fall back to the repository default.
      return CatalogRepository(s3: runtime.s3For(sourceId));
    }
    return CatalogRepository(
      s3: runtime.s3For(sourceId),
      cacheDirectory: cacheDir,
    );
  }

  // ---------------------------------------------------------------------------
  // Targets (object keys / file paths)
  // ---------------------------------------------------------------------------

  List<String> _s3KeysForItem(MediaItem item) {
    final keys = <String>{
      ..._keyList(<String?>[item.storageKey, item.posterKey, item.backdropKey]),
      for (final track in item.subtitles) track.storageKey,
      for (final track in item.audioTracks) track.storageKey,
      for (final episode in item.episodes) ..._s3KeysForEpisode(episode),
    };
    return _validKeys(keys);
  }

  List<String> _s3KeysForEpisode(EpisodeItem episode) {
    final keys = <String>{
      ..._keyList(<String?>[episode.storageKey]),
      for (final track in episode.subtitles) track.storageKey,
      for (final track in episode.audioTracks) track.storageKey,
    };
    return _validKeys(keys);
  }

  List<String> _localTargetsForItem(MediaItem item) {
    final paths = <String>{
      ..._keyList(<String?>[item.localFilePath]),
      for (final track in item.subtitles) ..._keyList(<String?>[track.localPath]),
      for (final track in item.audioTracks) ..._keyList(<String?>[track.localPath]),
      for (final episode in item.episodes) ..._localTargetsForEpisode(episode),
    };
    return paths.toList(growable: false);
  }

  List<String> _localTargetsForEpisode(EpisodeItem episode) {
    final paths = <String>{
      ..._keyList(<String?>[episode.localFilePath]),
      for (final track in episode.subtitles) ..._keyList(<String?>[track.localPath]),
      for (final track in episode.audioTracks) ..._keyList(<String?>[track.localPath]),
    };
    return paths.toList(growable: false);
  }

  /// Server deletes are handled server-side; we only list the episode video
  /// keys for the confirmation dialog so the admin sees what disappears.
  List<String> _serverTargetsForItem(MediaItem item) {
    final keys = <String>{
      ..._keyList(<String?>[item.storageKey]),
      for (final episode in item.episodes)
        ..._keyList(<String?>[episode.storageKey]),
    };
    return _validKeys(keys);
  }

  List<String> _serverTargetsForEpisode(MediaItem item, EpisodeItem episode) {
    return _validKeys(_keyList(<String?>[episode.storageKey]));
  }

  // ---------------------------------------------------------------------------
  // Low-level execution helpers
  // ---------------------------------------------------------------------------

  Future<void> _deleteS3Keys(
    S3Client s3,
    List<String> keys,
    String sourceLabel,
  ) async {
    for (final key in keys) {
      try {
        await s3.deleteObject(key);
      } on S3Exception catch (error) {
        if (error.statusCode == 403) {
          throw BucketReadOnlyException(sourceLabel, key);
        }
        rethrow;
      }
    }
  }

  Future<void> _deleteLocalFiles(List<String> paths) async {
    for (final path in paths) {
      final file = File(path);
      if (await file.exists()) {
        await file.delete();
      }
    }
  }

  List<String> _keyList(List<String?> keys) {
    final result = <String>[];
    for (final key in keys) {
      final value = key?.trim();
      if (value != null && value.isNotEmpty) {
        result.add(value);
      }
    }
    return result;
  }

  /// Drops empty entries and any absolute `http(s)://` URLs (which are presigned
  /// links, not object keys, and must never be sent to S3).
  List<String> _validKeys(Iterable<String> keys) {
    final result = <String>[];
    for (final key in keys) {
      final value = key.trim();
      if (value.isEmpty) {
        continue;
      }
      if (value.startsWith('http://') || value.startsWith('https://')) {
        continue;
      }
      result.add(value);
    }
    return result;
  }
}
