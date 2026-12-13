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

/// Default human-readable label for a [MediaSourceType], used when no registry
/// label is available for a variant.
String defaultSourceLabel(MediaSourceType type) => switch (type) {
  MediaSourceType.local => 'Local',
  MediaSourceType.medeaServer => 'OCI Server',
  MediaSourceType.rawS3 => 'Garage S3',
};

/// Extracts a compact quality tag (e.g. `1080p`, `2160p`, `4K`) from [fileName].
String qualityTagFrom(String fileName) {
  if (fileName.isEmpty) {
    return '';
  }
  final lower = fileName.toLowerCase();
  if (lower.contains('2160p')) {
    return '2160p';
  }
  if (lower.contains('4k')) {
    return '4K';
  }
  if (lower.contains('1080p')) {
    return '1080p';
  }
  if (lower.contains('720p')) {
    return '720p';
  }
  if (lower.contains('480p')) {
    return '480p';
  }
  final match = RegExp(r'(\d{3,4})p').firstMatch(lower);
  if (match != null) {
    return '${match.group(1)}p';
  }
  return '';
}

/// Lower value means higher priority: `local` -> `medeaServer` -> `rawS3`.
int mediaSourcePriority(MediaSourceType type) => switch (type) {
  MediaSourceType.local => 0,
  MediaSourceType.medeaServer => 1,
  MediaSourceType.rawS3 => 2,
};

/// Returns [variants] ordered by source priority (local -> medeaServer ->
/// rawS3), preserving insertion order for equal priorities.
List<MediaVariant> orderedVariants(List<MediaVariant> variants) {
  final indexed = <MapEntry<int, MediaVariant>>[];
  for (var i = 0; i < variants.length; i++) {
    indexed.add(MapEntry(i, variants[i]));
  }
  indexed.sort((a, b) {
    final cmp = mediaSourcePriority(a.value.sourceType)
        .compareTo(mediaSourcePriority(b.value.sourceType));
    return cmp != 0 ? cmp : a.key.compareTo(b.key);
  });
  return indexed.map((entry) => entry.value).toList(growable: false);
}

/// Picks the highest-priority variant (local -> medeaServer -> rawS3).
MediaVariant pickPrimaryVariant(List<MediaVariant> variants) {
  return orderedVariants(variants).first;
}

String _subtitleTrackKey(SubtitleTrack track) =>
    '${track.sourceId ?? ''}|${track.storageId ?? ''}|'
    '${track.storageKey}|${track.localPath ?? ''}|${track.id}';

String _audioTrackKey(AudioTrack track) =>
    '${track.sourceId ?? ''}|${track.storageId ?? ''}|'
    '${track.storageKey}|${track.localPath ?? ''}|${track.id}';

/// Aggregates external subtitle tracks from [variants], tagging each track with
/// its owning source and de-duplicating exact repeats.
List<SubtitleTrack> aggregateSubtitleTracks(List<MediaVariant> variants) {
  final seen = <String>{};
  final result = <SubtitleTrack>[];
  for (final variant in orderedVariants(variants)) {
    for (final track in variant.externalSubtitles) {
      final tagged = track.copyWith(
        sourceId: track.sourceId ?? variant.sourceId,
        sourceType: track.sourceType ?? variant.sourceType,
        sourceLabel: track.sourceLabel ?? variant.sourceLabel,
        storageId: track.storageId ?? variant.storageId,
      );
      if (seen.add(_subtitleTrackKey(tagged))) {
        result.add(tagged);
      }
    }
  }
  return result;
}

/// Aggregates external audio tracks from [variants], tagging each track with its
/// owning source and de-duplicating exact repeats.
List<AudioTrack> aggregateAudioTracks(List<MediaVariant> variants) {
  final seen = <String>{};
  final result = <AudioTrack>[];
  for (final variant in orderedVariants(variants)) {
    for (final track in variant.externalAudioTracks) {
      final tagged = track.copyWith(
        sourceId: track.sourceId ?? variant.sourceId,
        sourceType: track.sourceType ?? variant.sourceType,
        sourceLabel: track.sourceLabel ?? variant.sourceLabel,
        storageId: track.storageId ?? variant.storageId,
      );
      if (seen.add(_audioTrackKey(tagged))) {
        result.add(tagged);
      }
    }
  }
  return result;
}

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
    this.sourceId,
    this.sourceType,
    this.sourceLabel,
    this.storageId,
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

  /// Id of the registry source that owns this track, when tracks from several
  /// variants/sources are aggregated together.
  final String? sourceId;

  /// Kind of the owning source, when aggregated across variants.
  final MediaSourceType? sourceType;

  /// Display label of the owning source, e.g. `OCI Server`.
  final String? sourceLabel;

  /// Storage node id of the owning source (server mode).
  final String? storageId;

  SubtitleTrack copyWith({
    String? id,
    String? lang,
    String? label,
    String? format,
    String? storageKey,
    Object? localPath = _unset,
    Object? sourceId = _unset,
    Object? sourceType = _unset,
    Object? sourceLabel = _unset,
    Object? storageId = _unset,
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
      sourceId: identical(sourceId, _unset)
          ? this.sourceId
          : sourceId as String?,
      sourceType: identical(sourceType, _unset)
          ? this.sourceType
          : sourceType as MediaSourceType?,
      sourceLabel: identical(sourceLabel, _unset)
          ? this.sourceLabel
          : sourceLabel as String?,
      storageId: identical(storageId, _unset)
          ? this.storageId
          : storageId as String?,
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
      'sourceId': sourceId,
      'sourceType': sourceType == null
          ? null
          : mediaSourceTypeToJson(sourceType!),
      'sourceLabel': sourceLabel,
      'storageId': storageId,
    };
  }

  factory SubtitleTrack.fromJson(Map<String, dynamic> json) {
    final rawType = json['sourceType'];
    return SubtitleTrack(
      id: json['id']?.toString() ?? '',
      lang: json['lang']?.toString() ?? '',
      label: json['label']?.toString() ?? '',
      format: json['format']?.toString() ?? 'srt',
      storageKey: json['storageKey']?.toString() ?? '',
      localPath: json['localPath']?.toString(),
      sourceId: json['sourceId']?.toString(),
      sourceType: rawType == null ? null : mediaSourceTypeFromJson(rawType),
      sourceLabel: json['sourceLabel']?.toString(),
      storageId: json['storageId']?.toString(),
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
    this.sourceId,
    this.sourceType,
    this.sourceLabel,
    this.storageId,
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

  /// Id of the registry source that owns this track, when tracks from several
  /// variants/sources are aggregated together.
  final String? sourceId;

  /// Kind of the owning source, when aggregated across variants.
  final MediaSourceType? sourceType;

  /// Display label of the owning source, e.g. `OCI Server`.
  final String? sourceLabel;

  /// Storage node id of the owning source (server mode).
  final String? storageId;

  AudioTrack copyWith({
    String? id,
    String? lang,
    String? label,
    String? format,
    String? storageKey,
    Object? localPath = _unset,
    Object? sourceId = _unset,
    Object? sourceType = _unset,
    Object? sourceLabel = _unset,
    Object? storageId = _unset,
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
      sourceId: identical(sourceId, _unset)
          ? this.sourceId
          : sourceId as String?,
      sourceType: identical(sourceType, _unset)
          ? this.sourceType
          : sourceType as MediaSourceType?,
      sourceLabel: identical(sourceLabel, _unset)
          ? this.sourceLabel
          : sourceLabel as String?,
      storageId: identical(storageId, _unset)
          ? this.storageId
          : storageId as String?,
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
      'sourceId': sourceId,
      'sourceType': sourceType == null
          ? null
          : mediaSourceTypeToJson(sourceType!),
      'sourceLabel': sourceLabel,
      'storageId': storageId,
    };
  }

  factory AudioTrack.fromJson(Map<String, dynamic> json) {
    final rawType = json['sourceType'];
    return AudioTrack(
      id: json['id']?.toString() ?? '',
      lang: json['lang']?.toString() ?? '',
      label: json['label']?.toString() ?? '',
      format: json['format']?.toString() ?? 'mka',
      storageKey: json['storageKey']?.toString() ?? '',
      localPath: json['localPath']?.toString(),
      sourceId: json['sourceId']?.toString(),
      sourceType: rawType == null ? null : mediaSourceTypeFromJson(rawType),
      sourceLabel: json['sourceLabel']?.toString(),
      storageId: json['storageId']?.toString(),
    );
  }
}

/// One playable copy of a movie or episode.
///
/// A single title may exist in several places (a local folder, a raw S3 bucket
/// and a Medea server). Each copy is a [MediaVariant]; the item's primary fields
/// mirror the highest-priority variant for backward compatibility.
@immutable
class MediaVariant {
  const MediaVariant({
    required this.sourceId,
    required this.sourceType,
    required this.sourceLabel,
    this.storageId,
    required this.storageKey,
    this.localFilePath,
    required this.fileName,
    this.externalSubtitles = const <SubtitleTrack>[],
    this.externalAudioTracks = const <AudioTrack>[],
    this.qualityTag = '',
  });

  /// Id of the registry source that owns this copy.
  final String? sourceId;

  /// Where the copy lives.
  final MediaSourceType sourceType;

  /// Human-readable source label, e.g. `Local`, `OCI Server`, `Garage S3`.
  final String sourceLabel;

  /// Storage node id of the owning source (server mode).
  final String? storageId;

  /// Object key of the video within the source.
  final String storageKey;

  /// Absolute path on disk for a local copy.
  final String? localFilePath;

  /// Original file name, used for quality detection and display.
  final String fileName;

  /// External subtitle tracks shipped alongside this copy.
  final List<SubtitleTrack> externalSubtitles;

  /// External audio tracks shipped alongside this copy.
  final List<AudioTrack> externalAudioTracks;

  /// Compact quality tag such as `1080p` or `4K` (empty when unknown).
  final String qualityTag;

  /// Whether this copy is a locally scanned file.
  bool get isLocal => sourceType == MediaSourceType.local;

  /// Compact label such as `Local • 1080p`.
  String get displayLabel {
    final base = sourceLabel.isNotEmpty
        ? sourceLabel
        : defaultSourceLabel(sourceType);
    return qualityTag.isEmpty ? base : '$base • $qualityTag';
  }

  /// Identity used to deduplicate copies of the same title/episode within a
  /// storage (and to route playback).
  String get identity {
    final key = localFilePath?.isNotEmpty == true ? localFilePath! : storageKey;
    return '${sourceId ?? sourceType.name}|${storageId ?? ''}|$key';
  }

  MediaVariant copyWith({
    Object? sourceId = _unset,
    MediaSourceType? sourceType,
    String? sourceLabel,
    Object? storageId = _unset,
    String? storageKey,
    Object? localFilePath = _unset,
    String? fileName,
    List<SubtitleTrack>? externalSubtitles,
    List<AudioTrack>? externalAudioTracks,
    String? qualityTag,
  }) {
    return MediaVariant(
      sourceId: identical(sourceId, _unset) ? this.sourceId : sourceId as String?,
      sourceType: sourceType ?? this.sourceType,
      sourceLabel: sourceLabel ?? this.sourceLabel,
      storageId: identical(storageId, _unset) ? this.storageId : storageId as String?,
      storageKey: storageKey ?? this.storageKey,
      localFilePath: identical(localFilePath, _unset)
          ? this.localFilePath
          : localFilePath as String?,
      fileName: fileName ?? this.fileName,
      externalSubtitles: externalSubtitles ?? this.externalSubtitles,
      externalAudioTracks: externalAudioTracks ?? this.externalAudioTracks,
      qualityTag: qualityTag ?? this.qualityTag,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'sourceId': sourceId,
      'sourceType': mediaSourceTypeToJson(sourceType),
      'sourceLabel': sourceLabel,
      'storageId': storageId,
      'storageKey': storageKey,
      'localFilePath': localFilePath,
      'fileName': fileName,
      'externalSubtitles':
          externalSubtitles.map((track) => track.toJson()).toList(),
      'externalAudioTracks':
          externalAudioTracks.map((track) => track.toJson()).toList(),
      'qualityTag': qualityTag,
    };
  }

  factory MediaVariant.fromJson(Map<String, dynamic> json) {
    return MediaVariant(
      sourceId: json['sourceId']?.toString(),
      sourceType: mediaSourceTypeFromJson(json['sourceType']),
      sourceLabel: json['sourceLabel']?.toString() ?? '',
      storageId: json['storageId']?.toString(),
      storageKey: json['storageKey']?.toString() ?? '',
      localFilePath: json['localFilePath']?.toString(),
      fileName: json['fileName']?.toString() ?? '',
      externalSubtitles: _asObjectList(json['externalSubtitles'])
          .map(SubtitleTrack.fromJson)
          .toList(growable: false),
      externalAudioTracks: _asObjectList(json['externalAudioTracks'])
          .map(AudioTrack.fromJson)
          .toList(growable: false),
      qualityTag: json['qualityTag']?.toString() ?? '',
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
    this.airDate,
    this.stillUrl,
    this.runtimeMin,
    this.variants = const <MediaVariant>[],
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

  /// ISO-8601 air date when known.
  final String? airDate;

  /// Remote still image URL/path for the episode thumbnail.
  final String? stillUrl;

  /// Episode runtime in minutes when known.
  final int? runtimeMin;

  /// Every playable copy of this episode across sources/storages.
  final List<MediaVariant> variants;

  /// The highest-priority variant (local -> medeaServer -> rawS3), synthesized
  /// from the single-source fields when [variants] is empty.
  MediaVariant get primaryVariant {
    if (variants.isNotEmpty) {
      return pickPrimaryVariant(variants);
    }
    return MediaVariant(
      sourceId: null,
      sourceType: MediaSourceType.rawS3,
      sourceLabel: defaultSourceLabel(MediaSourceType.rawS3),
      storageKey: storageKey,
      localFilePath: localFilePath,
      fileName: fileName,
      externalSubtitles: subtitles,
      externalAudioTracks: audioTracks,
      qualityTag: qualityTagFrom(fileName),
    );
  }

  /// Every external subtitle track across all variants, tagged with its owner.
  List<SubtitleTrack> get allSubtitleTracks => variants.isEmpty
      ? subtitles
      : aggregateSubtitleTracks(variants);

  /// Every external audio track across all variants, tagged with its owner.
  List<AudioTrack> get allAudioTracks =>
      variants.isEmpty ? audioTracks : aggregateAudioTracks(variants);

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
    Object? airDate = _unset,
    Object? stillUrl = _unset,
    Object? runtimeMin = _unset,
    List<MediaVariant>? variants,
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
      airDate: identical(airDate, _unset) ? this.airDate : airDate as String?,
      stillUrl: identical(stillUrl, _unset)
          ? this.stillUrl
          : stillUrl as String?,
      runtimeMin: identical(runtimeMin, _unset)
          ? this.runtimeMin
          : runtimeMin as int?,
      variants: variants ?? this.variants,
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
      'airDate': airDate,
      'stillUrl': stillUrl,
      'runtimeMin': runtimeMin,
      'variants': variants.map((variant) => variant.toJson()).toList(),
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
      airDate: json['airDate']?.toString(),
      stillUrl: json['stillUrl']?.toString(),
      runtimeMin: _asInt(json['runtimeMin']),
      variants: _asObjectList(json['variants'])
          .map(MediaVariant.fromJson)
          .toList(growable: false),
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
    this.variants = const <MediaVariant>[],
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

  /// Every playable copy of this movie across sources/storages. Empty for
  /// series (per-episode [EpisodeItem.variants] carry the copies) and for
  /// unmerged books.
  final List<MediaVariant> variants;

  bool get isMovie => type == 'movie';

  /// Whether this item is backed by a local folder rather than cloud storage.
  bool get isLocal => sourceType == MediaSourceType.local;

  /// The highest-priority variant (local -> medeaServer -> rawS3), synthesized
  /// from the single-source fields when [variants] is empty.
  MediaVariant get primaryVariant {
    if (variants.isNotEmpty) {
      return pickPrimaryVariant(variants);
    }
    return MediaVariant(
      sourceId: sourceId,
      sourceType: sourceType,
      sourceLabel: defaultSourceLabel(sourceType),
      storageId: storageId,
      storageKey: storageKey ?? '',
      localFilePath: localFilePath,
      fileName: fileName ?? '',
      externalSubtitles: subtitles,
      externalAudioTracks: audioTracks,
      qualityTag: qualityTagFrom(fileName ?? ''),
    );
  }

  /// Every external subtitle track across all variants, tagged with its owner.
  List<SubtitleTrack> get allSubtitleTracks =>
      variants.isEmpty ? subtitles : aggregateSubtitleTracks(variants);

  /// Every external audio track across all variants, tagged with its owner.
  List<AudioTrack> get allAudioTracks =>
      variants.isEmpty ? audioTracks : aggregateAudioTracks(variants);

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
    List<MediaVariant>? variants,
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
      variants: variants ?? this.variants,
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
      'variants': variants.map((variant) => variant.toJson()).toList(),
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
      variants: _asObjectList(json['variants'])
          .map(MediaVariant.fromJson)
          .toList(growable: false),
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
