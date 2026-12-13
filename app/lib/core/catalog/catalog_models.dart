import 'package:flutter/foundation.dart';

import '../sources/source_models.dart';

/// The kind of content a library holds.
enum LibraryType { movie, series, anime }

/// Serializes [LibraryType] to its stable string form.
String libraryTypeToJson(LibraryType type) => switch (type) {
  LibraryType.movie => 'movie',
  LibraryType.series => 'series',
  LibraryType.anime => 'anime',
};

/// Parses a [LibraryType], defaulting to [LibraryType.movie] when unknown.
LibraryType libraryTypeFromJson(Object? value) {
  return switch (value) {
    'series' => LibraryType.series,
    'anime' => LibraryType.anime,
    _ => LibraryType.movie,
  };
}

// ---------------------------------------------------------------------------
// Small parsing helpers shared by the models below.
// ---------------------------------------------------------------------------

int? _asInt(Object? value) {
  if (value == null) {
    return null;
  }
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  return int.tryParse(value.toString());
}

double? _asDouble(Object? value) {
  if (value == null) {
    return null;
  }
  if (value is double) {
    return value;
  }
  if (value is num) {
    return value.toDouble();
  }
  return double.tryParse(value.toString());
}

List<String> _asStringList(Object? value) {
  if (value is List) {
    return value.map((element) => element.toString()).toList(growable: false);
  }
  return const <String>[];
}

List<Map<String, dynamic>> _asObjectList(Object? value) {
  if (value is List) {
    return value
        .whereType<Map>()
        .map((element) => Map<String, dynamic>.from(element))
        .toList(growable: false);
  }
  return const <Map<String, dynamic>>[];
}

/// Sentinel used by `copyWith` so callers can explicitly clear nullable fields.
const Object _unset = Object();

/// A media library (e.g. Movies, Series, Anime).
@immutable
class MediaLibrary {
  const MediaLibrary({
    required this.id,
    required this.name,
    required this.type,
    required this.sortOrder,
  });

  /// Stable identifier: `'movies'`, `'series'` or `'anime'`.
  final String id;

  /// Human readable name shown in the UI.
  final String name;

  /// Content type this library stores.
  final LibraryType type;

  /// Ordering hint used when listing libraries.
  final int sortOrder;

  MediaLibrary copyWith({
    String? id,
    String? name,
    LibraryType? type,
    int? sortOrder,
  }) {
    return MediaLibrary(
      id: id ?? this.id,
      name: name ?? this.name,
      type: type ?? this.type,
      sortOrder: sortOrder ?? this.sortOrder,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'name': name,
      'type': libraryTypeToJson(type),
      'sortOrder': sortOrder,
    };
  }

  factory MediaLibrary.fromJson(Map<String, dynamic> json) {
    return MediaLibrary(
      id: json['id']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      type: libraryTypeFromJson(json['type']),
      sortOrder: _asInt(json['sortOrder']) ?? 0,
    );
  }
}

/// A single sidecar subtitle track.
@immutable
class SubtitleTrack {
  const SubtitleTrack({
    required this.id,
    required this.lang,
    required this.label,
    required this.format,
    required this.storageKey,
    this.localPath,
  });

  /// Stable identifier (usually the S3 key or a slug).
  final String id;

  /// ISO-ish language code, e.g. `en`, `ja`.
  final String lang;

  /// Display label, e.g. `English (SDH)`.
  final String label;

  /// Subtitle format: `'ass'`, `'srt'` or `'vtt'`.
  final String format;

  /// Object key in the bucket.
  final String storageKey;

  /// Absolute path on disk for a local sidecar subtitle file, when this track
  /// belongs to a [`MediaSourceType.local`] item.
  final String? localPath;

  SubtitleTrack copyWith({
    String? id,
    String? lang,
    String? label,
    String? format,
    String? storageKey,
    Object? localPath = _unset,
  }) {
    return SubtitleTrack(
      id: id ?? this.id,
      lang: lang ?? this.lang,
      label: label ?? this.label,
      format: format ?? this.format,
      storageKey: storageKey ?? this.storageKey,
      localPath: identical(localPath, _unset)
          ? this.localPath
          : localPath as String?,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'lang': lang,
      'label': label,
      'format': format,
      'storageKey': storageKey,
      'localPath': localPath,
    };
  }

  factory SubtitleTrack.fromJson(Map<String, dynamic> json) {
    return SubtitleTrack(
      id: json['id']?.toString() ?? '',
      lang: json['lang']?.toString() ?? '',
      label: json['label']?.toString() ?? '',
      format: json['format']?.toString() ?? 'srt',
      storageKey: json['storageKey']?.toString() ?? '',
      localPath: json['localPath']?.toString(),
    );
  }
}

/// A single sidecar external audio track.
@immutable
class AudioTrack {
  const AudioTrack({
    required this.id,
    required this.lang,
    required this.label,
    required this.format,
    required this.storageKey,
    this.localPath,
  });

  /// Stable identifier (usually the S3 key or a slug).
  final String id;

  /// ISO-ish language code, e.g. `en`, `ja`.
  final String lang;

  /// Display label, e.g. `Japanese (5.1)`.
  final String label;

  /// Audio format: `'mka'`, `'m4a'`, `'aac'`, …
  final String format;

  /// Object key in the bucket.
  final String storageKey;

  /// Absolute path on disk for a local external audio file, when this track
  /// belongs to a [`MediaSourceType.local`] item.
  final String? localPath;

  AudioTrack copyWith({
    String? id,
    String? lang,
    String? label,
    String? format,
    String? storageKey,
    Object? localPath = _unset,
  }) {
    return AudioTrack(
      id: id ?? this.id,
      lang: lang ?? this.lang,
      label: label ?? this.label,
      format: format ?? this.format,
      storageKey: storageKey ?? this.storageKey,
      localPath: identical(localPath, _unset)
          ? this.localPath
          : localPath as String?,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'lang': lang,
      'label': label,
      'format': format,
      'storageKey': storageKey,
      'localPath': localPath,
    };
  }

  factory AudioTrack.fromJson(Map<String, dynamic> json) {
    return AudioTrack(
      id: json['id']?.toString() ?? '',
      lang: json['lang']?.toString() ?? '',
      label: json['label']?.toString() ?? '',
      format: json['format']?.toString() ?? 'mka',
      storageKey: json['storageKey']?.toString() ?? '',
      localPath: json['localPath']?.toString(),
    );
  }
}

/// One episode of a series/anime.
@immutable
class EpisodeItem {
  const EpisodeItem({
    required this.id,
    required this.seasonNumber,
    required this.episodeNumber,
    required this.title,
    required this.overview,
    required this.storageKey,
    required this.fileName,
    required this.sizeBytes,
    required this.durationSec,
    required this.subtitles,
    required this.addedAt,
    this.audioTracks = const <AudioTrack>[],
    this.localFilePath,
  });

  final String id;
  final int seasonNumber;
  final int episodeNumber;
  final String title;
  final String overview;

  /// Object key of the video file.
  final String storageKey;

  /// Original file name shown in the UI.
  final String fileName;

  /// File size in bytes.
  final int sizeBytes;

  /// Duration in seconds when known, otherwise `null`.
  final int? durationSec;

  final List<SubtitleTrack> subtitles;

  /// External audio tracks shipped alongside the episode file.
  final List<AudioTrack> audioTracks;

  /// ISO-8601 timestamp of when the episode was added.
  final String addedAt;

  /// Absolute path on disk for a locally scanned episode file.
  final String? localFilePath;

  EpisodeItem copyWith({
    String? id,
    int? seasonNumber,
    int? episodeNumber,
    String? title,
    String? overview,
    String? storageKey,
    String? fileName,
    int? sizeBytes,
    Object? durationSec = _unset,
    List<SubtitleTrack>? subtitles,
    List<AudioTrack>? audioTracks,
    String? addedAt,
    Object? localFilePath = _unset,
  }) {
    return EpisodeItem(
      id: id ?? this.id,
      seasonNumber: seasonNumber ?? this.seasonNumber,
      episodeNumber: episodeNumber ?? this.episodeNumber,
      title: title ?? this.title,
      overview: overview ?? this.overview,
      storageKey: storageKey ?? this.storageKey,
      fileName: fileName ?? this.fileName,
      sizeBytes: sizeBytes ?? this.sizeBytes,
      durationSec: identical(durationSec, _unset)
          ? this.durationSec
          : durationSec as int?,
      subtitles: subtitles ?? this.subtitles,
      audioTracks: audioTracks ?? this.audioTracks,
      addedAt: addedAt ?? this.addedAt,
      localFilePath: identical(localFilePath, _unset)
          ? this.localFilePath
          : localFilePath as String?,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'seasonNumber': seasonNumber,
      'episodeNumber': episodeNumber,
      'title': title,
      'overview': overview,
      'storageKey': storageKey,
      'fileName': fileName,
      'sizeBytes': sizeBytes,
      'durationSec': durationSec,
      'subtitles': subtitles.map((track) => track.toJson()).toList(),
      'audioTracks': audioTracks.map((track) => track.toJson()).toList(),
      'addedAt': addedAt,
      'localFilePath': localFilePath,
    };
  }

  factory EpisodeItem.fromJson(Map<String, dynamic> json) {
    return EpisodeItem(
      id: json['id']?.toString() ?? '',
      seasonNumber: _asInt(json['seasonNumber']) ?? 1,
      episodeNumber: _asInt(json['episodeNumber']) ?? 1,
      title: json['title']?.toString() ?? '',
      overview: json['overview']?.toString() ?? '',
      storageKey: json['storageKey']?.toString() ?? '',
      fileName: json['fileName']?.toString() ?? '',
      sizeBytes: _asInt(json['sizeBytes']) ?? 0,
      durationSec: _asInt(json['durationSec']),
      subtitles: _asObjectList(json['subtitles'])
          .map(SubtitleTrack.fromJson)
          .toList(growable: false),
      audioTracks: _asObjectList(json['audioTracks'])
          .map(AudioTrack.fromJson)
          .toList(growable: false),
      addedAt: json['addedAt']?.toString() ?? '',
      localFilePath: json['localFilePath']?.toString(),
    );
  }
}

/// A catalog entry: either a movie or a series/anime with episodes.
@immutable
class MediaItem {
  const MediaItem({
    required this.id,
    required this.libraryId,
    required this.type,
    required this.title,
    required this.originalTitle,
    required this.overview,
    required this.year,
    required this.rating,
    required this.genres,
    required this.tmdbId,
    required this.anilistId,
    required this.posterKey,
    required this.backdropKey,
    required this.storageKey,
    required this.fileName,
    required this.sizeBytes,
    required this.subtitles,
    required this.episodes,
    required this.addedAt,
    this.audioTracks = const <AudioTrack>[],
    this.sourceType = MediaSourceType.rawS3,
    this.localFilePath,
    this.storageId,
    this.posterUrl,
    this.backdropUrl,
    this.sourceId,
  });

  /// Slug or UUID identifier, unique across the catalog.
  final String id;

  /// Owning library id (`'movies'`, `'series'`, `'anime'`).
  final String libraryId;

  /// `'movie'` or `'series'`.
  final String type;

  final String title;
  final String? originalTitle;
  final String overview;
  final int? year;
  final double? rating;
  final List<String> genres;

  /// TMDB identifier when sourced from TMDB.
  final int? tmdbId;

  /// AniList identifier when sourced from AniList.
  final int? anilistId;

  /// Key such as `assets/posters/<id>.jpg`.
  final String? posterKey;

  /// Key such as `assets/backdrops/<id>.jpg`.
  final String? backdropKey;

  /// Video object key (movies only).
  final String? storageKey;

  /// Original video file name (movies only).
  final String? fileName;

  /// Video size in bytes (movies only).
  final int? sizeBytes;

  /// Movie-level subtitle tracks.
  final List<SubtitleTrack> subtitles;

  /// Movie-level external audio tracks.
  final List<AudioTrack> audioTracks;

  /// Episodes for series/anime.
  final List<EpisodeItem> episodes;

  /// ISO-8601 timestamp of when the item was added.
  final String addedAt;

  /// Where this item's playable media lives.
  final MediaSourceType sourceType;

  /// Absolute path on disk for a locally scanned movie file (movies only).
  final String? localFilePath;

  /// Identifier of the storage node this item lives on (server mode).
  final String? storageId;

  /// Presigned poster URL minted by the Medea server (server mode).
  final String? posterUrl;

  /// Presigned backdrop URL minted by the Medea server (server mode).
  final String? backdropUrl;

  /// Id of the registry source that owns this item, so playback, subtitles,
  /// progress and uploads route to the exact source it came from.
  final String? sourceId;

  bool get isMovie => type == 'movie';

  /// Whether this item is backed by a local folder rather than cloud storage.
  bool get isLocal => sourceType == MediaSourceType.local;

  MediaItem copyWith({
    String? id,
    String? libraryId,
    String? type,
    String? title,
    Object? originalTitle = _unset,
    String? overview,
    Object? year = _unset,
    Object? rating = _unset,
    List<String>? genres,
    Object? tmdbId = _unset,
    Object? anilistId = _unset,
    Object? posterKey = _unset,
    Object? backdropKey = _unset,
    Object? storageKey = _unset,
    Object? fileName = _unset,
    Object? sizeBytes = _unset,
    List<SubtitleTrack>? subtitles,
    List<AudioTrack>? audioTracks,
    List<EpisodeItem>? episodes,
    String? addedAt,
    MediaSourceType? sourceType,
    Object? localFilePath = _unset,
    Object? storageId = _unset,
    Object? posterUrl = _unset,
    Object? backdropUrl = _unset,
    Object? sourceId = _unset,
  }) {
    return MediaItem(
      id: id ?? this.id,
      libraryId: libraryId ?? this.libraryId,
      type: type ?? this.type,
      title: title ?? this.title,
      originalTitle: identical(originalTitle, _unset)
          ? this.originalTitle
          : originalTitle as String?,
      overview: overview ?? this.overview,
      year: identical(year, _unset) ? this.year : year as int?,
      rating: identical(rating, _unset) ? this.rating : rating as double?,
      genres: genres ?? this.genres,
      tmdbId: identical(tmdbId, _unset) ? this.tmdbId : tmdbId as int?,
      anilistId: identical(anilistId, _unset)
          ? this.anilistId
          : anilistId as int?,
      posterKey: identical(posterKey, _unset)
          ? this.posterKey
          : posterKey as String?,
      backdropKey: identical(backdropKey, _unset)
          ? this.backdropKey
          : backdropKey as String?,
      storageKey: identical(storageKey, _unset)
          ? this.storageKey
          : storageKey as String?,
      fileName: identical(fileName, _unset)
          ? this.fileName
          : fileName as String?,
      sizeBytes: identical(sizeBytes, _unset)
          ? this.sizeBytes
          : sizeBytes as int?,
      subtitles: subtitles ?? this.subtitles,
      audioTracks: audioTracks ?? this.audioTracks,
      episodes: episodes ?? this.episodes,
      addedAt: addedAt ?? this.addedAt,
      sourceType: sourceType ?? this.sourceType,
      localFilePath: identical(localFilePath, _unset)
          ? this.localFilePath
          : localFilePath as String?,
      storageId: identical(storageId, _unset)
          ? this.storageId
          : storageId as String?,
      posterUrl: identical(posterUrl, _unset)
          ? this.posterUrl
          : posterUrl as String?,
      backdropUrl: identical(backdropUrl, _unset)
          ? this.backdropUrl
          : backdropUrl as String?,
      sourceId: identical(sourceId, _unset)
          ? this.sourceId
          : sourceId as String?,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'libraryId': libraryId,
      'type': type,
      'title': title,
      'originalTitle': originalTitle,
      'overview': overview,
      'year': year,
      'rating': rating,
      'genres': genres,
      'tmdbId': tmdbId,
      'anilistId': anilistId,
      'posterKey': posterKey,
      'backdropKey': backdropKey,
      'storageKey': storageKey,
      'fileName': fileName,
      'sizeBytes': sizeBytes,
      'subtitles': subtitles.map((track) => track.toJson()).toList(),
      'audioTracks': audioTracks.map((track) => track.toJson()).toList(),
      'episodes': episodes.map((episode) => episode.toJson()).toList(),
      'addedAt': addedAt,
      'sourceType': mediaSourceTypeToJson(sourceType),
      'localFilePath': localFilePath,
      'storageId': storageId,
      'posterUrl': posterUrl,
      'backdropUrl': backdropUrl,
      'sourceId': sourceId,
    };
  }

  factory MediaItem.fromJson(Map<String, dynamic> json) {
    return MediaItem(
      id: json['id']?.toString() ?? '',
      libraryId: json['libraryId']?.toString() ?? '',
      type: json['type']?.toString() ?? 'movie',
      title: json['title']?.toString() ?? '',
      originalTitle: json['originalTitle']?.toString(),
      overview: json['overview']?.toString() ?? '',
      year: _asInt(json['year']),
      rating: _asDouble(json['rating']),
      genres: _asStringList(json['genres']),
      tmdbId: _asInt(json['tmdbId']),
      anilistId: _asInt(json['anilistId']),
      posterKey: json['posterKey']?.toString(),
      backdropKey: json['backdropKey']?.toString(),
      storageKey: json['storageKey']?.toString(),
      fileName: json['fileName']?.toString(),
      sizeBytes: _asInt(json['sizeBytes']),
      subtitles: _asObjectList(json['subtitles'])
          .map(SubtitleTrack.fromJson)
          .toList(growable: false),
      audioTracks: _asObjectList(json['audioTracks'])
          .map(AudioTrack.fromJson)
          .toList(growable: false),
      episodes: _asObjectList(json['episodes'])
          .map(EpisodeItem.fromJson)
          .toList(growable: false),
      addedAt: json['addedAt']?.toString() ?? '',
      sourceType: mediaSourceTypeFromJson(json['sourceType']),
      localFilePath: json['localFilePath']?.toString(),
      storageId: json['storageId']?.toString(),
      posterUrl: json['posterUrl']?.toString(),
      backdropUrl: json['backdropUrl']?.toString(),
      sourceId: json['sourceId']?.toString(),
    );
  }
}

/// The complete catalog persisted at `meta/catalog.json`.
@immutable
class MediaCatalog {
  const MediaCatalog({
    this.version = 1,
    required this.updatedAt,
    required this.libraries,
    required this.items,
  });

  /// Seeded with the three default libraries on first run.
  factory MediaCatalog.initial() {
    return MediaCatalog(
      updatedAt: DateTime.now().toUtc().toIso8601String(),
      libraries: const <MediaLibrary>[
        MediaLibrary(
          id: 'movies',
          name: 'Movies',
          type: LibraryType.movie,
          sortOrder: 0,
        ),
        MediaLibrary(
          id: 'series',
          name: 'Series',
          type: LibraryType.series,
          sortOrder: 1,
        ),
        MediaLibrary(
          id: 'anime',
          name: 'Anime',
          type: LibraryType.anime,
          sortOrder: 2,
        ),
      ],
      items: const <MediaItem>[],
    );
  }

  final int version;

  /// ISO-8601 timestamp of the last write.
  final String updatedAt;

  final List<MediaLibrary> libraries;
  final List<MediaItem> items;

  /// Returns the items belonging to [libraryId].
  List<MediaItem> itemsForLibrary(String libraryId) {
    return items
        .where((item) => item.libraryId == libraryId)
        .toList(growable: false);
  }

  MediaCatalog copyWith({
    int? version,
    String? updatedAt,
    List<MediaLibrary>? libraries,
    List<MediaItem>? items,
  }) {
    return MediaCatalog(
      version: version ?? this.version,
      updatedAt: updatedAt ?? this.updatedAt,
      libraries: libraries ?? this.libraries,
      items: items ?? this.items,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'version': version,
      'updatedAt': updatedAt,
      'libraries': libraries.map((library) => library.toJson()).toList(),
      'items': items.map((item) => item.toJson()).toList(),
    };
  }

  factory MediaCatalog.fromJson(Map<String, dynamic> json) {
    return MediaCatalog(
      version: _asInt(json['version']) ?? 1,
      updatedAt: json['updatedAt']?.toString() ?? '',
      libraries: _asObjectList(json['libraries'])
          .map(MediaLibrary.fromJson)
          .toList(growable: false),
      items: _asObjectList(json['items'])
          .map(MediaItem.fromJson)
          .toList(growable: false),
    );
  }
}

/// Playback position for a movie id or episode id.
@immutable
class WatchProgress {
  const WatchProgress({
    required this.itemId,
    required this.positionSec,
    required this.durationSec,
    required this.completed,
    required this.updatedAt,
  });

  final String itemId;
  final int positionSec;
  final int durationSec;
  final bool completed;

  /// ISO-8601 timestamp of the last update.
  final String updatedAt;

  /// Fraction watched in the range `0.0`–`1.0`.
  double get fraction {
    if (durationSec <= 0) {
      return 0;
    }
    return (positionSec / durationSec).clamp(0.0, 1.0);
  }

  WatchProgress copyWith({
    String? itemId,
    int? positionSec,
    int? durationSec,
    bool? completed,
    String? updatedAt,
  }) {
    return WatchProgress(
      itemId: itemId ?? this.itemId,
      positionSec: positionSec ?? this.positionSec,
      durationSec: durationSec ?? this.durationSec,
      completed: completed ?? this.completed,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'itemId': itemId,
      'positionSec': positionSec,
      'durationSec': durationSec,
      'completed': completed,
      'updatedAt': updatedAt,
    };
  }

  factory WatchProgress.fromJson(Map<String, dynamic> json) {
    return WatchProgress(
      itemId: json['itemId']?.toString() ?? '',
      positionSec: _asInt(json['positionSec']) ?? 0,
      durationSec: _asInt(json['durationSec']) ?? 0,
      completed: json['completed'] as bool? ?? false,
      updatedAt: json['updatedAt']?.toString() ?? '',
    );
  }
}

/// The progress store persisted at `meta/progress.json`.
@immutable
class ProgressStore {
  const ProgressStore({this.version = 1, required this.entries});

  factory ProgressStore.empty() =>
      const ProgressStore(entries: <String, WatchProgress>{});

  final int version;

  /// Keyed by movie id or episode id.
  final Map<String, WatchProgress> entries;

  ProgressStore copyWith({int? version, Map<String, WatchProgress>? entries}) {
    return ProgressStore(
      version: version ?? this.version,
      entries: entries ?? this.entries,
    );
  }

  /// Returns a new store with [progress] inserted under its item id.
  ProgressStore withEntry(WatchProgress progress) {
    return ProgressStore(
      version: version,
      entries: <String, WatchProgress>{...entries, progress.itemId: progress},
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'version': version,
      'entries': entries.map(
        (key, value) => MapEntry<String, dynamic>(key, value.toJson()),
      ),
    };
  }

  factory ProgressStore.fromJson(Map<String, dynamic> json) {
    final raw = json['entries'];
    final entries = <String, WatchProgress>{};
    if (raw is Map) {
      raw.forEach((key, value) {
        if (value is Map) {
          entries[key.toString()] = WatchProgress.fromJson(
            Map<String, dynamic>.from(value),
          );
        }
      });
    }
    return ProgressStore(
      version: _asInt(json['version']) ?? 1,
      entries: entries,
    );
  }
}
