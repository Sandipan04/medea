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
