import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../s3/s3_client.dart';
import 'catalog_models.dart';
import 'profile_models.dart';

/// Object key of the catalog document in the bucket.
const String catalogObjectKey = 'meta/catalog.json';

/// Object key of the legacy, single-file watch-progress document in the bucket.
const String progressObjectKey = 'meta/progress.json';

/// Loads and persists the [MediaCatalog] and [ProgressStore].
///
/// The repository supports three modes:
///
/// * **Local-only** ([s3] is `null`): everything is read from and written to the
///   application support directory; no network is touched.
/// * **Raw S3, legacy progress**: a profile is not selected, so watch progress
///   still lives in the shared `meta/progress.json` document.
/// * **Raw S3, per-device progress**: a [profileId] and [deviceId] are set, so
///   each device writes only to `meta/users/{profileId}/devices/{deviceId}.json`
///   and reads are merged with Last-Write-Wins semantics, eliminating the
///   multi-device overwrite conflicts of the shared document.
class CatalogRepository {
  CatalogRepository({
    this.s3,
    this.cacheDirectory,
    this.deviceId = '',
    String? profileId,
  }) {
    this.profileId = (profileId == null || profileId.isEmpty) ? null : profileId;
  }

  /// Catalog object key, exposed for callers/tests.
  static const String catalogKey = catalogObjectKey;

  /// Legacy progress object key, exposed for callers/tests.
  static const String progressKey = progressObjectKey;

  /// S3 client used for remote reads and writes, or `null` when running purely
  /// from local folders.
  final S3Client? s3;

  /// Optional cache directory override (primarily for tests).
  final Directory? cacheDirectory;

  /// Stable per-install device identifier, used for per-device progress files.
  String deviceId;

  /// Currently active profile, or `null` for local-only / legacy mode.
  String? profileId;

  Directory? _resolvedDirectory;

  /// Updates the active [profileId]/[deviceId] without recreating the repository.
  ///
  /// An empty [profileId] clears the profile (falling back to legacy progress).
  void configure({String? profileId, String? deviceId}) {
    this.profileId = (profileId == null || profileId.isEmpty) ? null : profileId;
    if (deviceId != null && deviceId.isNotEmpty) {
      this.deviceId = deviceId;
    }
  }

  /// Whether the repository has no remote backend at all.
  bool get isLocalOnly => s3 == null;

  /// Whether progress is stored per device + profile in the bucket.
  bool get _perDevice =>
      s3 != null &&
      profileId != null &&
      profileId!.isNotEmpty &&
      deviceId.isNotEmpty;

  /// Name of the local progress cache file.
  ///
  /// When a client profile is active the cache is isolated per profile as
  /// `progress_<profileId>.json`; otherwise the legacy `progress_local.json` is
  /// used so local-only and pre-profile installs keep working.
  String get _localProgressFileName {
    final id = profileId;
    if (id == null || id.isEmpty) {
      return 'progress_local.json';
    }
    return 'progress_$id.json';
  }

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
    final client = s3;
    if (client == null) {
      return _readCatalogCache();
    }
    try {
      final raw = await client.getJsonString(catalogObjectKey);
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

  /// Reads the cached catalog from disk without touching the network.
  Future<MediaCatalog> loadCatalogFromCache() => _readCatalogCache();

  /// Stamps [catalog] with an [updatedAt] and persists it to Garage and disk.
  ///
  /// When there is no remote backend only the local cache is written.
  Future<void> saveCatalog(MediaCatalog catalog) async {
    final stamped = catalog.copyWith(
      updatedAt: DateTime.now().toUtc().toIso8601String(),
    );
    final encoded = jsonEncode(stamped.toJson());
    final bytes = utf8.encode(encoded);
    final client = s3;
    if (client != null) {
      await client.putObject(
        catalogObjectKey,
        bytes,
        contentType: 'application/json',
      );
    }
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

  /// Loads the progress store.
  ///
  /// * Local-only: reads the on-disk `progress_local.json` cache.
  /// * Per-device: lists and merges every device file for the active profile,
  ///   falling back to the legacy document when none exist yet.
  /// * Legacy: reads the shared `meta/progress.json`.
  Future<ProgressStore> loadProgress() async {
    final client = s3;
    if (client == null) {
      return _readLocalProgressCache();
    }
    if (_perDevice) {
      return _loadPerDeviceProgress(client);
    }
    try {
      final raw = await client.getJsonString(progressObjectKey);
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

  /// Persists the progress store.
  ///
  /// The local `progress_local.json` cache is always written first so playback
  /// data survives offline. Remote behaviour depends on the active mode.
  Future<void> saveProgress(ProgressStore store) async {
    final encoded = jsonEncode(store.toJson());
    await _writeCache(_localProgressFileName, encoded);

    final client = s3;
    if (client == null) {
      return;
    }

    if (_perDevice) {
      await _pushDeviceProgress(client, store);
      return;
    }

    final bytes = utf8.encode(encoded);
    await client.putObject(
      progressObjectKey,
      bytes,
      contentType: 'application/json',
    );
    await _writeCache('progress.json', encoded);
  }

  /// Lists and merges the per-device progress files for the active profile.
  ///
  /// Falls back to the legacy `meta/progress.json` as a read-only source when no
  /// per-device files exist yet, preserving v1.0 watch history. The freshly
  /// merged store is cached locally and pushed back so this device's file stays
  /// current.
  Future<ProgressStore> _loadPerDeviceProgress(S3Client client) async {
    final prefix = profileDevicesPrefix(profileId!);
    try {
      final keys = await client.listObjectKeys(prefix);
      final deviceKeys = keys
          .where(
            (key) => key.startsWith(prefix) && key.endsWith('.json'),
          )
          .toList(growable: false);

      final remote = <ProgressStore>[];
      if (deviceKeys.isNotEmpty) {
        for (final key in deviceKeys) {
          try {
            final raw = await client.getJsonString(key);
            if (raw == null) {
              continue;
            }
            remote.add(_decodeProgress(raw));
          } on S3Exception {
            // Skip a single unreadable device file; keep the rest.
          } on FormatException {
            // Skip a corrupt device file; keep the rest.
          }
        }
      } else {
        // Legacy fallback: v1.0 users have history in the shared document.
        try {
          final legacyRaw = await client.getJsonString(progressObjectKey);
          if (legacyRaw != null) {
            remote.add(_decodeProgress(legacyRaw));
          }
        } on S3Exception {
          // Ignore: nothing to fall back to.
        } on FormatException {
          // Ignore: corrupt legacy document.
        }
      }

      final local = await _readLocalProgressCache();
      final merged = mergeProgressStores(<ProgressStore>[...remote, local]);

      final encoded = jsonEncode(merged.toJson());
      await _writeCache(_localProgressFileName, encoded);
      await _pushDeviceProgress(client, merged);
      return merged;
    } on S3Exception {
      return _readLocalProgressCache();
    } on FormatException {
      return _readLocalProgressCache();
    }
  }

  /// Best-effort write of this device's progress file.
  Future<void> _pushDeviceProgress(
    S3Client client,
    ProgressStore store,
  ) async {
    if (!_perDevice) {
      return;
    }
    try {
      final encoded = jsonEncode(store.toJson());
      final bytes = utf8.encode(encoded);
      await client.putObject(
        deviceProgressKey(profileId!, deviceId),
        bytes,
        contentType: 'application/json',
      );
    } catch (error) {
      // Persisting progress must never interrupt playback; a later refresh will
      // retry the push.
      debugPrint('CatalogRepository: failed to push device progress: $error');
    }
  }

  /// Reads the local progress cache, merging the per-device local cache with any
  /// legacy `progress.json` cache so nothing is lost across the v1.0 upgrade.
  Future<ProgressStore> _readProgressCache() async {
    final stores = <ProgressStore>[];
    final local = await _readLocalProgressCache();
    stores.add(local);
    final legacy = await _readFileProgress('progress.json');
    if (legacy != null) {
      stores.add(legacy);
    }
    return mergeProgressStores(stores);
  }

  Future<ProgressStore> _readLocalProgressCache() async {
    final scoped = await _readFileProgress(_localProgressFileName);
    if (scoped != null) {
      return scoped;
    }
    final id = profileId;
    if (id != null && id.isNotEmpty) {
      // Migrate the pre-profile cache into the first profile that loads.
      final legacyLocal = await _readFileProgress('progress_local.json');
      if (legacyLocal != null) {
        return legacyLocal;
      }
    }
    // A brand-new install may have a legacy cache but no per-device cache yet.
    final legacy = await _readFileProgress('progress.json');
    return legacy ?? ProgressStore.empty();
  }

  Future<ProgressStore?> _readFileProgress(String name) async {
    final file = await _cacheFile(name);
    if (!await file.exists()) {
      return null;
    }
    try {
      return _decodeProgress(await file.readAsString());
    } on FormatException {
      return null;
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
  // Profiles
  // ---------------------------------------------------------------------------

  /// Loads the profile store from `meta/profiles.json`, with local cache
  /// fallback. Local-only mode reads the cache directly.
  Future<ProfileStore> loadProfiles() async {
    final client = s3;
    if (client == null) {
      return _readProfileCache();
    }
    try {
      final raw = await client.getJsonString(profilesObjectKey);
      if (raw == null) {
        return ProfileStore.empty();
      }
      final store = _decodeProfiles(raw);
      await _writeCache('profiles.json', raw);
      return store;
    } on S3Exception {
      return _readProfileCache();
    } on FormatException {
      return _readProfileCache();
    }
  }

  /// Stamps and persists [store] to `meta/profiles.json` plus the local cache.
  Future<void> saveProfiles(ProfileStore store) async {
    final stamped = store.copyWith(
      updatedAt: DateTime.now().toUtc().toIso8601String(),
    );
    final encoded = jsonEncode(stamped.toJson());
    final client = s3;
    if (client != null) {
      final bytes = utf8.encode(encoded);
      await client.putObject(
        profilesObjectKey,
        bytes,
        contentType: 'application/json',
      );
    }
    await _writeCache('profiles.json', encoded);
  }

  Future<ProfileStore> _readProfileCache() async {
    final file = await _cacheFile('profiles.json');
    if (!await file.exists()) {
      return ProfileStore.empty();
    }
    try {
      return _decodeProfiles(await file.readAsString());
    } on FormatException {
      return ProfileStore.empty();
    }
  }

  ProfileStore _decodeProfiles(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      throw const FormatException('profiles.json is not a JSON object');
    }
    return ProfileStore.fromJson(Map<String, dynamic>.from(decoded));
  }

  // ---------------------------------------------------------------------------
  // Client profiles (client-side only)
  // ---------------------------------------------------------------------------

  /// Loads the locally persisted [ClientProfileStore].
  Future<ClientProfileStore> loadClientProfiles() async {
    final file = await _cacheFile('client_profiles.json');
    if (!await file.exists()) {
      return ClientProfileStore.empty();
    }
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) {
        return ClientProfileStore.empty();
      }
      return ClientProfileStore.fromJson(Map<String, dynamic>.from(decoded));
    } on FormatException {
      return ClientProfileStore.empty();
    }
  }

  /// Persists [store] to the local `client_profiles.json` cache.
  Future<void> saveClientProfiles(ClientProfileStore store) async {
    final stamped = store.copyWith(
      updatedAt: DateTime.now().toUtc().toIso8601String(),
    );
    await _writeCache('client_profiles.json', jsonEncode(stamped.toJson()));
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

/// Merges [stores] into a single [ProgressStore] using Last-Write-Wins per
/// `itemId`, keyed on the UTC [WatchProgress.updatedAt] timestamp.
///
/// Entries with an unparseable `updatedAt` are ignored (unless no newer record
/// exists for that item, in which case they fill the slot). Ties keep the first
/// observed record so ordering stays deterministic.
ProgressStore mergeProgressStores(Iterable<ProgressStore> stores) {
  final merged = <String, WatchProgress>{};
  final mergedAt = <String, DateTime?>{};

  for (final store in stores) {
    for (final entry in store.entries.entries) {
      final itemId = entry.key;
      final incoming = entry.value;
      final incomingAt = DateTime.tryParse(incoming.updatedAt);
      final existing = merged[itemId];

      if (existing == null) {
        merged[itemId] = incoming;
        mergedAt[itemId] = incomingAt;
        continue;
      }

      final existingAt = mergedAt[itemId];
      if (incomingAt == null) {
        // Ignore unparseable incoming unless the existing one is also unparseable.
        if (existingAt == null) {
          merged[itemId] = incoming;
        }
        continue;
      }
      if (existingAt == null) {
        merged[itemId] = incoming;
        mergedAt[itemId] = incomingAt;
        continue;
      }
      if (incomingAt.isAfter(existingAt)) {
        merged[itemId] = incoming;
        mergedAt[itemId] = incomingAt;
      }
    }
  }

  var result = ProgressStore.empty();
  for (final progress in merged.values) {
    result = result.withEntry(progress);
  }
  return result;
}
