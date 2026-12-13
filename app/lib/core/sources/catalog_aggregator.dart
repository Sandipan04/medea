import 'package:flutter/foundation.dart';

import '../catalog/catalog_models.dart';
import 'source_models.dart';

/// The combined result of loading every enabled source's catalog.
@immutable
class CatalogAggregation {
  const CatalogAggregation({
    required this.items,
    required this.libraries,
    required this.failedSourceIds,
  });

  /// Every successfully loaded item, each tagged with its owning `sourceId`.
  final List<MediaItem> items;

  /// The union of the default libraries plus any custom library ids found in
  /// the loaded items.
  final List<MediaLibrary> libraries;

  /// Ids of the sources whose loader threw. One failing source never blocks the
  /// rest, so the caller can surface a single offline banner instead.
  final List<String> failedSourceIds;

  /// Whether at least one source failed to load.
  bool get hasFailures => failedSourceIds.isNotEmpty;
}

/// Loads every enabled source's catalog concurrently, tolerating per-source
/// failures.
///
/// The loaders are all started synchronously before awaiting, so a slow or
/// unreachable source never delays the start of the others. Each item is tagged
/// with the id of the source that produced it (when not already tagged) so
/// playback, subtitles, progress and uploads can route to the owning source.
Future<CatalogAggregation> aggregateSourceCatalogs({
  required Iterable<MediaSourceEntry> sources,
  required Future<List<MediaItem>> Function(MediaSourceEntry) load,
}) async {
  final enabled = sources.where((source) => source.enabled).toList(
    growable: false,
  );
  if (enabled.isEmpty) {
    return CatalogAggregation(
      items: const <MediaItem>[],
      libraries: MediaCatalog.initial().libraries,
      failedSourceIds: const <String>[],
    );
  }

  // Build the futures synchronously so every loader starts before any completes.
  final futures = <Future<_SourceAggregationResult>>[
    for (final source in enabled) _loadSource(source, load),
  ];
  final results = await Future.wait<_SourceAggregationResult>(futures);

  final items = <MediaItem>[];
  final failed = <String>[];
  for (final result in results) {
    items.addAll(result.items);
    if (result.failedId != null) {
      failed.add(result.failedId!);
    }
  }

  return CatalogAggregation(
    items: items,
    libraries: _mergeLibraries(items),
    failedSourceIds: failed,
  );
}

/// Loads one source, never throwing. On failure it records the source id.
Future<_SourceAggregationResult> _loadSource(
  MediaSourceEntry source,
  Future<List<MediaItem>> Function(MediaSourceEntry) load,
) async {
  try {
    final raw = await load(source);
    final tagged = <MediaItem>[
      for (final item in raw)
        (item.sourceId == null || item.sourceId!.isEmpty)
            ? item.copyWith(sourceId: source.id)
            : item,
    ];
    return _SourceAggregationResult(items: tagged);
  } catch (error) {
    debugPrint(
      'CatalogAggregation: source "${source.id}" failed to load: $error',
    );
    return _SourceAggregationResult(
      items: const <MediaItem>[],
      failedId: source.id,
    );
  }
}

/// Builds the union of the default libraries and every library an item needs.
List<MediaLibrary> _mergeLibraries(List<MediaItem> items) {
  final byId = <String, MediaLibrary>{
    for (final library in MediaCatalog.initial().libraries) library.id: library,
  };
  var nextOrder = byId.length;
  for (final item in items) {
    byId.putIfAbsent(
      item.libraryId,
      () => _libraryFor(item.libraryId, nextOrder++),
    );
  }
  final merged = byId.values.toList(growable: false);
  merged.sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
  return merged;
}

/// Builds a library descriptor for an unknown id, inferring its [LibraryType].
MediaLibrary _libraryFor(String id, int sortOrder) {
  final type = switch (id) {
    'series' => LibraryType.series,
    'anime' => LibraryType.anime,
    _ => LibraryType.movie,
  };
  return MediaLibrary(
    id: id,
    name: _titleCase(id),
    type: type,
    sortOrder: sortOrder,
  );
}

String _titleCase(String value) {
  if (value.isEmpty) {
    return value;
  }
  return value
      .split(RegExp(r'[_\s]+'))
      .where((word) => word.isNotEmpty)
      .map((word) => word[0].toUpperCase() + word.substring(1))
      .join(' ');
}

class _SourceAggregationResult {
  const _SourceAggregationResult({required this.items, this.failedId});

  final List<MediaItem> items;
  final String? failedId;
}
