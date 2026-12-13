import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../config/s3_config.dart';
import '../s3/s3_client.dart';
import '../server/medea_server_client.dart';
import 'secure_key_value_store.dart';
import 'source_models.dart';

/// The complete, unordered set of sources a device can reach.
@immutable
class SourceRegistry {
  const SourceRegistry({this.version = 2, this.entries = const <MediaSourceEntry>[]});

  factory SourceRegistry.empty() => const SourceRegistry();

  final int version;
  final List<MediaSourceEntry> entries;

  /// Only the enabled entries, preserving registry order.
  List<MediaSourceEntry> get enabledEntries =>
      entries.where((entry) => entry.enabled).toList(growable: false);

  bool get isEmpty => entries.isEmpty;
  bool get isNotEmpty => entries.isNotEmpty;

  List<MedeaServerSource> get serverSources =>
      entries.whereType<MedeaServerSource>().toList(growable: false);

  List<RawS3Source> get rawS3Sources =>
      entries.whereType<RawS3Source>().toList(growable: false);

  List<LocalFolderSource> get localSources =>
      entries.whereType<LocalFolderSource>().toList(growable: false);

  /// Returns the entry with [id], or `null` when absent.
  MediaSourceEntry? byId(String id) {
    for (final entry in entries) {
      if (entry.id == id) {
        return entry;
      }
    }
    return null;
  }

  /// Returns a new registry with [entry] added or replacing an existing id.
  SourceRegistry withEntry(MediaSourceEntry entry) {
    final next = <MediaSourceEntry>[
      for (final existing in entries)
        if (existing.id != entry.id) existing,
      entry,
    ];
    return SourceRegistry(version: version, entries: next);
  }

  /// Returns a new registry with [entry] replaced by its `id`.
  SourceRegistry replace(MediaSourceEntry entry) => withEntry(entry);

  /// Returns a new registry without the entry whose id is [id].
  SourceRegistry without(String id) {
    return SourceRegistry(
      version: version,
      entries: entries
          .where((entry) => entry.id != id)
          .toList(growable: false),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'version': version,
    'entries': entries.map((entry) => entry.toJson()).toList(),
  };

  /// Non-secret mirror used for the plain-text prefs copy.
  Map<String, dynamic> toMirrorJson() => <String, dynamic>{
    'version': version,
    'entries': entries.map((entry) => entry.toMirrorJson()).toList(),
  };

  factory SourceRegistry.fromJson(Map<String, dynamic> json) {
    final raw = json['entries'];
    final entries = raw is List
        ? raw
              .whereType<Map>()
              .map(
                (element) =>
                    mediaSourceEntryFromJson(Map<String, dynamic>.from(element)),
              )
              .toList(growable: false)
        : const <MediaSourceEntry>[];
    return SourceRegistry(
      version: _asInt(json['version']) ?? 2,
      entries: entries,
    );
  }
}

/// Loads, migrates, and persists [SourceRegistry].
///
/// The full registry (including secrets) is written to the OS keyring under
/// [registryKey]. A non-secret mirror is written to
/// `appSupportDir/medea/sources.json` so the plain-text prefs store can describe
/// the connections without ever touching a token.
class SourceRegistryRepository {
  SourceRegistryRepository({
    SecureKeyValueStore? store,
    Directory? directory,
  }) : _store = store ?? FlutterSecureKeyValueStore(),
       _directoryOverride = directory;

  /// Secure-storage key holding the full registry JSON.
  static const String registryKey = 'medea_sources_registry';

  /// Legacy v1.1/6A/6B single raw-S3 configuration key.
  static const String legacyS3Key = 'medea_s3_config';

  /// Legacy v1.1/6A/6B single Medea server configuration key.
  static const String legacyServerKey = 'medea_server_config';

  /// File name of the non-secret mirror under the `medea` support directory.
  static const String mirrorFileName = 'sources.json';

  final SecureKeyValueStore _store;
  final Directory? _directoryOverride;
  Directory? _resolvedDirectory;

  Future<Directory> _directory() async {
    final injected = _directoryOverride;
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

  /// Loads the registry, migrating any legacy single configuration on first use.
  Future<SourceRegistry> load() async {
    final raw = await _store.read(registryKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          return SourceRegistry.fromJson(Map<String, dynamic>.from(decoded));
        }
      } catch (error) {
        debugPrint('SourceRegistryRepository: registry unreadable: $error');
      }
    }

    final migrated = await _migrateLegacy();
    // Persist even an empty registry so migration is not attempted again.
    await save(migrated);
    return migrated;
  }

  /// Persists [registry] to secure storage and refreshes the plain-text mirror.
  Future<void> save(SourceRegistry registry) async {
    await _store.write(registryKey, jsonEncode(registry.toJson()));
    await _writeMirror(registry);
  }

  /// Removes the registry and its mirror.
  Future<void> clear() async {
    await _store.delete(registryKey);
    try {
      final file = File('${(await _directory()).path}/$mirrorFileName');
      if (await file.exists()) {
        await file.delete();
      }
    } on FileSystemException {
      // Best effort.
    }
  }

  Future<void> _writeMirror(SourceRegistry registry) async {
    try {
      final directory = await _directory();
      final file = File('${directory.path}/$mirrorFileName');
      await file.writeAsString(jsonEncode(registry.toMirrorJson()), flush: true);
    } on FileSystemException {
      // The secure copy remains authoritative; a mirror failure is harmless.
    }
  }

  Future<SourceRegistry> _migrateLegacy() async {
    final entries = <MediaSourceEntry>[];

    // Legacy raw S3 config → one RawS3Source.
    final legacyS3 = await _readLegacyMap(legacyS3Key);
    if (legacyS3 != null) {
      final config = S3Config.fromJson(legacyS3);
      if (config.isValid) {
        entries.add(
          RawS3Source(
            id: 'raws3-legacy',
            label: _rawS3Label(config),
            s3Config: config,
          ),
        );
      }
    }

    // Legacy server config → one MedeaServerSource.
    final legacyServer = await _readLegacyMap(legacyServerKey);
    if (legacyServer != null) {
      final serverUrl = legacyServer['serverUrl']?.toString() ?? '';
      final token = legacyServer['token']?.toString() ?? '';
      final username = legacyServer['username']?.toString() ?? '';
      if (serverUrl.isNotEmpty && token.isNotEmpty) {
        entries.add(
          MedeaServerSource(
            id: 'server-legacy',
            label: _serverLabel(serverUrl, username),
            serverUrl: serverUrl,
            username: username,
            role: legacyServer['role']?.toString() ?? 'user',
            token: token,
            userId: legacyServer['userId']?.toString(),
          ),
        );
      }
    }

    // Legacy local folders (from prefs.json) → one LocalFolderSource each.
    final directories = await _readLegacyLocalDirectories();
    for (var index = 0; index < directories.length; index++) {
      final path = directories[index].trim();
      if (path.isEmpty) {
        continue;
      }
      entries.add(
        LocalFolderSource(
          id: 'local-legacy-$index',
          label: _folderLabel(path),
          directoryPath: path,
        ),
      );
    }

    return SourceRegistry(entries: entries);
  }

  Future<Map<String, dynamic>?> _readLegacyMap(String key) async {
    final raw = await _store.read(key);
    if (raw == null || raw.isEmpty) {
      return null;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    } catch (error) {
      debugPrint('SourceRegistryRepository: legacy "$key" unreadable: $error');
    }
    return null;
  }

  Future<List<String>> _readLegacyLocalDirectories() async {
    try {
      final directory = await _directory();
      final file = File('${directory.path}/prefs.json');
      if (!await file.exists()) {
        return const <String>[];
      }
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) {
        return const <String>[];
      }
      final raw = decoded['localDirectories'];
      if (raw is! List) {
        return const <String>[];
      }
      return raw
          .map((element) => element.toString())
          .where((path) => path.trim().isNotEmpty)
          .toList(growable: false);
    } on FileSystemException {
      return const <String>[];
    } on FormatException {
      return const <String>[];
    }
  }

  static String _rawS3Label(S3Config config) {
    final bucket = config.bucket.trim();
    return bucket.isEmpty ? 'S3 Bucket' : bucket;
  }

  static String _serverLabel(String serverUrl, String username) {
    final host = Uri.tryParse(serverUrl)?.host;
    final name = (host == null || host.isEmpty) ? serverUrl : host;
    return username.isEmpty ? name : '$name ($username)';
  }

  static String _folderLabel(String path) {
    final normalized = path.replaceAll('\\', '/');
    final segments = normalized.split('/').where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty) {
      return path;
    }
    return segments.last;
  }

}

int? _asInt(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  return int.tryParse(value?.toString() ?? '');
}

/// Owns the live clients for every configured source and resolves them by
/// `sourceId`.
///
/// Clients are created lazily and cached so a single [SourceRuntime] can serve
/// the whole app. Call [dispose] when the owning widget is destroyed.
class SourceRuntime {
  SourceRuntime({required this.registry});

  final SourceRegistry registry;

  final Map<String, S3Client> _s3Clients = <String, S3Client>{};
  final Map<String, MedeaServerClient> _serverClients = <String, MedeaServerClient>{};

  /// Enabled raw-S3 sources, in registry order.
  List<RawS3Source> get rawS3Sources =>
      registry.rawS3Sources.where((source) => source.enabled).toList(growable: false);

  /// Enabled Medea server sources, in registry order.
  List<MedeaServerSource> get serverSources => registry.serverSources
      .where((source) => source.enabled)
      .toList(growable: false);

  /// Enabled local-folder sources, in registry order.
  List<LocalFolderSource> get localSources => registry.localSources
      .where((source) => source.enabled)
      .toList(growable: false);

  /// Resolves the [S3Client] for [sourceId].
  ///
  /// When [sourceId] is `null` or unknown the first enabled raw-S3 source is
  /// used, preserving the single-connection behaviour for older call sites.
  S3Client? s3For(String? sourceId) {
    final source = _resolveRawS3(sourceId);
    if (source == null) {
      return null;
    }
    return _s3Clients.putIfAbsent(
      source.id,
      () => S3Client(config: source.s3Config),
    );
  }

  /// Resolves the [MedeaServerClient] for [sourceId].
  MedeaServerClient? serverFor(String? sourceId) {
    final source = _resolveServer(sourceId);
    if (source == null) {
      return null;
    }
    return _serverClients.putIfAbsent(
      source.id,
      () => MedeaServerClient(config: source.toServerConfig()),
    );
  }

  /// Returns the [MedeaServerSource] owning [sourceId], if any.
  MedeaServerSource? serverSourceFor(String? sourceId) {
    if (sourceId != null) {
      final entry = registry.byId(sourceId);
      if (entry is MedeaServerSource) {
        return entry;
      }
    }
    return serverSources.isEmpty ? null : serverSources.first;
  }

  RawS3Source? _resolveRawS3(String? sourceId) {
    if (sourceId != null) {
      final entry = registry.byId(sourceId);
      if (entry is RawS3Source && entry.enabled) {
        return entry;
      }
    }
    final all = rawS3Sources;
    return all.isEmpty ? null : all.first;
  }

  MedeaServerSource? _resolveServer(String? sourceId) {
    if (sourceId != null) {
      final entry = registry.byId(sourceId);
      if (entry is MedeaServerSource && entry.enabled) {
        return entry;
      }
    }
    final all = serverSources;
    return all.isEmpty ? null : all.first;
  }

  /// Releases every cached client.
  void dispose() {
    for (final client in _s3Clients.values) {
      client.dispose();
    }
    for (final client in _serverClients.values) {
      client.dispose();
    }
    _s3Clients.clear();
    _serverClients.clear();
  }
}
