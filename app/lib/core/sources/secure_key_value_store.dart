import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Minimal asynchronous key-value store abstraction.
///
/// Production code wraps `flutter_secure_storage` so secrets never touch a plain
/// JSON file. Tests inject [InMemorySecureKeyValueStore] because the platform
/// keyring (libsecret / KWallet) is unavailable in a unit-test process.
abstract class SecureKeyValueStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// [SecureKeyValueStore] backed by the OS keyring via `flutter_secure_storage`.
class FlutterSecureKeyValueStore implements SecureKeyValueStore {
  FlutterSecureKeyValueStore({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

/// In-memory [SecureKeyValueStore] for unit and widget tests.
class InMemorySecureKeyValueStore implements SecureKeyValueStore {
  InMemorySecureKeyValueStore([Map<String, String>? seed])
    : _data = <String, String>{...?seed};

  final Map<String, String> _data;

  /// Snapshot of the currently stored values (test convenience).
  Map<String, String> get values => Map<String, String>.unmodifiable(_data);

  @override
  Future<String?> read(String key) async => _data[key];

  @override
  Future<void> write(String key, String value) async {
    _data[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _data.remove(key);
  }
}
