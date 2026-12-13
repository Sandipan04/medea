import '../sources/source_models.dart';
import 'catalog_models.dart';

/// Duplicate detection and merging for the aggregated catalog.
///
/// The same title can appear several times: once in a local folder, once in a
/// raw S3 bucket and once on a Medea server (and sometimes multiple times inside
/// one storage). [mergeDuplicateCatalogItems] collapses those copies into a
/// single [MediaItem] (movies) or a single [EpisodeItem] per episode (series),
/// collecting every playable copy into `variants`.
///
/// The output preserves backward compatibility: the merged item's top-level
/// single-source fields mirror its highest-priority variant
/// (`local` -> `medeaServer` -> `rawS3`).

final RegExp _nonWord = RegExp(r'[^\p{L}\p{N}]+', unicode: true);
final RegExp _whitespace = RegExp(r'\s+');

/// Normalizes a title for duplicate detection: lowercase, punctuation collapsed
/// to spaces, whitespace squeezed.
String normalizeMediaTitle(String title) {
  final lowered = title.toLowerCase().trim();
  final cleaned = lowered
      .replaceAll(_nonWord, ' ')
      .replaceAll(_whitespace, ' ')
      .trim();
  return cleaned;
}

/// Canonical grouping key for [item].
///
/// Prefers external ids (`tmdbId` / `anilistId`); falls back to the normalized
/// `libraryId + cleanTitle + year` tuple.
String canonicalMediaKey(MediaItem item) {
  if (item.tmdbId != null) {
    return 'tmdb:${item.tmdbId}';
  }
  if (item.anilistId != null) {
    return 'anilist:${item.anilistId}';
  }
  final title = normalizeMediaTitle(item.title);
  final year = item.year?.toString() ?? '';
  return '${item.libraryId}|$title|$year';
}

/// Groups and merges duplicate [items] across every source/storage.
///
/// [sourceLabels] maps a registry source id to its display label (e.g.
/// `OCI Server`), so variant pills can show a meaningful name.
List<MediaItem> mergeDuplicateCatalogItems(
  List<MediaItem> items, {
  Map<String, String> sourceLabels = const <String, String>{},
}) {
  if (items.isEmpty) {
    return const <MediaItem>[];
  }

  final groups = <String, List<MediaItem>>{};
  final order = <String>[];
  for (final item in items) {
    final key = canonicalMediaKey(item);
    final existing = groups[key];
    if (existing == null) {
      groups[key] = <MediaItem>[item];
      order.add(key);
    } else {
      existing.add(item);
    }
  }

  final merged = <MediaItem>[];
  for (final key in order) {
    merged.add(_mergeGroup(groups[key]!, sourceLabels));
  }
  return merged;
}

/// Filters [items] down to the sources a client profile is allowed to see.
///
/// A `null` or empty [allowedSourceIds] means "all sources" and passes items
/// through untouched. Otherwise items/episodes with no copy on an allowed source
/// are dropped, and merged items are rebased onto their best allowed variant.
List<MediaItem> filterItemsForProfile(
  List<MediaItem> items,
  List<String>? allowedSourceIds,
) {
  if (allowedSourceIds == null || allowedSourceIds.isEmpty) {
    return items;
  }
  final allowed = allowedSourceIds.toSet();
  final result = <MediaItem>[];
  for (final item in items) {
    final filtered = _filterItem(item, allowed);
    if (filtered != null) {
      result.add(filtered);
    }
  }
  return result;
}

// ---------------------------------------------------------------------------
// Merging
// ---------------------------------------------------------------------------

MediaItem _mergeGroup(
  List<MediaItem> group,
  Map<String, String> sourceLabels,
) {
  final ordered = _orderItems(group);
  final primary = ordered.first;

  if (primary.isMovie) {
    if (ordered.length == 1) {
      return primary;
    }
    final variants = <MediaVariant>[];
    final seen = <String>{};
    for (final item in ordered) {
      final variant = _movieVariant(item, sourceLabels);
      if (seen.add(variant.identity)) {
        variants.add(variant);
      }
    }
    if (variants.length <= 1) {
      return primary;
    }
    return primary.copyWith(
      overview: _longest(ordered, (item) => item.overview),
      posterKey: _firstNonEmpty(ordered, (item) => item.posterKey),
      backdropKey: _firstNonEmpty(ordered, (item) => item.backdropKey),
      posterUrl: _firstNonEmpty(ordered, (item) => item.posterUrl),
      backdropUrl: _firstNonEmpty(ordered, (item) => item.backdropUrl),
      year: _firstNonNull<MediaItem, int>(ordered, (item) => item.year),
      rating: _maxRating(ordered),
      tmdbId: _firstNonNull<MediaItem, int>(ordered, (item) => item.tmdbId),
      anilistId:
          _firstNonNull<MediaItem, int>(ordered, (item) => item.anilistId),
      genres: _unionGenres(ordered),
      variants: variants,
    );
  }

  // Series/anime: keep the primary item, but merge its episode list.
  if (ordered.length == 1 && !_hasDuplicateEpisodes(primary.episodes)) {
    return primary;
  }
  final episodes = _mergeEpisodes(ordered, sourceLabels);
  return primary.copyWith(
    overview: _longest(ordered, (item) => item.overview),
    posterKey: _firstNonEmpty(ordered, (item) => item.posterKey),
    backdropKey: _firstNonEmpty(ordered, (item) => item.backdropKey),
    posterUrl: _firstNonEmpty(ordered, (item) => item.posterUrl),
    backdropUrl: _firstNonEmpty(ordered, (item) => item.backdropUrl),
    year: _firstNonNull<MediaItem, int>(ordered, (item) => item.year),
    rating: _maxRating(ordered),
    tmdbId: _firstNonNull<MediaItem, int>(ordered, (item) => item.tmdbId),
    anilistId: _firstNonNull<MediaItem, int>(ordered, (item) => item.anilistId),
    genres: _unionGenres(ordered),
    episodes: episodes,
  );
}

/// Orders [group] by source priority (`local` -> `medeaServer` -> `rawS3`),
/// preserving insertion order for equal priorities.
List<MediaItem> _orderItems(List<MediaItem> group) {
  final indexed = <MapEntry<int, MediaItem>>[];
  for (var i = 0; i < group.length; i++) {
    indexed.add(MapEntry(i, group[i]));
  }
  indexed.sort((a, b) {
    final cmp = mediaSourcePriority(a.value.sourceType)
        .compareTo(mediaSourcePriority(b.value.sourceType));
    return cmp != 0 ? cmp : a.key.compareTo(b.key);
  });
  return indexed.map((entry) => entry.value).toList(growable: false);
}

MediaVariant _movieVariant(MediaItem item, Map<String, String> labels) {
  return MediaVariant(
    sourceId: item.sourceId,
    sourceType: item.sourceType,
    sourceLabel: _labelFor(item.sourceId, item.sourceType, labels),
    storageId: item.storageId,
    storageKey: item.storageKey ?? '',
    localFilePath: item.localFilePath,
    fileName: item.fileName ?? '',
    externalSubtitles: item.subtitles,
    externalAudioTracks: item.audioTracks,
    qualityTag: qualityTagFrom(item.fileName ?? ''),
  );
}

MediaVariant _episodeVariant(
  MediaItem item,
  EpisodeItem episode,
  Map<String, String> labels,
) {
  return MediaVariant(
    sourceId: item.sourceId,
    sourceType: item.sourceType,
    sourceLabel: _labelFor(item.sourceId, item.sourceType, labels),
    storageId: item.storageId,
    storageKey: episode.storageKey,
    localFilePath: episode.localFilePath,
    fileName: episode.fileName,
    externalSubtitles: episode.subtitles,
    externalAudioTracks: episode.audioTracks,
    qualityTag: qualityTagFrom(episode.fileName),
  );
}

bool _hasDuplicateEpisodes(List<EpisodeItem> episodes) {
  final seen = <String>{};
  for (final episode in episodes) {
    if (!seen.add(_episodeKey(episode))) {
      return true;
    }
  }
  return false;
}

String _episodeKey(EpisodeItem episode) =>
    '${episode.seasonNumber}:${episode.episodeNumber}';

List<EpisodeItem> _mergeEpisodes(
  List<MediaItem> ordered,
  Map<String, String> labels,
) {
  final groups = <String, List<_EpisodeCopy>>{};
  final order = <String>[];
  for (final item in ordered) {
    for (final episode in item.episodes) {
      final key = _episodeKey(episode);
      final copy = _EpisodeCopy(item: item, episode: episode);
      final existing = groups[key];
      if (existing == null) {
        groups[key] = <_EpisodeCopy>[copy];
        order.add(key);
      } else {
        existing.add(copy);
      }
    }
  }

  final merged = <EpisodeItem>[];
  for (final key in order) {
    merged.add(_mergeEpisodeGroup(groups[key]!, labels));
  }
  merged.sort((a, b) {
    final season = a.seasonNumber.compareTo(b.seasonNumber);
    return season != 0 ? season : a.episodeNumber.compareTo(b.episodeNumber);
  });
  return merged;
}

EpisodeItem _mergeEpisodeGroup(
  List<_EpisodeCopy> copies,
  Map<String, String> labels,
) {
  final primary = copies.first.episode;
  final variants = <MediaVariant>[];
  final seen = <String>{};
  for (final copy in copies) {
    final variant = _episodeVariant(copy.item, copy.episode, labels);
    if (seen.add(variant.identity)) {
      variants.add(variant);
    }
  }
  if (variants.isEmpty) {
    return primary;
  }
  return primary.copyWith(
    overview: _longest<_EpisodeCopy>(copies, (copy) => copy.episode.overview),
    airDate: _firstNonEmpty(
      copies,
      (copy) => copy.episode.airDate,
    ),
    stillUrl: _firstNonEmpty(
      copies,
      (copy) => copy.episode.stillUrl,
    ),
    runtimeMin:
        _firstNonNull<_EpisodeCopy, int>(copies, (copy) => copy.episode.runtimeMin),
    durationSec:
        _firstNonNull<_EpisodeCopy, int>(copies, (copy) => copy.episode.durationSec),
    variants: variants,
  );
}

// ---------------------------------------------------------------------------
// Profile filtering
// ---------------------------------------------------------------------------

MediaItem? _filterItem(MediaItem item, Set<String> allowed) {
  if (item.isMovie) {
    final variants = item.variants;
    if (variants.isEmpty) {
      final sourceId = item.sourceId;
      if (sourceId != null && sourceId.isNotEmpty && !allowed.contains(sourceId)) {
        return null;
      }
      return item;
    }
    final kept = _allowedVariants(variants, allowed);
    if (kept.isEmpty) {
      return null;
    }
    if (kept.length == variants.length) {
      return item;
    }
    return _rebaseMovie(item, kept);
  }

  final episodes = <EpisodeItem>[];
  for (final episode in item.episodes) {
    final variants = episode.variants;
    if (variants.isEmpty) {
      final sourceId = item.sourceId;
      if (sourceId == null || sourceId.isEmpty || allowed.contains(sourceId)) {
        episodes.add(episode);
      }
      continue;
    }
    final kept = _allowedVariants(variants, allowed);
    if (kept.isEmpty) {
      continue;
    }
    episodes.add(
      kept.length == variants.length ? episode : _rebaseEpisode(episode, kept),
    );
  }
  if (episodes.isEmpty) {
    return null;
  }
  if (episodes.length == item.episodes.length) {
    return item;
  }
  return item.copyWith(episodes: episodes);
}

List<MediaVariant> _allowedVariants(
  List<MediaVariant> variants,
  Set<String> allowed,
) {
  return <MediaVariant>[
    for (final variant in variants)
      if (variant.sourceId == null ||
          variant.sourceId!.isEmpty ||
          allowed.contains(variant.sourceId))
        variant,
  ];
}

MediaItem _rebaseMovie(MediaItem item, List<MediaVariant> variants) {
  final best = pickPrimaryVariant(variants);
  return item.copyWith(
    sourceId: best.sourceId,
    sourceType: best.sourceType,
    storageId: best.storageId,
    storageKey: best.storageKey,
    localFilePath: best.localFilePath,
    fileName: best.fileName,
    subtitles: best.externalSubtitles,
    audioTracks: best.externalAudioTracks,
    variants: variants,
  );
}

EpisodeItem _rebaseEpisode(EpisodeItem episode, List<MediaVariant> variants) {
  final best = pickPrimaryVariant(variants);
  return episode.copyWith(
    storageKey: best.storageKey,
    localFilePath: best.localFilePath,
    fileName: best.fileName,
    subtitles: best.externalSubtitles,
    audioTracks: best.externalAudioTracks,
    variants: variants,
  );
}

// ---------------------------------------------------------------------------
// Small helpers
// ---------------------------------------------------------------------------

String _labelFor(
  String? sourceId,
  MediaSourceType type,
  Map<String, String> labels,
) {
  if (sourceId != null) {
    final label = labels[sourceId];
    if (label != null && label.isNotEmpty) {
      return label;
    }
  }
  return defaultSourceLabel(type);
}

String _longest<T>(List<T> list, String Function(T) read) {
  var best = '';
  for (final value in list.map(read)) {
    if (value.length > best.length) {
      best = value;
    }
  }
  return best;
}

String? _firstNonEmpty<T>(List<T> list, String? Function(T) read) {
  for (final element in list) {
    final value = read(element);
    if (value != null && value.isNotEmpty) {
      return value;
    }
  }
  return null;
}

V? _firstNonNull<T, V>(List<T> list, V? Function(T) read) {
  for (final element in list) {
    final value = read(element);
    if (value != null) {
      return value;
    }
  }
  return null;
}

double? _maxRating(List<MediaItem> items) {
  double? best;
  for (final item in items) {
    final rating = item.rating;
    if (rating != null && (best == null || rating > best)) {
      best = rating;
    }
  }
  return best;
}

List<String> _unionGenres(List<MediaItem> items) {
  final seen = <String>{};
  final result = <String>[];
  for (final item in items) {
    for (final genre in item.genres) {
      if (seen.add(genre.toLowerCase())) {
        result.add(genre);
      }
    }
  }
  return result;
}

class _EpisodeCopy {
  const _EpisodeCopy({required this.item, required this.episode});

  final MediaItem item;
  final EpisodeItem episode;
}
