import 'dart:io';

import 'package:flutter/foundation.dart';

import '../catalog/catalog_models.dart';
import 'source_models.dart';
import 'source_registry.dart';

/// One endpoint's storage summary for the Storage & Transfers screen.
@immutable
class StorageUsage {
  const StorageUsage({
    required this.sourceId,
    required this.label,
    required this.kind,
    required this.usedBytes,
    this.maxStorageBytes,
    this.movies = 0,
    this.series = 0,
    this.anime = 0,
    this.episodes = 0,
    this.online = true,
    this.detail,
  });

  /// The registry id of the endpoint this summary describes.
  final String sourceId;

  /// Human-readable endpoint label.
  final String label;

  /// Which concrete endpoint kind this is.
  final SourceKind kind;

  /// Bytes currently in use on the endpoint.
  final int usedBytes;

  /// Configured quota in bytes, or `null` for unlimited.
  final int? maxStorageBytes;

  /// Movie count on this endpoint.
  final int movies;

  /// Series count on this endpoint.
  final int series;

  /// Anime count on this endpoint.
  final int anime;

  /// Total episode count across all series/anime.
  final int episodes;

  /// Whether the endpoint responded during the last calculation.
  final bool online;

  /// Optional secondary line (e.g. free disk space or provider).
  final String? detail;

  /// Fractional usage in `[0, 1]`, or `null` when unlimited/unknown.
  double? get fraction {
    final max = maxStorageBytes;
    if (max == null || max <= 0) {
      return null;
    }
    return (usedBytes / max).clamp(0.0, 1.0);
  }

  /// Bytes still available before hitting the quota, or `null` when unlimited.
  int? get availableBytes {
    final max = maxStorageBytes;
    if (max == null) {
      return null;
    }
    final remaining = max - usedBytes;
    return remaining < 0 ? 0 : remaining;
  }

  StorageUsage copyWith({
    int? usedBytes,
    Object? maxStorageBytes = _unsetUsage,
    int? movies,
    int? series,
    int? anime,
    int? episodes,
    bool? online,
    Object? detail = _unsetUsage,
  }) {
    return StorageUsage(
      sourceId: sourceId,
      label: label,
      kind: kind,
      usedBytes: usedBytes ?? this.usedBytes,
      maxStorageBytes: identical(maxStorageBytes, _unsetUsage)
          ? this.maxStorageBytes
          : maxStorageBytes as int?,
      movies: movies ?? this.movies,
      series: series ?? this.series,
      anime: anime ?? this.anime,
      episodes: episodes ?? this.episodes,
      online: online ?? this.online,
      detail: identical(detail, _unsetUsage)
          ? this.detail
          : detail as String?,
    );
  }
}

/// Thrown when an upload or transfer would exceed an endpoint's quota.
class StorageQuotaExceededException implements Exception {
  StorageQuotaExceededException({
    required this.label,
    required this.availableBytes,
    required this.requiredBytes,
  });

  /// The endpoint whose quota would be exceeded.
  final String label;

  /// Bytes still available before the operation.
  final int availableBytes;

  /// Bytes the operation needs.
  final int requiredBytes;

  String get message =>
      'Not enough space on $label: available ${formatStorageBytes(availableBytes)}, '
      'required ${formatStorageBytes(requiredBytes)}.';

  @override
  String toString() => 'StorageQuotaExceededException: $message';
}

/// Throws [StorageQuotaExceededException] when [incomingBytes] will not fit
/// within [maxStorageBytes]. A `null` limit means unlimited and never throws.
void ensureStorageCapacity({
  required String label,
  required int usedBytes,
  required int incomingBytes,
  int? maxStorageBytes,
}) {
  if (maxStorageBytes == null || maxStorageBytes <= 0) {
    return;
  }
  final available = maxStorageBytes - usedBytes;
  if (incomingBytes > available) {
    throw StorageQuotaExceededException(
      label: label,
      availableBytes: available < 0 ? 0 : available,
      requiredBytes: incomingBytes,
    );
  }
}

/// Formats a byte count as a compact human string (`1.2 GB`).
String formatStorageBytes(int bytes) {
  if (bytes < 1024) {
    return '$bytes B';
  }
  const units = <String>['KB', 'MB', 'GB', 'TB', 'PB'];
  var value = bytes / 1024;
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  final precision = value >= 100 ? 0 : 1;
  return '${value.toStringAsFixed(precision)} ${units[unit]}';
}

/// Computes per-endpoint usage and item counts for the Storage screen.
///
/// Counts are derived from the aggregated catalog (so they always match what
/// the user sees), while byte usage is queried per endpoint: local directories
/// are summed recursively, raw S3 buckets are listed, and Medea servers report
/// their catalog-accounted totals via `/api/storages/stats`.
class StorageUsageService {
  StorageUsageService({required this.runtime});

  final SourceRuntime runtime;

  /// Computes a [StorageUsage] for every enabled endpoint.
  Future<List<StorageUsage>> load(MediaCatalog catalog) async {
    final entries = runtime.registry.enabledEntries;
    final results = <StorageUsage>[];
    for (final entry in entries) {
      results.add(await _usageFor(entry, catalog));
    }
    return results;
  }

  /// Computes usage for a single endpoint.
  Future<StorageUsage> usageFor(MediaSourceEntry entry, MediaCatalog catalog) =>
      _usageFor(entry, catalog);

  Future<StorageUsage> _usageFor(
    MediaSourceEntry entry,
    MediaCatalog catalog,
  ) async {
    final counts = _countFor(entry.id, catalog);
    var usedBytes = 0;
    var online = true;
    String? detail;

    switch (entry) {
      case LocalFolderSource():
        final scan = await _measureLocalDirectory(entry.directoryPath);
        usedBytes = scan.bytes;
        detail = scan.detail;
      case RawS3Source():
        final client = runtime.s3For(entry.id);
        if (client == null) {
          online = false;
        } else {
          try {
            usedBytes = await client.totalObjectBytes('');
          } catch (error) {
            debugPrint('StorageUsageService: S3 "${entry.id}" offline: $error');
            online = false;
          }
        }
        detail = '${entry.s3Config.endpoint}/${entry.s3Config.bucket}';
      case MedeaServerSource():
        final client = runtime.serverFor(entry.id);
        if (client == null) {
          online = false;
        } else {
          try {
            final stats = await client.fetchStorageStats();
            for (final stat in stats) {
              usedBytes += stat.usedBytes;
            }
          } catch (error) {
            debugPrint('StorageUsageService: server "${entry.id}" offline: $error');
            online = false;
          }
        }
        detail = entry.serverUrl;
    }

    return StorageUsage(
      sourceId: entry.id,
      label: entry.label,
      kind: entry.kind,
      usedBytes: usedBytes,
      maxStorageBytes: entry.maxStorageBytes,
      movies: counts.movies,
      series: counts.series,
      anime: counts.anime,
      episodes: counts.episodes,
      online: online,
      detail: detail,
    );
  }

  _Counts _countFor(String sourceId, MediaCatalog catalog) {
    var movies = 0;
    var series = 0;
    var anime = 0;
    var episodes = 0;
    for (final item in catalog.items) {
      if (item.sourceId != sourceId) {
        continue;
      }
      switch (item.libraryId) {
        case 'movies':
          movies++;
        case 'anime':
          anime++;
        case 'series':
          series++;
        default:
          if (item.isMovie) {
            movies++;
          } else {
            series++;
          }
      }
      episodes += item.episodes.length;
    }
    return _Counts(
      movies: movies,
      series: series,
      anime: anime,
      episodes: episodes,
    );
  }

  Future<_LocalScan> _measureLocalDirectory(String path) async {
    if (path.isEmpty) {
      return const _LocalScan(bytes: 0, detail: 'No folder selected');
    }
    final dir = Directory(path);
    if (!await dir.exists()) {
      return const _LocalScan(bytes: 0, detail: 'Folder not found');
    }
    var total = 0;
    try {
      await for (final entity in dir.list(recursive: true, followLinks: false)) {
        if (entity is File) {
          try {
            total += await entity.length();
          } on FileSystemException {
            // Skip unreadable files rather than failing the whole scan.
          }
        }
      }
    } on FileSystemException {
      return _LocalScan(bytes: total, detail: 'Folder partially readable');
    }
    return _LocalScan(bytes: total, detail: path);
  }
}

class _Counts {
  const _Counts({
    required this.movies,
    required this.series,
    required this.anime,
    required this.episodes,
  });

  final int movies;
  final int series;
  final int anime;
  final int episodes;
}

class _LocalScan {
  const _LocalScan({required this.bytes, required this.detail});

  final int bytes;
  final String detail;
}

const Object _unsetUsage = Object();
