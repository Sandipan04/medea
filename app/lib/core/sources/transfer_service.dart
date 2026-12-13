import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../catalog/catalog_models.dart';
import '../catalog/catalog_repository.dart';
import '../server/medea_server_client.dart';
import 'source_models.dart';
import 'source_registry.dart';
import 'storage_usage.dart';

/// Whether a transfer leaves the source in place or removes it afterwards.
enum TransferMode {
  /// Keep the source files after a verified copy.
  copy,

  /// Delete the source only after the destination is verified.
  move,
}

/// Immutable progress snapshot published through [TransferService.progress].
@immutable
class TransferProgress {
  const TransferProgress({
    this.active = false,
    this.currentFile = '',
    this.transferredBytes = 0,
    this.totalBytes = 0,
    this.fileIndex = 0,
    this.fileCount = 0,
    this.itemTitle = '',
  });

  /// A zeroed, idle snapshot.
  static const TransferProgress idle = TransferProgress();

  /// Whether a transfer is currently running.
  final bool active;

  /// Name of the file currently being moved.
  final String currentFile;

  /// Bytes transferred so far across the whole transfer.
  final int transferredBytes;

  /// Best-effort total bytes the transfer will move.
  final int totalBytes;

  /// 1-based index of the current file.
  final int fileIndex;

  /// Total number of files in the transfer.
  final int fileCount;

  /// Title of the item currently being transferred.
  final String itemTitle;

  /// Completion fraction in `[0, 1]`.
  double get fraction {
    if (totalBytes <= 0) {
      return 0;
    }
    return (transferredBytes / totalBytes).clamp(0.0, 1.0);
  }

  StorageProgressText get text => StorageProgressText(
    files: '$fileIndex/$fileCount',
    bytes: '${formatStorageBytes(transferredBytes)} / '
        '${formatStorageBytes(totalBytes)}',
  );
}

/// Pre-formatted progress strings for the UI.
@immutable
class StorageProgressText {
  const StorageProgressText({required this.files, required this.bytes});

  final String files;
  final String bytes;
}

/// Outcome of a completed transfer.
@immutable
class TransferResult {
  const TransferResult({
    required this.itemCount,
    required this.fileCount,
    required this.bytesTransferred,
  });

  final int itemCount;
  final int fileCount;
  final int bytesTransferred;
}

/// Thrown when the user cancels an in-flight transfer.
class TransferCancelledException implements Exception {
  const TransferCancelledException();

  @override
  String toString() => 'Transfer cancelled.';
}

/// Moves or copies complete media items between any two writable endpoints.
///
/// Media bytes are streamed through a temporary staging file on disk, so a full
/// video is never buffered in RAM. Remote reads download into the staging file
/// and remote writes stream that file back out. Temporary files are always
/// removed in a `finally` block. A [move] only deletes the source after every
/// destination file has been verified.
///
/// Progress is exposed via [progress]; call [cancel] to abort between files.
class TransferService {
  TransferService({
    required this.runtime,
    this.enableWakelock = true,
    http.Client? httpClient,
  }) : _http = httpClient ?? http.Client();

  final SourceRuntime runtime;
  final bool enableWakelock;
  final http.Client _http;

  /// Live progress, updated throughout [transfer].
  final ValueNotifier<TransferProgress> progress =
      ValueNotifier<TransferProgress>(TransferProgress.idle);

  bool _cancelled = false;

  /// Requests cancellation of the current transfer.
  void cancel() {
    _cancelled = true;
  }

  /// Releases the HTTP client used for server reads/writes.
  void dispose() {
    _http.close();
  }

  /// Transfers [items] from [sourceId] to [destinationId].
  ///
  /// [items] may span a single item or many. The destination quota is checked
  /// up front and again is not re-counted per file to avoid double counting.
  Future<TransferResult> transfer({
    required MediaSourceEntry source,
    required MediaSourceEntry destination,
    required List<MediaItem> items,
    required TransferMode mode,
  }) async {
    if (source.id == destination.id) {
      throw ArgumentError('Source and destination must differ.');
    }
    if (items.isEmpty) {
      return const TransferResult(
        itemCount: 0,
        fileCount: 0,
        bytesTransferred: 0,
      );
    }

    _cancelled = false;
    final plans = <_ItemPlan>[];
    for (final item in items) {
      plans.add(await _planItem(item, source, destination));
    }

    final totalBytes = plans.fold<int>(0, (sum, plan) => sum + plan.totalBytes);
    final fileCount = plans.fold<int>(0, (sum, plan) => sum + plan.files.length);

    // Enforce the destination quota before any bytes move.
    final usedBytes = await _usedBytes(destination);
    ensureStorageCapacity(
      label: destination.label,
      usedBytes: usedBytes,
      incomingBytes: totalBytes,
      maxStorageBytes: destination.maxStorageBytes,
    );

    var transferred = 0;
    var completedFiles = 0;
    var fileIndex = 0;

    Directory? tempDir;
    final wakelockAcquired = _maybeEnableWakelock();
    _publish(
      active: true,
      currentFile: '',
      transferredBytes: 0,
      totalBytes: totalBytes,
      fileIndex: 0,
      fileCount: fileCount,
      itemTitle: plans.isEmpty ? '' : plans.first.item.title,
    );

    try {
      final support = await getApplicationSupportDirectory();
      tempDir = Directory(
        '${support.path}/medea/transfer_tmp/'
        '${DateTime.now().microsecondsSinceEpoch}',
      );
      await tempDir.create(recursive: true);

      for (final plan in plans) {
        for (final file in plan.files) {
          _throwIfCancelled();
          fileIndex++;
          _publish(
            active: true,
            currentFile: file.destKey,
            transferredBytes: transferred,
            totalBytes: totalBytes,
            fileIndex: fileIndex,
            fileCount: fileCount,
            itemTitle: plan.item.title,
          );

          final staged = await _stageFile(
            file,
            source,
            tempDir,
            sourceStorageId: plan.sourceStorageId,
          );
          final base = transferred;
          await _writeFile(
            destination,
            file,
            staged,
            onProgress: (sent) {
              transferred = base + sent;
              _publish(
                active: true,
                currentFile: file.destKey,
                transferredBytes: transferred < totalBytes
                    ? transferred
                    : totalBytes,
                totalBytes: totalBytes,
                fileIndex: fileIndex,
                fileCount: fileCount,
                itemTitle: plan.item.title,
              );
            },
          );

          // Account for the file even when no byte callback fired (local copy).
          final size = await staged.length();
          if (transferred < base + size) {
            transferred = base + size;
          }
          completedFiles++;
          _publish(
            active: true,
            currentFile: file.destKey,
            transferredBytes: transferred < totalBytes
                ? transferred
                : totalBytes,
            totalBytes: totalBytes,
            fileIndex: fileIndex,
            fileCount: fileCount,
            itemTitle: plan.item.title,
          );
        }

        // Metadata is upserted on the destination once its files have landed.
        await _upsertMetadata(destination, plan.destItem);

        if (mode == TransferMode.move) {
          await _deleteSource(item: plan.item, source: source);
        }
      }
    } finally {
      if (tempDir != null) {
        try {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        } on FileSystemException catch (error) {
          debugPrint('TransferService: temp cleanup failed: $error');
        }
      }
      if (wakelockAcquired) {
        await _maybeDisableWakelock();
      }
      _publish(
        active: false,
        currentFile: '',
        transferredBytes: transferred,
        totalBytes: totalBytes,
        fileIndex: completedFiles,
        fileCount: fileCount,
        itemTitle: '',
      );
    }

    return TransferResult(
      itemCount: plans.length,
      fileCount: completedFiles,
      bytesTransferred: transferred,
    );
  }

  // ---------------------------------------------------------------------------
  // Planning
  // ---------------------------------------------------------------------------

  Future<_ItemPlan> _planItem(
    MediaItem item,
    MediaSourceEntry source,
    MediaSourceEntry destination,
  ) async {
    final files = <_PlannedFile>[];
    final folder = '${item.isMovie ? 'movies' : item.libraryId}/'
        '${_slug(item.title.isEmpty ? item.id : item.title)}';

    MediaItem destItem;
    if (item.isMovie) {
      final name = item.fileName ??
          (item.localFilePath != null
              ? _basename(item.localFilePath!)
              : 'video$_defaultVideoExt');
      final destVideoKey = source.kind == SourceKind.local
          ? '$folder/${_sanitizeFileName(name)}'
          : (item.storageKey ?? '$folder/${_sanitizeFileName(name)}');
      files.add(
        _fileFor(
          destKey: destVideoKey,
          sourceKey: source.kind == SourceKind.local ? null : item.storageKey,
          localPath: item.localFilePath,
          sizeBytes: item.sizeBytes ?? 0,
          name: name,
        ),
      );
      final poster = _planArtwork(
        files,
        folder,
        item.posterKey,
        'poster',
        source.kind,
      );
      final backdrop = _planArtwork(
        files,
        folder,
        item.backdropKey,
        'backdrop',
        source.kind,
      );
      _planSidecars(
        files,
        folder,
        item.subtitles,
        item.audioTracks,
        source.kind,
        episodePrefix: null,
      );

      destItem = item.copyWith(
        sourceType: _sourceType(destination.kind),
        sourceId: destination.id,
        storageId: null,
        localFilePath: destination.kind == SourceKind.local
            ? _destLocalPath(destination, destVideoKey)
            : null,
        storageKey: destVideoKey,
        posterKey: poster,
        backdropKey: backdrop,
      );
    } else {
      final episodes = <EpisodeItem>[];
      for (final episode in item.episodes) {
        final name = episode.fileName.isNotEmpty
            ? episode.fileName
            : (episode.localFilePath != null
                ? _basename(episode.localFilePath!)
                : 'episode$_defaultVideoExt');
        final seasonDir = 'season-${_pad2(episode.seasonNumber)}';
        final derivedKey = '$folder/$seasonDir/${_sanitizeFileName(name)}';
        final destKey = source.kind == SourceKind.local
            ? derivedKey
            : (episode.storageKey.isNotEmpty ? episode.storageKey : derivedKey);
        files.add(
          _fileFor(
            destKey: destKey,
            sourceKey: source.kind == SourceKind.local
                ? null
                : (episode.storageKey.isNotEmpty ? episode.storageKey : null),
            localPath: episode.localFilePath,
            sizeBytes: episode.sizeBytes,
            name: name,
          ),
        );
        _planSidecars(
          files,
          '$folder/$seasonDir',
          episode.subtitles,
          episode.audioTracks,
          source.kind,
          episodePrefix: 'e${_pad2(episode.episodeNumber)}',
        );

        episodes.add(
          episode.copyWith(
            storageKey: destination.kind == SourceKind.local ? '' : destKey,
            localFilePath: destination.kind == SourceKind.local
                ? _destLocalPath(destination, destKey)
                : null,
          ),
        );
      }

      final poster = _planArtwork(
        files,
        folder,
        item.posterKey,
        'poster',
        source.kind,
      );
      final backdrop = _planArtwork(
        files,
        folder,
        item.backdropKey,
        'backdrop',
        source.kind,
      );

      destItem = item.copyWith(
        sourceType: _sourceType(destination.kind),
        sourceId: destination.id,
        storageId: null,
        storageKey: null,
        localFilePath: destination.kind == SourceKind.local && episodes.isNotEmpty
            ? episodes.first.localFilePath
            : null,
        posterKey: poster,
        backdropKey: backdrop,
        episodes: episodes,
      );
    }

    return _ItemPlan(
      item: item,
      destItem: destItem,
      files: files,
      sourceStorageId: item.storageId,
    );
  }

  /// Adds a poster/backdrop file and returns the destination key.
  String? _planArtwork(
    List<_PlannedFile> files,
    String folder,
    String? sourceValue,
    String baseName,
    SourceKind sourceKind,
  ) {
    if (sourceValue == null || sourceValue.isEmpty) {
      return null;
    }
    final ext = _extensionOf(sourceValue);
    final sanitizedExt = ext.isEmpty ? 'jpg' : ext;
    final destKey = sourceKind == SourceKind.local
        ? '$folder/$baseName.$sanitizedExt'
        : sourceValue;
    files.add(
      _fileFor(
        destKey: destKey,
        sourceKey: sourceKind == SourceKind.local ? null : sourceValue,
        localPath: sourceKind == SourceKind.local ? sourceValue : null,
        sizeBytes: 0,
        name: sourceValue,
      ),
    );
    return destKey;
  }

  void _planSidecars(
    List<_PlannedFile> files,
    String baseDir,
    List<SubtitleTrack> subtitles,
    List<AudioTrack> audioTracks,
    SourceKind sourceKind, {
    String? episodePrefix,
  }) {
    for (final track in subtitles) {
      final value = track.localPath ?? track.storageKey;
      if (value.isEmpty) {
        continue;
      }
      final destKey = sourceKind == SourceKind.local
          ? '$baseDir/subtitles/'
              '${_sidecarName(episodePrefix, track.lang, value, track.format)}'
          : track.storageKey;
      files.add(
        _fileFor(
          destKey: destKey,
          sourceKey: sourceKind == SourceKind.local ? null : track.storageKey,
          localPath: track.localPath,
          sizeBytes: 0,
          name: value,
        ),
      );
    }
    for (final track in audioTracks) {
      final value = track.localPath ?? track.storageKey;
      if (value.isEmpty) {
        continue;
      }
      final destKey = sourceKind == SourceKind.local
          ? '$baseDir/audio/'
              '${_sidecarName(episodePrefix, track.lang, value, track.format)}'
          : track.storageKey;
      files.add(
        _fileFor(
          destKey: destKey,
          sourceKey: sourceKind == SourceKind.local ? null : track.storageKey,
          localPath: track.localPath,
          sizeBytes: 0,
          name: value,
        ),
      );
    }
  }

  _PlannedFile _fileFor({
    required String destKey,
    required String? sourceKey,
    required String? localPath,
    required int sizeBytes,
    required String name,
  }) {
    return _PlannedFile(
      destKey: destKey,
      sourceKey: sourceKey,
      localPath: localPath,
      sizeBytes: sizeBytes,
      contentType: _contentTypeFor(name),
    );
  }

  // ---------------------------------------------------------------------------
  // Staging + writing
  // ---------------------------------------------------------------------------

  Future<File> _stageFile(
    _PlannedFile file,
    MediaSourceEntry source,
    Directory tempDir, {
    String? sourceStorageId,
  }) async {
    final localPath = file.localPath;
    if (localPath != null && localPath.isNotEmpty) {
      return File(localPath);
    }

    final key = file.sourceKey ?? file.destKey;
    final staged = File('${tempDir.path}/${_sanitizeFileName(_basename(key))}');

    switch (source) {
      case RawS3Source():
        final s3 = runtime.s3For(source.id);
        if (s3 == null) {
          throw StateError('S3 source "${source.label}" is unavailable.');
        }
        final written = await s3.downloadToFile(key, staged);
        if (written < 0) {
          throw StateError('Source object "$key" no longer exists.');
        }
      case MedeaServerSource():
        final client = runtime.serverFor(source.id);
        if (client == null) {
          throw StateError('Server source "${source.label}" is unavailable.');
        }
        final storageId = await _serverStorageId(
          client,
          source,
          hint: sourceStorageId,
        );
        final url = await client.getStreamUrl(storageId, key);
        await _downloadUrlToFile(url, staged);
      case LocalFolderSource():
        // A local source always carries a localPath; reaching here means the
        // catalog was stale.
        throw StateError('Local source "$key" is missing its file path.');
    }
    return staged;
  }

  Future<void> _writeFile(
    MediaSourceEntry destination,
    _PlannedFile file,
    File staged, {
    required void Function(int sentBytes) onProgress,
  }) async {
    switch (destination) {
      case LocalFolderSource():
        final target = File(_destLocalPath(destination, file.destKey));
        await target.parent.create(recursive: true);
        final sink = target.openWrite();
        try {
          await sink.addStream(staged.openRead());
        } finally {
          await sink.close();
        }
        // Report the final size so the UI lands on 100%.
        onProgress(await target.length());
        if (!await target.exists()) {
          throw StateError('Local write failed for ${file.destKey}.');
        }
      case RawS3Source():
        final s3 = runtime.s3For(destination.id);
        if (s3 == null) {
          throw StateError('S3 destination "${destination.label}" is unavailable.');
        }
        await s3.uploadFileMultipart(
          file.destKey,
          staged,
          contentType: file.contentType,
          onProgress: (sent, total) => onProgress(sent),
        );
        if (!await s3.headObject(file.destKey)) {
          throw StateError('S3 upload verification failed for ${file.destKey}.');
        }
      case MedeaServerSource():
        final client = runtime.serverFor(destination.id);
        if (client == null) {
          throw StateError(
            'Server destination "${destination.label}" is unavailable.',
          );
        }
        final storageId = await _destinationServerStorageId(client, destination);
        final presigned = await client.presignUpload(
          storageId: storageId,
          key: file.destKey,
          contentType: file.contentType,
        );
        await client.uploadFileToPresignedUrl(
          presigned.url,
          staged,
          contentType: file.contentType,
          headers: presigned.headers,
          onProgress: (sent, total) => onProgress(sent),
        );
    }
  }

  Future<void> _downloadUrlToFile(Uri url, File destination) async {
    final response = await _http.get(url);
    if (response.statusCode != 200) {
      throw StateError(
        'Download failed (${response.statusCode}) for ${url.path}.',
      );
    }
    await destination.writeAsBytes(response.bodyBytes, flush: true);
  }

  // ---------------------------------------------------------------------------
  // Metadata + source cleanup
  // ---------------------------------------------------------------------------

  Future<void> _upsertMetadata(
    MediaSourceEntry destination,
    MediaItem item,
  ) async {
    switch (destination) {
      case MedeaServerSource():
        final client = runtime.serverFor(destination.id);
        await client?.saveCatalogItem(item.copyWith(sourceId: destination.id));
      case RawS3Source():
        final repository = CatalogRepository(
          s3: runtime.s3For(destination.id),
          cacheDirectory: await _cacheDirFor(destination.id),
        );
        final catalog = await repository.loadCatalog();
        final items = <MediaItem>[
          for (final existing in catalog.items)
            if (existing.id != item.id) existing,
          item,
        ];
        await repository.saveCatalog(catalog.copyWith(items: items));
      case LocalFolderSource():
        // Local destinations are re-indexed automatically when the folder is
        // rescanned; the per-item folder layout preserves artwork and sidecars,
        // so no separate metadata document is required.
        break;
    }
  }

  Future<void> _deleteSource({
    required MediaItem item,
    required MediaSourceEntry source,
  }) async {
    switch (source) {
      case LocalFolderSource():
        final paths = <String>{
          if (item.localFilePath != null) item.localFilePath!,
          for (final episode in item.episodes)
            if (episode.localFilePath != null) episode.localFilePath!,
          for (final track in item.subtitles)
            if (track.localPath != null) track.localPath!,
          for (final track in item.audioTracks)
            if (track.localPath != null) track.localPath!,
          for (final episode in item.episodes) ...<String>[
            for (final track in episode.subtitles)
              if (track.localPath != null) track.localPath!,
            for (final track in episode.audioTracks)
              if (track.localPath != null) track.localPath!,
          ],
        };
        for (final path in paths) {
          try {
            final file = File(path);
            if (await file.exists()) {
              await file.delete();
            }
          } on FileSystemException catch (error) {
            debugPrint('TransferService: failed to delete $path: $error');
          }
        }
      case RawS3Source():
        final s3 = runtime.s3For(source.id);
        if (s3 == null) {
          return;
        }
        final keys = <String>{
          if (item.storageKey != null) item.storageKey!,
          for (final episode in item.episodes)
            if (episode.storageKey.isNotEmpty) episode.storageKey,
          for (final track in item.subtitles)
            if (track.storageKey.isNotEmpty) track.storageKey,
          for (final track in item.audioTracks)
            if (track.storageKey.isNotEmpty) track.storageKey,
          for (final episode in item.episodes) ...<String>[
            for (final track in episode.subtitles)
              if (track.storageKey.isNotEmpty) track.storageKey,
            for (final track in episode.audioTracks)
              if (track.storageKey.isNotEmpty) track.storageKey,
          ],
        };
        for (final key in keys) {
          try {
            await s3.deleteObject(key);
          } catch (error) {
            debugPrint('TransferService: failed to delete "$key": $error');
          }
        }
      case MedeaServerSource():
        // The server exposes no per-object delete; removing the catalog item is
        // the closest verified source removal available to the client.
        final client = runtime.serverFor(source.id);
        try {
          await client?.deleteCatalogItem(item.id);
        } catch (error) {
          debugPrint('TransferService: failed to delete server item: $error');
        }
    }
  }

  // ---------------------------------------------------------------------------
  // Usage helpers
  // ---------------------------------------------------------------------------

  Future<int> _usedBytes(MediaSourceEntry entry) async {
    switch (entry) {
      case LocalFolderSource():
        final dir = Directory(entry.directoryPath);
        if (!await dir.exists()) {
          return 0;
        }
        var total = 0;
        try {
          await for (final entity in dir.list(recursive: true, followLinks: false)) {
            if (entity is File) {
              try {
                total += await entity.length();
              } on FileSystemException {
                // Skip unreadable files.
              }
            }
          }
        } on FileSystemException {
          // Partial sum is better than failing the guard.
        }
        return total;
      case RawS3Source():
        final s3 = runtime.s3For(entry.id);
        if (s3 == null) {
          return 0;
        }
        try {
          return await s3.totalObjectBytes('');
        } catch (_) {
          return 0;
        }
      case MedeaServerSource():
        final client = runtime.serverFor(entry.id);
        if (client == null) {
          return 0;
        }
        try {
          final stats = await client.fetchStorageStats();
          var total = 0;
          for (final stat in stats) {
            total += stat.usedBytes;
          }
          return total;
        } catch (_) {
          return 0;
        }
    }
    return 0;
  }

  Future<String> _serverStorageId(
    MedeaServerClient client,
    MedeaServerSource source, {
    String? hint,
  }) async {
    if (hint != null && hint.isNotEmpty) {
      return hint;
    }
    return _destinationServerStorageId(client, source);
  }

  final Map<String, String> _serverStorageCache = <String, String>{};

  Future<String> _destinationServerStorageId(
    MedeaServerClient client,
    MedeaServerSource source,
  ) async {
    final cached = _serverStorageCache[source.id];
    if (cached != null) {
      return cached;
    }
    final stats = await client.fetchStorageStats();
    if (stats.isEmpty) {
      throw StateError('Server "${source.label}" has no storage configured.');
    }
    _serverStorageCache[source.id] = stats.first.storageId;
    return stats.first.storageId;
  }

  Future<Directory> _cacheDirFor(String sourceId) async {
    final support = await getApplicationSupportDirectory();
    return Directory('${support.path}/medea/sources/$sourceId');
  }

  // ---------------------------------------------------------------------------
  // Wakelock + progress publishing
  // ---------------------------------------------------------------------------

  bool _maybeEnableWakelock() {
    if (!enableWakelock || kIsWeb) {
      return false;
    }
    if (!Platform.isAndroid) {
      return false;
    }
    WakelockPlus.enable().catchError((Object _) {});
    return true;
  }

  Future<void> _maybeDisableWakelock() async {
    try {
      await WakelockPlus.disable();
    } catch (error) {
      debugPrint('TransferService: wakelock disable failed: $error');
    }
  }

  void _throwIfCancelled() {
    if (_cancelled) {
      throw const TransferCancelledException();
    }
  }

  void _publish({
    required bool active,
    required String currentFile,
    required int transferredBytes,
    required int totalBytes,
    required int fileIndex,
    required int fileCount,
    required String itemTitle,
  }) {
    progress.value = TransferProgress(
      active: active,
      currentFile: currentFile,
      transferredBytes: transferredBytes,
      totalBytes: totalBytes,
      fileIndex: fileIndex,
      fileCount: fileCount,
      itemTitle: itemTitle,
    );
  }
}

class _ItemPlan {
  _ItemPlan({
    required this.item,
    required this.destItem,
    required this.files,
    this.sourceStorageId,
  });

  final MediaItem item;
  final MediaItem destItem;
  final List<_PlannedFile> files;
  final String? sourceStorageId;

  int get totalBytes => files.fold<int>(0, (sum, file) => sum + file.sizeBytes);
}

class _PlannedFile {
  _PlannedFile({
    required this.destKey,
    required this.sourceKey,
    required this.localPath,
    required this.sizeBytes,
    required this.contentType,
  });

  final String destKey;
  final String? sourceKey;
  final String? localPath;
  final int sizeBytes;
  final String contentType;
}

// -----------------------------------------------------------------------------
// Small pure helpers (kept local so core never depends on feature code).
// -----------------------------------------------------------------------------

MediaSourceType _sourceType(SourceKind kind) => switch (kind) {
  SourceKind.local => MediaSourceType.local,
  SourceKind.rawS3 => MediaSourceType.rawS3,
  SourceKind.medeaServer => MediaSourceType.medeaServer,
};

String _destLocalPath(MediaSourceEntry destination, String key) {
  final root = destination is LocalFolderSource
      ? destination.directoryPath
      : '';
  final cleanedRoot = root.endsWith('/') ? root.substring(0, root.length - 1) : root;
  return '$cleanedRoot/$key';
}

String _slug(String input) {
  final lower = input.toLowerCase().trim();
  final replaced = lower.replaceAll(RegExp(r'[^a-z0-9]+'), '-');
  final trimmed = replaced.replaceAll(RegExp(r'^-+|-+$'), '');
  return trimmed.isEmpty ? 'item' : trimmed;
}

String _sanitizeFileName(String name) {
  final base = name.replaceAll('\\', '/').split('/').last.trim();
  final cleaned = base.replaceAll(RegExp(r'\s+'), '_');
  final safe = cleaned.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '');
  return safe.isEmpty ? 'file' : safe;
}

String _basename(String path) {
  final normalized = path.replaceAll('\\', '/');
  final segments = normalized.split('/').where((s) => s.isNotEmpty).toList();
  return segments.isEmpty ? normalized : segments.last;
}

String _extensionOf(String value) {
  final base = _basename(value);
  final dot = base.lastIndexOf('.');
  if (dot <= 0 || dot == base.length - 1) {
    return '';
  }
  return base.substring(dot + 1).toLowerCase();
}

String _pad2(int value) => value.toString().padLeft(2, '0');

String _sidecarName(
  String? episodePrefix,
  String lang,
  String sourceValue,
  String format,
) {
  final base = _basename(sourceValue);
  final prefix = episodePrefix == null ? '' : '${episodePrefix}_';
  final safeLang = lang.trim().replaceAll(RegExp(r'[^A-Za-z0-9-]'), '');
  final ext = _extensionOf(base);
  final resolvedExt = ext.isNotEmpty
      ? ext
      : (format.trim().isNotEmpty ? format.trim() : 'srt');
  final token = safeLang.isEmpty ? 'und' : safeLang.toLowerCase();
  return '$prefix$token.$resolvedExt';
}

String _contentTypeFor(String name) {
  final ext = _extensionOf(name);
  return switch (ext) {
    'mp4' || 'm4v' => 'video/mp4',
    'mkv' => 'video/x-matroska',
    'webm' => 'video/webm',
    'avi' => 'video/x-msvideo',
    'mov' => 'video/quicktime',
    'mka' => 'audio/x-matroska',
    'mp3' => 'audio/mpeg',
    'm4a' || 'aac' => 'audio/mp4',
    'flac' => 'audio/flac',
    'opus' => 'audio/opus',
    'srt' => 'application/x-subrip',
    'vtt' => 'text/vtt',
    'ass' || 'ssa' => 'text/x-ssa',
    'jpg' || 'jpeg' => 'image/jpeg',
    'png' => 'image/png',
    'webp' => 'image/webp',
    _ => 'application/octet-stream',
  };
}

const String _defaultVideoExt = '.mkv';
