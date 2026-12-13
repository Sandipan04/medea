import 'dart:convert';

import 'package:http/http.dart' as http;

import 'metadata_models.dart';

/// Error thrown when TMDB returns a non-success response.
class TmdbException implements Exception {
  TmdbException(this.statusCode, this.message);

  final int statusCode;
  final String message;

  @override
  String toString() => 'TmdbException($statusCode): $message';
}

/// Minimal TMDB v3 client using a read access token (Bearer auth).
///
/// Images are referenced directly by URL; nothing is downloaded here.
class TmdbClient {
  TmdbClient({required String readToken, http.Client? httpClient})
    : _readToken = readToken.trim(),
      _http = httpClient ?? http.Client();

  /// TMDB v3 API base URL.
  static const String apiBase = 'https://api.themoviedb.org/3';

  /// TMDB image CDN base URL.
  static const String imageBase = 'https://image.tmdb.org/t/p';

  /// Poster width used by the uploader.
  static const String posterSize = 'w500';

  /// Backdrop width used by the uploader.
  static const String backdropSize = 'w1280';

  /// Still image width used for episode thumbnails.
  static const String stillSize = 'w300';

  /// Combined movie + TV genre id → name map.
  static const Map<int, String> genreNames = <int, String>{
    28: 'Action',
    12: 'Adventure',
    16: 'Animation',
    35: 'Comedy',
    80: 'Crime',
    99: 'Documentary',
    18: 'Drama',
    10751: 'Family',
    14: 'Fantasy',
    36: 'History',
    27: 'Horror',
    10402: 'Music',
    9648: 'Mystery',
    10749: 'Romance',
    878: 'Science Fiction',
    10770: 'TV Movie',
    53: 'Thriller',
    10752: 'War',
    37: 'Western',
    10759: 'Action & Adventure',
    10762: 'Kids',
    10763: 'News',
    10764: 'Reality',
    10765: 'Sci-Fi & Fantasy',
    10766: 'Soap',
    10767: 'Talk',
    10768: 'War & Politics',
  };

  final String _readToken;
  final http.Client _http;

  /// Whether a usable token was supplied.
  bool get hasToken => _readToken.isNotEmpty;

  /// Releases the underlying HTTP client.
  void dispose() {
    _http.close();
  }

  /// Searches TMDB for movies or TV shows.
  Future<List<MetadataSearchResult>> search(
    String query, {
    required bool isTv,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty || !hasToken) {
      return const <MetadataSearchResult>[];
    }

    final uri = Uri.parse('$apiBase/${isTv ? 'search/tv' : 'search/movie'}')
        .replace(
          queryParameters: <String, String>{
            'query': trimmed,
            'language': 'en-US',
            'include_adult': 'false',
          },
        );

    final response = await _http.get(
      uri,
      headers: <String, String>{
        'Authorization': 'Bearer $_readToken',
        'Accept': 'application/json',
      },
    );

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw TmdbException(
        response.statusCode,
        'TMDB search failed for "$trimmed"',
      );
    }

    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is! Map) {
      return const <MetadataSearchResult>[];
    }
    final results = decoded['results'];
    if (results is! List) {
      return const <MetadataSearchResult>[];
    }

    return results
        .whereType<Map>()
        .map((raw) => _mapResult(Map<String, dynamic>.from(raw), isTv: isTv))
        .toList(growable: false);
  }

  MetadataSearchResult _mapResult(
    Map<String, dynamic> json, {
    required bool isTv,
  }) {
    final title = (isTv ? json['name'] : json['title'])?.toString() ?? '';
    final originalTitle =
        (isTv ? json['original_name'] : json['original_title'])?.toString();
    final date = (isTv ? json['first_air_date'] : json['release_date'])
        ?.toString();
    final genreIds = json['genre_ids'];
    final genres = <String>[];
    if (genreIds is List) {
      for (final id in genreIds) {
        final name = genreNames[_toInt(id)];
        if (name != null) {
          genres.add(name);
        }
      }
    }

    return MetadataSearchResult(
      source: 'tmdb',
      externalId: _toInt(json['id']),
      title: title,
      originalTitle: (originalTitle == null || originalTitle.isEmpty)
          ? null
          : originalTitle,
      overview: json['overview']?.toString() ?? '',
      year: _parseYear(date),
      rating: _toDouble(json['vote_average']),
      genres: genres,
      posterUrl: posterUrlFromPath(json['poster_path']?.toString()),
      backdropUrl: backdropUrlFromPath(json['backdrop_path']?.toString()),
    );
  }

  /// Builds a `w500` poster URL from a TMDB `poster_path`, or `null`.
  static String? posterUrlFromPath(String? path) => _imageUrl(posterSize, path);

  /// Builds a `w300` still URL from a TMDB `still_path`, or `null`.
  static String? stillUrlFromPath(String? path) => _imageUrl(stillSize, path);

  /// Fetches a season's episode list from `/tv/{id}/season/{season}` and maps
  /// each entry to [EpisodeMetadata] (title, overview, air date, still, runtime).
  Future<List<EpisodeMetadata>> fetchSeasonDetails({
    required int tvId,
    required int seasonNumber,
  }) async {
    if (!hasToken) {
      return const <EpisodeMetadata>[];
    }

    final uri = Uri.parse('$apiBase/tv/$tvId/season/$seasonNumber');
    final response = await _http.get(
      uri,
      headers: <String, String>{
        'Authorization': 'Bearer $_readToken',
        'Accept': 'application/json',
      },
    );

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw TmdbException(
        response.statusCode,
        'TMDB season lookup failed for $tvId S$seasonNumber',
      );
    }

    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is! Map) {
      return const <EpisodeMetadata>[];
    }
    final episodes = decoded['episodes'];
    if (episodes is! List) {
      return const <EpisodeMetadata>[];
    }

    return episodes.whereType<Map>().map((raw) {
      final json = Map<String, dynamic>.from(raw);
      final title = json['name']?.toString();
      final overview = json['overview']?.toString();
      final airDate = json['air_date']?.toString();
      final runtime = _toInt(json['runtime']);
      return EpisodeMetadata(
        seasonNumber: seasonNumber,
        episodeNumber: _toInt(json['episode_number']),
        title: (title == null || title.trim().isEmpty) ? null : title,
        overview: (overview == null || overview.trim().isEmpty)
            ? null
            : overview,
        airDate: (airDate == null || airDate.isEmpty) ? null : airDate,
        stillUrl: stillUrlFromPath(json['still_path']?.toString()),
        runtimeMin: runtime > 0 ? runtime : null,
      );
    }).toList(growable: false);
  }

  /// Builds a `w1280` backdrop URL from a TMDB `backdrop_path`, or `null`.
  static String? backdropUrlFromPath(String? path) =>
      _imageUrl(backdropSize, path);

  static String? _imageUrl(String size, String? path) {
    if (path == null || path.isEmpty) {
      return null;
    }
    final normalized = path.startsWith('/') ? path : '/$path';
    return '$imageBase/$size$normalized';
  }

  static int? _parseYear(String? date) {
    if (date == null || date.length < 4) {
      return null;
    }
    return int.tryParse(date.substring(0, 4));
  }

  static int _toInt(Object? value) {
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.toInt();
    }
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }

  static double? _toDouble(Object? value) {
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
}
