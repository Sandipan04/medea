import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../server/medea_server_config.dart';
import 's3_config.dart';

/// Human-readable failure raised when the secure store cannot be read or
/// written.
///
/// On Linux this most commonly happens when no Secret Service daemon
/// (gnome-keyring / KWallet via libsecret) is running, which makes
/// `flutter_secure_storage` throw a platform error.
class ConfigStorageException implements Exception {
  ConfigStorageException(this.message, {this.cause});

  /// Message suitable for showing directly to the user.
  final String message;

  /// The original error, kept for debugging. Never contains secrets.
  final Object? cause;

  @override
  String toString() => 'ConfigStorageException: $message';
}

/// Persists [S3Config] as a single JSON blob in `flutter_secure_storage`.
class ConfigRepository {
  ConfigRepository({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  /// Key under which the whole configuration is stored.
  static const String storageKey = 'medea_s3_config';

  /// Key under which the Medea Hub Server connection is stored.
  static const String serverStorageKey = 'medea_server_config';

  final FlutterSecureStorage _storage;

  /// Loads the saved configuration, or `null` when none has been stored yet.
  Future<S3Config?> load() async {
    final String? raw;
    try {
      raw = await _storage.read(key: storageKey);
    } catch (error) {
      throw ConfigStorageException(_messageFor('read', error), cause: error);
    }

    if (raw == null || raw.isEmpty) {
      return null;
    }

    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Expected a JSON object.');
      }
      return S3Config.fromJson(decoded);
    } catch (error) {
      throw ConfigStorageException(
        'The saved Medea configuration is corrupted and could not be parsed. '
        'Clear it and enter your S3 details again. Details: $error',
        cause: error,
      );
    }
  }

  /// Persists [config], replacing any previously saved configuration.
  Future<void> save(S3Config config) async {
    final encoded = jsonEncode(config.toJson());
    try {
      await _storage.write(key: storageKey, value: encoded);
    } catch (error) {
      throw ConfigStorageException(_messageFor('save', error), cause: error);
    }
  }

  /// Removes the saved configuration.
  Future<void> clear() async {
    try {
      await _storage.delete(key: storageKey);
    } catch (error) {
      throw ConfigStorageException(_messageFor('clear', error), cause: error);
    }
  }

  /// Loads the saved Medea Hub Server connection, or `null` when none is
  /// stored. Kept separate from [S3Config] so Raw S3 and server modes can
  /// coexist on one device.
  Future<MedeaServerConfig?> loadServerConfig() async {
    final String? raw;
    try {
      raw = await _storage.read(key: serverStorageKey);
    } catch (error) {
      throw ConfigStorageException(_messageFor('read', error), cause: error);
    }

    if (raw == null || raw.isEmpty) {
      return null;
    }

    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Expected a JSON object.');
      }
      return MedeaServerConfig.fromJson(decoded);
    } catch (error) {
      throw ConfigStorageException(
        'The saved server connection is corrupted and could not be parsed. '
        'Sign in again to reconnect. Details: $error',
        cause: error,
      );
    }
  }

  /// Persists the Medea Hub Server connection, replacing any previous one.
  Future<void> saveServerConfig(MedeaServerConfig config) async {
    final encoded = jsonEncode(config.toJson());
    try {
      await _storage.write(key: serverStorageKey, value: encoded);
    } catch (error) {
      throw ConfigStorageException(_messageFor('save', error), cause: error);
    }
  }

  /// Removes the saved server connection (sign-out).
  Future<void> clearServerConfig() async {
    try {
      await _storage.delete(key: serverStorageKey);
    } catch (error) {
      throw ConfigStorageException(_messageFor('clear', error), cause: error);
    }
  }

  String _messageFor(String action, Object error) {
    return 'Could not $action the Medea configuration from secure storage. '
        'On Linux, make sure a Secret Service daemon (gnome-keyring or KWallet '
        'via libsecret) is installed and running, then try again. '
        'Details: $error';
  }
}
