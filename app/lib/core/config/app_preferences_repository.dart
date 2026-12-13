import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../theme/medea_theme.dart';

/// Sentinel used by [AppPreferences.copyWith] to clear a nullable field.
const Object _unset = Object();

/// Non-secret, per-install preferences persisted at
/// `<appSupportDir>/medea/prefs.json`.
///
/// Unlike [S3Config] these are not credentials, so they live in a plain JSON
/// file rather than the OS keyring. They power zero-setup offline mode:
///
/// * [deviceId] is a stable UUID v4 generated once and used for per-device
///   progress files in the bucket.
/// * [localDirectories] are the folders the local media source scans.
/// * [activeProfileId] is the currently selected [UserProfile], if any.
@immutable
class AppPreferences {
  const AppPreferences({
    required this.deviceId,
    this.localDirectories = const <String>[],
    this.activeProfileId,
    this.activeClientProfileId,
    this.accent = MedeaAccent.crimson,
  });

  /// Stable per-install identifier (UUID v4).
  final String deviceId;

  /// Folders scanned by the local media source.
  final List<String> localDirectories;

  /// Currently active user profile id, or `null` when running local-only.
  final String? activeProfileId;

  /// Currently active client-side profile id (see `ClientProfile`), or `null`
  /// when no client profile is selected.
  final String? activeClientProfileId;

  /// Selected accent preset for the dark UI.
  final MedeaAccent accent;

  /// Whether any local folder has been configured.
  bool get hasLocalDirectories => localDirectories.isNotEmpty;

  AppPreferences copyWith({
    String? deviceId,
    List<String>? localDirectories,
    Object? activeProfileId = _unset,
    Object? activeClientProfileId = _unset,
    MedeaAccent? accent,
  }) {
    return AppPreferences(
      deviceId: deviceId ?? this.deviceId,
      localDirectories: localDirectories ?? this.localDirectories,
      activeProfileId: identical(activeProfileId, _unset)
          ? this.activeProfileId
          : activeProfileId as String?,
      activeClientProfileId: identical(activeClientProfileId, _unset)
          ? this.activeClientProfileId
          : activeClientProfileId as String?,
      accent: accent ?? this.accent,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'deviceId': deviceId,
      'localDirectories': localDirectories,
      'activeProfileId': activeProfileId,
      'activeClientProfileId': activeClientProfileId,
      'accent': accent.name,
    };
  }

  factory AppPreferences.fromJson(Map<String, dynamic> json) {
    final raw = json['localDirectories'];
    final directories = raw is List
        ? raw
            .map((element) => element.toString())
            .where((path) => path.trim().isNotEmpty)
            .toList(growable: false)
        : const <String>[];
    final rawProfile = json['activeProfileId']?.toString();
    final rawClientProfile = json['activeClientProfileId']?.toString();
    final rawAccent = json['accent']?.toString();
    final accent = MedeaAccent.values.firstWhere(
      (value) => value.name == rawAccent,
      orElse: () => MedeaAccent.crimson,
    );
    return AppPreferences(
      deviceId: json['deviceId']?.toString() ?? '',
      localDirectories: directories,
      activeProfileId: (rawProfile == null || rawProfile.isEmpty)
          ? null
          : rawProfile,
      activeClientProfileId:
          (rawClientProfile == null || rawClientProfile.isEmpty)
              ? null
              : rawClientProfile,
      accent: accent,
    );
  }
}

/// Generates a lowercase RFC 4122 UUID v4 string.
///
/// A [Random] may be injected for deterministic tests; production callers use
/// [Random.secure].
String generateUuidV4([Random? random]) {
  final rng = random ?? Random.secure();
  final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40; // version 4
  bytes[8] = (bytes[8] & 0x3f) | 0x80; // variant 10xx
  final hex = bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();
  return '${hex.substring(0, 8)}-'
      '${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-'
      '${hex.substring(16, 20)}-'
      '${hex.substring(20)}';
}

/// Loads and persists [AppPreferences] as plain JSON.
///
/// The first [load] on a fresh install generates and writes a [deviceId] so it
/// is stable for the lifetime of the installation.
class AppPreferencesRepository {
  AppPreferencesRepository({Directory? directory})
    : _directoryOverride = directory;

  final Directory? _directoryOverride;

  Directory? _resolvedDirectory;
  AppPreferences? _cached;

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

  Future<File> _file() async {
    final directory = await _directory();
    return File('${directory.path}/prefs.json');
  }

  /// Loads the preferences, generating and persisting a [deviceId] on first use.
  Future<AppPreferences> load() async {
    final cached = _cached;
    if (cached != null) {
      return cached;
    }

    AppPreferences prefs;
    try {
      final file = await _file();
      if (await file.exists()) {
        prefs = _decode(await file.readAsString());
      } else {
        prefs = const AppPreferences(deviceId: '');
      }
    } on FileSystemException {
      prefs = const AppPreferences(deviceId: '');
    } on FormatException {
      prefs = const AppPreferences(deviceId: '');
    }

    if (prefs.deviceId.isEmpty) {
      prefs = prefs.copyWith(deviceId: generateUuidV4());
      await _persist(prefs);
    }

    _cached = prefs;
    return prefs;
  }

  /// Persists [prefs], replacing any previously stored values.
  Future<void> save(AppPreferences prefs) async {
    _cached = prefs;
    await _persist(prefs);
  }

  AppPreferences _decode(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      throw const FormatException('prefs.json is not a JSON object');
    }
    return AppPreferences.fromJson(Map<String, dynamic>.from(decoded));
  }

  Future<void> _persist(AppPreferences prefs) async {
    try {
      final file = await _file();
      await file.writeAsString(jsonEncode(prefs.toJson()), flush: true);
    } on FileSystemException {
      // Preferences writes are best-effort; the in-memory copy still works.
    }
  }
}
