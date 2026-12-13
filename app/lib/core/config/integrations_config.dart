import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../sources/secure_key_value_store.dart';

/// App-wide third-party API credentials, stored once for every source.
///
/// Both values are optional: TMDB powers metadata search for raw S3 / local
/// sources; OpenSubtitles powers in-app subtitle downloads. Medea Hub Servers
/// can proxy metadata search themselves, but fall back to [tmdbReadToken] when
/// they cannot.
@immutable
class IntegrationsConfig {
  const IntegrationsConfig({this.tmdbReadToken, this.openSubtitlesApiKey});

  /// TMDB v3 read access token (Bearer).
  final String? tmdbReadToken;

  /// OpenSubtitles REST API key.
  final String? openSubtitlesApiKey;

  /// The empty configuration used before anything is saved.
  static const IntegrationsConfig empty = IntegrationsConfig();

  /// Whether a TMDB token is configured.
  bool get hasTmdb => (tmdbReadToken ?? '').trim().isNotEmpty;

  /// Whether an OpenSubtitles key is configured.
  bool get hasOpenSubtitles =>
      (openSubtitlesApiKey ?? '').trim().isNotEmpty;

  IntegrationsConfig copyWith({
    String? tmdbReadToken,
    String? openSubtitlesApiKey,
  }) {
    return IntegrationsConfig(
      tmdbReadToken: _normalize(tmdbReadToken ?? this.tmdbReadToken),
      openSubtitlesApiKey:
          _normalize(openSubtitlesApiKey ?? this.openSubtitlesApiKey),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'tmdbReadToken': _normalize(tmdbReadToken),
    'openSubtitlesApiKey': _normalize(openSubtitlesApiKey),
  };

  factory IntegrationsConfig.fromJson(Map<String, dynamic> json) {
    return IntegrationsConfig(
      tmdbReadToken: _normalize(json['tmdbReadToken']?.toString()),
      openSubtitlesApiKey: _normalize(
        json['openSubtitlesApiKey']?.toString(),
      ),
    );
  }

  static String? _normalize(String? value) {
    final trimmed = value?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      return null;
    }
    return trimmed;
  }

  @override
  bool operator ==(Object other) {
    return other is IntegrationsConfig &&
        other.tmdbReadToken == tmdbReadToken &&
        other.openSubtitlesApiKey == openSubtitlesApiKey;
  }

  @override
  int get hashCode => Object.hash(tmdbReadToken, openSubtitlesApiKey);
}

/// Loads and persists the single [IntegrationsConfig] in secure storage.
///
/// On first load it migrates any TMDB / OpenSubtitles values that were stored
/// inline in the legacy single S3 configuration so existing users keep their
/// tokens without re-entering them.
class IntegrationsRepository {
  IntegrationsRepository({SecureKeyValueStore? store})
    : _store = store ?? FlutterSecureKeyValueStore();

  /// Secure-storage key holding the integrations JSON.
  static const String storageKey = 'medea_integrations';

  /// Legacy single raw-S3 configuration that may hold inline tokens.
  static const String legacyS3Key = 'medea_s3_config';

  final SecureKeyValueStore _store;

  /// Loads the integrations, migrating legacy inline tokens on first use.
  Future<IntegrationsConfig> load() async {
    final raw = await _store.read(storageKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          return IntegrationsConfig.fromJson(
            Map<String, dynamic>.from(decoded),
          );
        }
      } catch (error) {
        debugPrint('IntegrationsRepository: config unreadable: $error');
      }
    }

    final migrated = await _migrateLegacy();
    await save(migrated);
    return migrated;
  }

  /// Persists [config], replacing any previously saved values.
  Future<void> save(IntegrationsConfig config) async {
    await _store.write(storageKey, jsonEncode(config.toJson()));
  }

  /// Removes the saved integrations.
  Future<void> clear() async {
    await _store.delete(storageKey);
  }

  Future<IntegrationsConfig> _migrateLegacy() async {
    final raw = await _store.read(legacyS3Key);
    if (raw == null || raw.isEmpty) {
      return IntegrationsConfig.empty;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return IntegrationsConfig.empty;
      }
      return IntegrationsConfig.fromJson(Map<String, dynamic>.from(decoded));
    } catch (error) {
      debugPrint('IntegrationsRepository: legacy config unreadable: $error');
      return IntegrationsConfig.empty;
    }
  }
}
