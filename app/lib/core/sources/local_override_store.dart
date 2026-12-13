import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../catalog/catalog_models.dart';

/// Persists metadata edits for locally scanned media.
///
/// Local folders have no writable catalog on the device, so post-upload edits
/// are stored separately in `<appSupportDir>/medea/local_overrides.json` and
/// merged back over the live scan by [LocalMediaSource.scan]. Each entry holds a
/// full serialized [MediaItem], keyed by its generated id.
class LocalOverrideStore {
  LocalOverrideStore({Directory? directory}) : _directoryOverride = directory;

  /// File name of the overrides document under the `medea` support directory.
  static const String fileName = 'local_overrides.json';

  final Directory? _directoryOverride;
  Directory? _resolvedDirectory;
  Map<String, MediaItem>? _cache;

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
    return File('${directory.path}/$fileName');
  }

  /// Loads every stored override, keyed by item id.
  Future<Map<String, MediaItem>> load() async {
    final cached = _cache;
    if (cached != null) {
      return Map<String, MediaItem>.unmodifiable(cached);
    }
    final map = <String, MediaItem>{};
    try {
      final file = await _file();
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map) {
          decoded.forEach((key, value) {
            if (value is Map) {
              map[key.toString()] = MediaItem.fromJson(
                Map<String, dynamic>.from(value),
              );
            }
          });
        }
      }
    } on FileSystemException catch (error) {
      debugPrint('LocalOverrideStore: read failed: $error');
    } on FormatException catch (error) {
      debugPrint('LocalOverrideStore: malformed overrides: $error');
    }
    _cache = map;
    return Map<String, MediaItem>.unmodifiable(map);
  }

  /// Writes [item] as the override for its id and returns the updated map.
  Future<Map<String, MediaItem>> saveOverride(MediaItem item) async {
    final map = Map<String, MediaItem>.from(await load());
    map[item.id] = item;
    await _persist(map);
    return Map<String, MediaItem>.unmodifiable(map);
  }

  /// Removes the override for [id] and returns the updated map.
  Future<Map<String, MediaItem>> remove(String id) async {
    final map = Map<String, MediaItem>.from(await load())..remove(id);
    await _persist(map);
    return Map<String, MediaItem>.unmodifiable(map);
  }

  /// Overlays every stored override onto [items] by id, preserving unknown ids.
  List<MediaItem> applyTo(
    Iterable<MediaItem> items,
    Map<String, MediaItem> overrides,
  ) {
    return <MediaItem>[
      for (final item in items) _merge(item, overrides[item.id]),
    ];
  }

  MediaItem _merge(MediaItem base, MediaItem? override) {
    if (override == null) {
      return base;
    }
    return base.copyWith(
      libraryId: override.libraryId,
      title: override.title,
      originalTitle: override.originalTitle,
      overview: override.overview,
      year: override.year,
      rating: override.rating,
      genres: override.genres,
      posterKey: override.posterKey,
      backdropKey: override.backdropKey,
      posterUrl: override.posterUrl,
      backdropUrl: override.backdropUrl,
    );
  }

  Future<void> _persist(Map<String, MediaItem> map) async {
    _cache = map;
    try {
      final file = await _file();
      final payload = <String, dynamic>{
        for (final entry in map.entries) entry.key: entry.value.toJson(),
      };
      await file.writeAsString(jsonEncode(payload), flush: true);
    } on FileSystemException catch (error) {
      debugPrint('LocalOverrideStore: write failed: $error');
    }
  }
}
