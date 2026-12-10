import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../s3/s3_client.dart';
import 'catalog_models.dart';

/// Object key of the catalog document in the bucket.
const String catalogObjectKey = 'meta/catalog.json';

/// Object key of the watch-progress document in the bucket.
const String progressObjectKey = 'meta/progress.json';

/// Loads and persists the [MediaCatalog] and [ProgressStore].
///
/// Remote state lives in Garage S3; a local copy is cached under the
/// application support directory so the app keeps working offline.
class CatalogRepository {
  CatalogRepository({required this.s3, this.cacheDirectory});

  /// Catalog object key, exposed for callers/tests.
  static const String catalogKey = catalogObjectKey;

  /// Progress object key, exposed for callers/tests.
  static const String progressKey = progressObjectKey;

  /// S3 client used for remote reads and writes.
  final S3Client s3;

  /// Optional cache directory override (primarily for tests).
  final Directory? cacheDirectory;

  Directory? _resolvedDirectory;

  Future<Directory> _directory() async {
    final injected = cacheDirectory;
    if (injected != null) {
      await injected.create(recursive: true);
      return injected;
    }
    final cached = _resolvedDirectory;
    if (cached != null) {
      return cached;
    }
    final base = await getApplicationSupportDirectory();
    final directory = Directory('${base.path}/medea');
    await directory.create(recursive: true);
    _resolvedDirectory = directory;
    return directory;
  }

  Future<File> _cacheFile(String name) async {
    final directory = await _directory();
    return File('${directory.path}/$name');
  }

  // ---------------------------------------------------------------------------
  // Catalog
  // ---------------------------------------------------------------------------

  /// Loads the catalog.
  ///
  /// Reads `meta/catalog.json` from Garage. A `404` yields
  /// [MediaCatalog.initial]. On success the local cache is updated. When the
  /// network fails, the local cache is used; if [forceRefresh] is `true` the
  /// network error is surfaced instead so the caller can retry.
  Future<MediaCatalog> loadCatalog({bool forceRefresh = false}) async {
    try {
      final raw = await s3.getJsonString(catalogObjectKey);
      if (raw == null) {
        return MediaCatalog.initial();
      }
      final catalog = _decodeCatalog(raw);
      await _writeCache('catalog.json', raw);
      return catalog;
    } on S3Exception {
      if (forceRefresh) {
        rethrow;
      }
      return _readCatalogCache();
    } on FormatException {
      // A corrupt remote document: fall back to the local cache if possible.
      if (forceRefresh) {
        rethrow;
      }
      return _readCatalogCache();
    }
  }

  /// Stamps [catalog] with an [updatedAt] and persists it to Garage and disk.
  Future<void> saveCatalog(MediaCatalog catalog) async {
    final stamped = catalog.copyWith(
      updatedAt: DateTime.now().toUtc().toIso8601String(),
    );
    final encoded = jsonEncode(stamped.toJson());
    final bytes = utf8.encode(encoded);
    await s3.putObject(
      catalogObjectKey,
      bytes,
      contentType: 'application/json',
    );
    await _writeCache('catalog.json', encoded);
  }

  Future<MediaCatalog> _readCatalogCache() async {
    final file = await _cacheFile('catalog.json');
    if (!await file.exists()) {
      return MediaCatalog.initial();
    }
    try {
      return _decodeCatalog(await file.readAsString());
    } on FormatException {
      return MediaCatalog.initial();
    }
  }

  MediaCatalog _decodeCatalog(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      throw const FormatException('catalog.json is not a JSON object');
    }
    return MediaCatalog.fromJson(Map<String, dynamic>.from(decoded));
  }

  // ---------------------------------------------------------------------------
  // Progress
  // ---------------------------------------------------------------------------

  /// Loads the progress store, falling back to the local cache when offline.
  Future<ProgressStore> loadProgress() async {
    try {
      final raw = await s3.getJsonString(progressObjectKey);
      if (raw == null) {
        return ProgressStore.empty();
      }
      final store = _decodeProgress(raw);
      await _writeCache('progress.json', raw);
      return store;
    } on S3Exception {
      return _readProgressCache();
    } on FormatException {
      return _readProgressCache();
    }
  }

  /// Persists the progress store to Garage and the local cache.
  Future<void> saveProgress(ProgressStore store) async {
    final encoded = jsonEncode(store.toJson());
    final bytes = utf8.encode(encoded);
    await s3.putObject(
      progressObjectKey,
      bytes,
      contentType: 'application/json',
    );
    await _writeCache('progress.json', encoded);
  }

  Future<ProgressStore> _readProgressCache() async {
    final file = await _cacheFile('progress.json');
    if (!await file.exists()) {
      return ProgressStore.empty();
    }
    try {
      return _decodeProgress(await file.readAsString());
    } on FormatException {
      return ProgressStore.empty();
    }
  }

  ProgressStore _decodeProgress(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      throw const FormatException('progress.json is not a JSON object');
    }
    return ProgressStore.fromJson(Map<String, dynamic>.from(decoded));
  }

  // ---------------------------------------------------------------------------
  // Cache helpers
  // ---------------------------------------------------------------------------

  Future<void> _writeCache(String name, String contents) async {
    try {
      final file = await _cacheFile(name);
      await file.writeAsString(contents, flush: true);
    } on FileSystemException {
      // Cache writes are best-effort and must never fail a save.
    }
  }
}
