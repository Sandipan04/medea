import 'package:flutter/foundation.dart';

/// A unified metadata search result from TMDB or AniList.
@immutable
class MetadataSearchResult {
  const MetadataSearchResult({
    required this.source,
    required this.externalId,
    required this.title,
    required this.originalTitle,
    required this.overview,
    required this.year,
    required this.rating,
    required this.genres,
    required this.posterUrl,
    required this.backdropUrl,
  });

  /// Origin of the result: `'tmdb'` or `'anilist'`.
  final String source;

  /// Identifier within the source (`tmdbId` / `anilistId`).
  final int externalId;

  final String title;
  final String? originalTitle;
  final String overview;
  final int? year;

  /// Rating normalized to a 0–10 scale.
  final double? rating;

  final List<String> genres;

  /// Absolute poster URL (TMDB `w500`, AniList `large`).
  final String? posterUrl;

  /// Absolute backdrop/banner URL (TMDB `w1280`, AniList `bannerImage`).
  final String? backdropUrl;

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'source': source,
      'externalId': externalId,
      'title': title,
      'originalTitle': originalTitle,
      'overview': overview,
      'year': year,
      'rating': rating,
      'genres': genres,
      'posterUrl': posterUrl,
      'backdropUrl': backdropUrl,
    };
  }

  @override
  String toString() {
    return 'MetadataSearchResult($source:$externalId, "$title", $year)';
  }
}

/// Per-episode metadata resolved from an external provider (TMDB / AniList).
///
/// Every field except the season/episode numbers is optional so a provider that
/// only knows a subset (e.g. AniList's `streamingEpisodes`) can contribute what
/// it has without clobbering data already present on the local episode.
@immutable
class EpisodeMetadata {
  const EpisodeMetadata({
    required this.seasonNumber,
    required this.episodeNumber,
    this.title,
    this.overview,
    this.airDate,
    this.stillUrl,
    this.runtimeMin,
  });

  final int seasonNumber;
  final int episodeNumber;
  final String? title;
  final String? overview;

  /// ISO-8601 air date when known.
  final String? airDate;

  /// Absolute still image URL (TMDB `w300`, AniList thumbnail).
  final String? stillUrl;

  /// Episode runtime in minutes when known.
  final int? runtimeMin;

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'seasonNumber': seasonNumber,
      'episodeNumber': episodeNumber,
      'title': title,
      'overview': overview,
      'airDate': airDate,
      'stillUrl': stillUrl,
      'runtimeMin': runtimeMin,
    };
  }

  @override
  String toString() {
    return 'EpisodeMetadata(S$seasonNumber E$episodeNumber, "$title")';
  }
}
