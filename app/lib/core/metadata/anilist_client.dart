import 'dart:convert';

import 'package:http/http.dart' as http;

import 'metadata_models.dart';

/// Error thrown when AniList returns an error or malformed response.
class AniListException implements Exception {
  AniListException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => 'AniListException(${statusCode ?? '-'}): $message';
}

/// Minimal AniList GraphQL client. No API key is required.
class AniListClient {
  AniListClient({http.Client? httpClient})
    : _http = httpClient ?? http.Client();

  /// AniList GraphQL endpoint.
  static const String endpoint = 'https://graphql.anilist.co';

  static const String _searchQuery = r'''
query ($search: String) {
  Page(perPage: 10) {
    media(search: $search, type: ANIME) {
      id
      title {
        romaji
        english
        native
      }
      description(asHtml: false)
      seasonYear
      averageScore
      genres
      coverImage {
        large
      }
      bannerImage
    }
  }
}
''';

  static const String _streamingEpisodesQuery = r'''
query ($id: Int) {
  Media(id: $id, type: ANIME) {
    streamingEpisodes {
      title
      thumbnail
      url
    }
  }
}
''';

  final http.Client _http;

  /// Releases the underlying HTTP client.
  void dispose() {
    _http.close();
  }

  /// Searches AniList for anime matching [query].
  Future<List<MetadataSearchResult>> searchAnime(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      return const <MetadataSearchResult>[];
    }

    final response = await _http.post(
      Uri.parse(endpoint),
      headers: <String, String>{
        'Content-Type': 'application/json',
        'Accept': 'application/json',
      },
      body: jsonEncode(<String, dynamic>{
        'query': _searchQuery,
        'variables': <String, dynamic>{'search': trimmed},
      }),
    );

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw AniListException(
        'AniList search failed for "$trimmed"',
        statusCode: response.statusCode,
      );
    }

    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is! Map) {
      return const <MetadataSearchResult>[];
    }
    final data = decoded['data'];
    if (data is! Map) {
      final errors = decoded['errors'];
      if (errors is List && errors.isNotEmpty) {
        final first = errors.first;
        final message = first is Map
            ? first['message']?.toString()
            : first.toString();
        throw AniListException(message ?? 'Unknown AniList error');
      }
      return const <MetadataSearchResult>[];
    }
    final page = data['Page'];
    if (page is! Map) {
      return const <MetadataSearchResult>[];
    }
    final media = page['media'];
    if (media is! List) {
      return const <MetadataSearchResult>[];
    }

    return media
        .whereType<Map>()
        .map((raw) => _mapResult(Map<String, dynamic>.from(raw)))
        .toList(growable: false);
  }

  /// Fetches the show's streaming episode list and maps it to
  /// [EpisodeMetadata]. AniList has no season concept, so every entry is
  /// attributed to season 1; episode numbers are parsed from the title (falling
  /// back to the list order).
  Future<List<EpisodeMetadata>> fetchStreamingEpisodes(int mediaId) async {
    final response = await _http.post(
      Uri.parse(endpoint),
      headers: <String, String>{
        'Content-Type': 'application/json',
        'Accept': 'application/json',
      },
      body: jsonEncode(<String, dynamic>{
        'query': _streamingEpisodesQuery,
        'variables': <String, dynamic>{'id': mediaId},
      }),
    );

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw AniListException(
        'AniList episode lookup failed for $mediaId',
        statusCode: response.statusCode,
      );
    }

    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is! Map) {
      return const <EpisodeMetadata>[];
    }
    final data = decoded['data'];
    if (data is! Map) {
      final errors = decoded['errors'];
      if (errors is List && errors.isNotEmpty) {
        final first = errors.first;
        final message = first is Map
            ? first['message']?.toString()
            : first.toString();
        throw AniListException(message ?? 'Unknown AniList error');
      }
      return const <EpisodeMetadata>[];
    }
    final media = data['Media'];
    if (media is! Map) {
      return const <EpisodeMetadata>[];
    }
    final episodes = media['streamingEpisodes'];
    if (episodes is! List) {
      return const <EpisodeMetadata>[];
    }

    final result = <EpisodeMetadata>[];
    var index = 0;
    for (final raw in episodes.whereType<Map>()) {
      index += 1;
      final json = Map<String, dynamic>.from(raw);
      final title = json['title']?.toString();
      final thumbnail = json['thumbnail']?.toString();
      result.add(
        EpisodeMetadata(
          seasonNumber: 1,
          episodeNumber: _episodeNumberFromTitle(title) ?? index,
          title: (title == null || title.trim().isEmpty) ? null : title,
          stillUrl: (thumbnail == null || thumbnail.isEmpty)
              ? null
              : thumbnail,
        ),
      );
    }
    return result;
  }

  /// Best-effort episode number parsed from an AniList streaming title such as
  /// `Episode 3 - ...`.
  static int? _episodeNumberFromTitle(String? title) {
    if (title == null || title.isEmpty) {
      return null;
    }
    final match = RegExp(r'(\d+)').firstMatch(title);
    return match == null ? null : int.tryParse(match.group(1)!);
  }

  MetadataSearchResult _mapResult(Map<String, dynamic> json) {
    final title = json['title'];
    final romaji = title is Map ? title['romaji']?.toString() : null;
    final english = title is Map ? title['english']?.toString() : null;
    final native = title is Map ? title['native']?.toString() : null;

    final primary = _firstNonEmpty(<String?>[romaji, english, native]) ?? '';
    final original = _firstNonEmpty(<String?>[native, romaji]);

    final coverImage = json['coverImage'];
    final posterUrl = coverImage is Map
        ? coverImage['large']?.toString()
        : null;
    final banner = json['bannerImage']?.toString();

    final genres = json['genres'];
    final genreList = genres is List
        ? genres.map((element) => element.toString()).toList(growable: false)
        : const <String>[];

    return MetadataSearchResult(
      source: 'anilist',
      externalId: _toInt(json['id']) ?? 0,
      title: primary,
      originalTitle:
          (original == null || original.isEmpty || original == primary)
          ? null
          : original,
      overview: stripHtml(json['description']?.toString()),
      year: _toInt(json['seasonYear']),
      rating: _normalizeScore(json['averageScore']),
      genres: genreList,
      posterUrl: (posterUrl == null || posterUrl.isEmpty) ? null : posterUrl,
      backdropUrl: (banner == null || banner.isEmpty) ? null : banner,
    );
  }

  /// Removes simple HTML tags and normalizes entities/whitespace.
  static String stripHtml(String? input) {
    if (input == null || input.isEmpty) {
      return '';
    }
    var text = input
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'</p>', caseSensitive: false), '\n');
    text = text.replaceAll(RegExp(r'<[^>]*>'), '');
    text = text
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&#039;', "'")
        .replaceAll('&#39;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&nbsp;', ' ');
    return text
        .split('\n')
        .map((line) => line.replaceAll(RegExp(r'[ \t]+'), ' ').trim())
        .join('\n')
        .trim();
  }

  static double? _normalizeScore(Object? value) {
    if (value == null) {
      return null;
    }
    final raw = value is num ? value.toDouble() : double.tryParse('$value');
    if (raw == null) {
      return null;
    }
    return (raw / 10).clamp(0.0, 10.0);
  }

  static String? _firstNonEmpty(List<String?> values) {
    for (final value in values) {
      if (value != null && value.trim().isNotEmpty) {
        return value;
      }
    }
    return null;
  }

  static int? _toInt(Object? value) {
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
}
