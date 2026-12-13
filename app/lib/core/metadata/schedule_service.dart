import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../catalog/catalog_models.dart';

/// Which provider produced a [ScheduleEntry].
enum ScheduleProvider { anilist, tmdb }

/// One airing/release on the release schedule.
@immutable
class ScheduleEntry {
  const ScheduleEntry({
    required this.id,
    required this.title,
    required this.libraryType,
    required this.airingAt,
    required this.sourceProvider,
    this.posterUrl,
    this.episodeNumber,
    this.format,
  });

  /// Stable provider id (AniList media id or TMDB id).
  final String id;

  final String title;

  /// Catalog library this airing belongs to.
  final LibraryType libraryType;

  /// Poster image URL from the provider.
  final String? posterUrl;

  /// UTC airing/release timestamp.
  final DateTime airingAt;

  /// Episode number, or `null` for a movie release.
  final int? episodeNumber;

  /// Provider format label, e.g. `TV`, `MOVIE`.
  final String? format;

  final ScheduleProvider sourceProvider;

  @override
  String toString() {
    return 'ScheduleEntry($id, "$title", ep=$episodeNumber, $airingAt)';
  }
}

/// A show's next and most recent airing metadata.
@immutable
class ShowAiringStatus {
  const ShowAiringStatus({
    this.nextEpisodeNumber,
    this.nextAiringAt,
    this.lastAiredEpisodeNumber,
    this.lastAiredAt,
  });

  /// Episode number that airs next, if the show is still airing.
  final int? nextEpisodeNumber;

  /// UTC time the next episode airs.
  final DateTime? nextAiringAt;

  /// Episode number that most recently aired.
  final int? lastAiredEpisodeNumber;

  /// UTC time the most recent episode aired.
  final DateTime? lastAiredAt;

  /// Whether a future episode is scheduled.
  bool get hasUpcoming =>
      nextAiringAt != null && nextEpisodeNumber != null;
}

/// Read-only schedule API consumed by the Home, Schedule, and Details screens.
///
/// Implemented by [ScheduleService] in production and faked in widget tests so
/// the UI can be exercised without touching the network.
abstract interface class ScheduleDataSource {
  Future<List<ScheduleEntry>> fetchSchedule({
    required DateTime start,
    required DateTime end,
    String? tmdbToken,
  });

  Future<ShowAiringStatus> fetchShowAiringStatus(
    MediaItem item, {
    String? tmdbToken,
  });
}

/// Lightweight release schedule + airing-status service.
///
/// * AniList GraphQL is queried for anime airings (no API key required).
/// * TMDB (`/tv/on_the_air`, `/movie/upcoming`) is merged when a read token is
///   supplied.
///
/// All results are cached in memory for [cacheTtl] (30 minutes by default) so
/// switching tabs never re-hits the network.
class ScheduleService implements ScheduleDataSource {
  ScheduleService({
    http.Client? httpClient,
    this.cacheTtl = const Duration(minutes: 30),
    DateTime Function()? clock,
  }) : _http = httpClient ?? http.Client(),
       _ownsHttp = httpClient == null,
       _clock = clock ?? DateTime.now;

  /// AniList GraphQL endpoint.
  static const String anilistEndpoint = 'https://graphql.anilist.co';

  /// TMDB v3 API base URL.
  static const String tmdbApiBase = 'https://api.themoviedb.org/3';

  /// TMDB image CDN base URL.
  static const String tmdbImageBase = 'https://image.tmdb.org/t/p';

  final http.Client _http;
  final bool _ownsHttp;
  final DateTime Function() _clock;

  /// How long fetched results stay valid.
  final Duration cacheTtl;

  final Map<String, _Cached<List<ScheduleEntry>>> _scheduleCache =
      <String, _Cached<List<ScheduleEntry>>>{};
  final Map<String, _Cached<List<ScheduleEntry>>> _dayCache =
      <String, _Cached<List<ScheduleEntry>>>{};
  final Map<String, _Cached<ShowAiringStatus>> _statusCache =
      <String, _Cached<ShowAiringStatus>>{};

  /// Releases the underlying HTTP client when this instance owns it.
  void dispose() {
    if (_ownsHttp) {
      _http.close();
    }
  }

  bool _fresh(DateTime fetchedAt) =>
      _clock().difference(fetchedAt) < cacheTtl;

  @override
  Future<List<ScheduleEntry>> fetchSchedule({
    required DateTime start,
    required DateTime end,
    String? tmdbToken,
  }) async {
    final startUtc = start.toUtc();
    final endUtc = end.toUtc();
    final token = (tmdbToken ?? '').trim();
    final key = '${startUtc.millisecondsSinceEpoch}:'
        '${endUtc.millisecondsSinceEpoch}:${token.isNotEmpty}';

    final cached = _scheduleCache[key];
    if (cached != null && _fresh(cached.fetchedAt)) {
      return cached.value;
    }

    final result = await _fetchRange(startUtc, endUtc, token);
    _scheduleCache[key] = _Cached<List<ScheduleEntry>>(result, _clock());
    return result;
  }

  /// Fetches every entry airing on a single calendar [day] (local date), using
  /// the UTC instant range `[dayStartUtc, dayEndUtc)` and caching the result in
  /// memory per `YYYY-MM-DD` so the pager can flip between days cheaply.
  Future<List<ScheduleEntry>> fetchScheduleForDay({
    required DateTime day,
    String? tmdbToken,
  }) async {
    final token = (tmdbToken ?? '').trim();
    final dateKey = scheduleDateKey(day);
    final cacheKey = '$dateKey:${token.isNotEmpty}';

    final cached = _dayCache[cacheKey];
    if (cached != null && _fresh(cached.fetchedAt)) {
      return cached.value;
    }

    final startUtc = DateTime.utc(day.year, day.month, day.day);
    final endUtc = startUtc.add(const Duration(days: 1));
    final result = await _fetchRange(startUtc, endUtc, token);
    _dayCache[cacheKey] = _Cached<List<ScheduleEntry>>(result, _clock());
    return result;
  }

  Future<List<ScheduleEntry>> _fetchRange(
    DateTime startUtc,
    DateTime endUtc,
    String token,
  ) async {
    final entries = <ScheduleEntry>[];
    try {
      entries.addAll(await _fetchAniListSchedule(startUtc, endUtc));
    } catch (error) {
      debugPrint('ScheduleService: AniList schedule failed: $error');
    }

    if (token.isNotEmpty) {
      try {
        entries.addAll(await _fetchTmdbSchedule(startUtc, endUtc, token));
      } catch (error) {
        debugPrint('ScheduleService: TMDB schedule failed: $error');
      }
    }

    entries.sort((a, b) => a.airingAt.compareTo(b.airingAt));
    return List<ScheduleEntry>.unmodifiable(entries);
  }

  static const String _scheduleQuery = r'''
query ($start: Int, $end: Int, $page: Int) {
  Page(perPage: 50, page: $page) {
    pageInfo {
      hasNextPage
    }
    airingSchedules(
      airingAt_greater: $start
      airingAt_lesser: $end
      sort: TIME
    ) {
      airingAt
      episode
      media {
        id
        title {
          romaji
          english
        }
        format
        coverImage {
          large
        }
      }
    }
  }
}
''';

  Future<List<ScheduleEntry>> _fetchAniListSchedule(
    DateTime start,
    DateTime end,
  ) async {
    // A single day can exceed AniList's 50-per-page cap during simulcast
    // season, so keep paging until `hasNextPage` is false. A small hard cap
    // guards against a pathological response.
    const maxPages = 40;
    final entries = <ScheduleEntry>[];
    var page = 1;
    while (page <= maxPages) {
      final result = await _fetchAniListSchedulePage(start, end, page);
      entries.addAll(result.entries);
      if (!result.hasNext) {
        break;
      }
      page++;
    }
    return entries;
  }

  Future<({List<ScheduleEntry> entries, bool hasNext})>
  _fetchAniListSchedulePage(
    DateTime start,
    DateTime end,
    int page,
  ) async {
    final response = await _http.post(
      Uri.parse(anilistEndpoint),
      headers: const <String, String>{
        'Content-Type': 'application/json',
        'Accept': 'application/json',
      },
      body: jsonEncode(<String, dynamic>{
        'query': _scheduleQuery,
        'variables': <String, dynamic>{
          'start': start.millisecondsSinceEpoch ~/ 1000,
          'end': end.millisecondsSinceEpoch ~/ 1000,
          'page': page,
        },
      }),
    );

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _ScheduleException(
        'AniList schedule failed',
        statusCode: response.statusCode,
      );
    }

    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is! Map) {
      return (entries: const <ScheduleEntry>[], hasNext: false);
    }
    final data = decoded['data'];
    if (data is! Map) {
      return (entries: const <ScheduleEntry>[], hasNext: false);
    }
    final pageMap = data['Page'];
    if (pageMap is! Map) {
      return (entries: const <ScheduleEntry>[], hasNext: false);
    }
    final schedules = pageMap['airingSchedules'];
    if (schedules is! List) {
      return (entries: const <ScheduleEntry>[], hasNext: false);
    }

    final entries = <ScheduleEntry>[];
    for (final raw in schedules.whereType<Map>()) {
      final entry = _mapAniListEntry(Map<String, dynamic>.from(raw));
      if (entry != null) {
        entries.add(entry);
      }
    }

    final pageInfo = pageMap['pageInfo'];
    final hasNext = pageInfo is Map && pageInfo['hasNextPage'] == true;
    return (entries: entries, hasNext: hasNext);
  }

  ScheduleEntry? _mapAniListEntry(Map<String, dynamic> json) {
    final airingAt = _toInt(json['airingAt']);
    final media = json['media'];
    if (airingAt == null || media is! Map) {
      return null;
    }

    final id = _toInt(media['id']);
    final title = media['title'];
    final romaji = title is Map ? title['romaji']?.toString() : null;
    final english = title is Map ? title['english']?.toString() : null;
    final name = _firstNonEmpty(<String?>[english, romaji]);
    final coverImage = media['coverImage'];
    final poster = coverImage is Map
        ? coverImage['large']?.toString()
        : null;

    return ScheduleEntry(
      id: 'anilist:${id ?? 0}',
      title: name ?? 'Untitled',
      libraryType: LibraryType.anime,
      posterUrl: (poster == null || poster.isEmpty) ? null : poster,
      airingAt: DateTime.fromMillisecondsSinceEpoch(
        airingAt * 1000,
        isUtc: true,
      ),
      episodeNumber: _toInt(json['episode']),
      format: media['format']?.toString(),
      sourceProvider: ScheduleProvider.anilist,
    );
  }

  Future<List<ScheduleEntry>> _fetchTmdbSchedule(
    DateTime start,
    DateTime end,
    String token,
  ) async {
    final headers = <String, String>{
      'Authorization': 'Bearer $token',
      'Accept': 'application/json',
    };
    final results = <ScheduleEntry>[];

    final tv = await _tmdbGet(
      Uri.parse('$tmdbApiBase/tv/on_the_air').replace(
        queryParameters: const <String, String>{'language': 'en-US'},
      ),
      headers,
    );
    if (tv != null) {
      results.addAll(_mapTmdbTv(tv, start, end));
    }

    final movies = await _tmdbGet(
      Uri.parse('$tmdbApiBase/movie/upcoming').replace(
        queryParameters: const <String, String>{'language': 'en-US'},
      ),
      headers,
    );
    if (movies != null) {
      results.addAll(_mapTmdbMovies(movies, start, end));
    }

    return results;
  }

  Future<Map<String, dynamic>?> _tmdbGet(
    Uri uri,
    Map<String, String> headers,
  ) async {
    final response = await _http.get(uri, headers: headers);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _ScheduleException(
        'TMDB request failed',
        statusCode: response.statusCode,
      );
    }
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is! Map) {
      return null;
    }
    return Map<String, dynamic>.from(decoded);
  }

  List<ScheduleEntry> _mapTmdbTv(
    Map<String, dynamic> payload,
    DateTime start,
    DateTime end,
  ) {
    final rawResults = payload['results'];
    if (rawResults is! List) {
      return const <ScheduleEntry>[];
    }
    final entries = <ScheduleEntry>[];
    for (final raw in rawResults.whereType<Map>()) {
      final json = Map<String, dynamic>.from(raw);
      final next = json['next_episode_to_air'];
      final date = next is Map
          ? _parseDate(next['air_date']?.toString())
          : _parseDate(json['first_air_date']?.toString());
      if (date == null || date.isBefore(start) || !date.isBefore(end)) {
        continue;
      }
      final id = _toInt(json['id']);
      final name = _firstNonEmpty(<String?>[
        json['name']?.toString(),
        json['original_name']?.toString(),
      ]);
      entries.add(
        ScheduleEntry(
          id: 'tmdb:${id ?? 0}',
          title: name ?? 'Untitled',
          libraryType: LibraryType.series,
          posterUrl: _tmdbPoster(json['poster_path']?.toString()),
          airingAt: date,
          episodeNumber: next is Map ? _toInt(next['episode_number']) : null,
          format: 'TV',
          sourceProvider: ScheduleProvider.tmdb,
        ),
      );
    }
    return entries;
  }

  List<ScheduleEntry> _mapTmdbMovies(
    Map<String, dynamic> payload,
    DateTime start,
    DateTime end,
  ) {
    final rawResults = payload['results'];
    if (rawResults is! List) {
      return const <ScheduleEntry>[];
    }
    final entries = <ScheduleEntry>[];
    for (final raw in rawResults.whereType<Map>()) {
      final json = Map<String, dynamic>.from(raw);
      final date = _parseDate(json['release_date']?.toString());
      if (date == null || date.isBefore(start) || !date.isBefore(end)) {
        continue;
      }
      final id = _toInt(json['id']);
      final title = _firstNonEmpty(<String?>[
        json['title']?.toString(),
        json['original_title']?.toString(),
      ]);
      entries.add(
        ScheduleEntry(
          id: 'tmdb:${id ?? 0}',
          title: title ?? 'Untitled',
          libraryType: LibraryType.movie,
          posterUrl: _tmdbPoster(json['poster_path']?.toString()),
          airingAt: date,
          format: 'MOVIE',
          sourceProvider: ScheduleProvider.tmdb,
        ),
      );
    }
    return entries;
  }

  @override
  Future<ShowAiringStatus> fetchShowAiringStatus(
    MediaItem item, {
    String? tmdbToken,
  }) async {
    final isAnime = item.libraryId == 'anime' || item.anilistId != null;
    final key = '${isAnime ? 'anilist' : 'tmdb'}:${normalizeTitle(item.title)}';
    final cached = _statusCache[key];
    if (cached != null && _fresh(cached.fetchedAt)) {
      return cached.value;
    }

    ShowAiringStatus status = const ShowAiringStatus();
    try {
      status = isAnime
          ? await _fetchAniListStatus(item)
          : await _fetchTmdbStatus(item, (tmdbToken ?? '').trim());
    } catch (error) {
      debugPrint('ScheduleService: airing status failed: $error');
    }

    _statusCache[key] = _Cached<ShowAiringStatus>(status, _clock());
    return status;
  }

  static const String _statusQuery = r'''
query ($search: String) {
  Media(search: $search, type: ANIME) {
    id
    episodes
    nextAiringEpisode {
      airingAt
      episode
    }
  }
}
''';

  Future<ShowAiringStatus> _fetchAniListStatus(MediaItem item) async {
    final query = (item.originalTitle ?? '').trim().isNotEmpty
        ? item.originalTitle!.trim()
        : item.title;
    final response = await _http.post(
      Uri.parse(anilistEndpoint),
      headers: const <String, String>{
        'Content-Type': 'application/json',
        'Accept': 'application/json',
      },
      body: jsonEncode(<String, dynamic>{
        'query': _statusQuery,
        'variables': <String, dynamic>{'search': query},
      }),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _ScheduleException(
        'AniList status failed',
        statusCode: response.statusCode,
      );
    }
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is! Map) {
      return const ShowAiringStatus();
    }
    final data = decoded['data'];
    if (data is! Map) {
      return const ShowAiringStatus();
    }
    final media = data['Media'];
    if (media is! Map) {
      return const ShowAiringStatus();
    }
    return _mapAniListStatus(media);
  }

  ShowAiringStatus _mapAniListStatus(Object? mediaRaw) {
    if (mediaRaw is! Map) {
      return const ShowAiringStatus();
    }
    final next = mediaRaw['nextAiringEpisode'];
    final totalEpisodes = _toInt(mediaRaw['episodes']);

    if (next is Map) {
      final airingAt = _toInt(next['airingAt']);
      final episode = _toInt(next['episode']);
      final nextAt = airingAt == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(airingAt * 1000, isUtc: true);
      final lastAired = episode == null ? totalEpisodes : episode - 1;
      final lastAt = nextAt?.subtract(const Duration(days: 7));
      return ShowAiringStatus(
        nextEpisodeNumber: episode,
        nextAiringAt: nextAt,
        lastAiredEpisodeNumber: lastAired,
        lastAiredAt: lastAt,
      );
    }

    return ShowAiringStatus(
      lastAiredEpisodeNumber: totalEpisodes,
      lastAiredAt: null,
    );
  }

  Future<ShowAiringStatus> _fetchTmdbStatus(
    MediaItem item,
    String token,
  ) async {
    if (token.isEmpty) {
      return const ShowAiringStatus();
    }
    final headers = <String, String>{
      'Authorization': 'Bearer $token',
      'Accept': 'application/json',
    };
    final searchQuery = (item.originalTitle ?? '').trim().isNotEmpty
        ? item.originalTitle!.trim()
        : item.title;
    final search = await _tmdbGet(
      Uri.parse('$tmdbApiBase/search/tv').replace(
        queryParameters: <String, String>{
          'query': searchQuery,
          'language': 'en-US',
          'include_adult': 'false',
        },
      ),
      headers,
    );
    if (search == null) {
      return const ShowAiringStatus();
    }
    final results = search['results'];
    if (results is! List || results.isEmpty) {
      return const ShowAiringStatus();
    }
    final first = results.first;
    if (first is! Map) {
      return const ShowAiringStatus();
    }
    final id = _toInt(first['id']);
    if (id == null) {
      return const ShowAiringStatus();
    }
    final detail = await _tmdbGet(
      Uri.parse('$tmdbApiBase/tv/$id').replace(
        queryParameters: const <String, String>{'language': 'en-US'},
      ),
      headers,
    );
    if (detail == null) {
      return const ShowAiringStatus();
    }
    return _mapTmdbStatus(detail);
  }

  ShowAiringStatus _mapTmdbStatus(Map<String, dynamic> json) {
    final next = json['next_episode_to_air'];
    final last = json['last_episode_to_air'];
    return ShowAiringStatus(
      nextEpisodeNumber: next is Map ? _toInt(next['episode_number']) : null,
      nextAiringAt: next is Map
          ? _parseDate(next['air_date']?.toString())
          : null,
      lastAiredEpisodeNumber: last is Map
          ? _toInt(last['episode_number'])
          : null,
      lastAiredAt: last is Map
          ? _parseDate(last['air_date']?.toString())
          : null,
    );
  }

  static String? _tmdbPoster(String? path) {
    if (path == null || path.isEmpty) {
      return null;
    }
    final normalized = path.startsWith('/') ? path : '/$path';
    return '$tmdbImageBase/w500$normalized';
  }

  static DateTime? _parseDate(String? value) {
    if (value == null || value.trim().isEmpty) {
      return null;
    }
    final parsed = DateTime.tryParse(value.trim());
    if (parsed == null) {
      return null;
    }
    return parsed.isUtc ? parsed : DateTime.utc(parsed.year, parsed.month, parsed.day);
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

  /// Normalizes a title for catalog matching (lowercase alphanumeric words).
  static String normalizeTitle(String input) {
    return input
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
        .trim();
  }
}

class _Cached<T> {
  const _Cached(this.value, this.fetchedAt);

  final T value;
  final DateTime fetchedAt;
}

class _ScheduleException implements Exception {
  _ScheduleException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => 'ScheduleException(${statusCode ?? '-'}): $message';
}


/// Outcome of matching a [ScheduleEntry] against a [MediaCatalog].
enum ScheduleAvailabilityKind { available, airedMissing, notAvailable }

/// Whether a scheduled airing can be played from the connected storage.
@immutable
class ScheduleAvailability {
  const ScheduleAvailability._(
    this.kind, {
    this.matchedItem,
    this.episode,
  });

  factory ScheduleAvailability.available(
    MediaItem item, [
    EpisodeItem? episode,
  ]) => ScheduleAvailability._(
    ScheduleAvailabilityKind.available,
    matchedItem: item,
    episode: episode,
  );

  factory ScheduleAvailability.airedMissing(MediaItem item) =>
      ScheduleAvailability._(
        ScheduleAvailabilityKind.airedMissing,
        matchedItem: item,
      );

  factory ScheduleAvailability.notAvailable() =>
      const ScheduleAvailability._(ScheduleAvailabilityKind.notAvailable);

  final ScheduleAvailabilityKind kind;
  final MediaItem? matchedItem;
  final EpisodeItem? episode;

  bool get isAvailable => kind == ScheduleAvailabilityKind.available;

  /// Human-readable availability pill label.
  String get label => switch (kind) {
    ScheduleAvailabilityKind.available => 'Available',
    ScheduleAvailabilityKind.airedMissing => 'Aired • Missing',
    ScheduleAvailabilityKind.notAvailable => 'Not Available',
  };
}

/// The unified schedule window: 7 days before [today] through 7 days after,
/// inclusive (15 days total), each normalized to local midnight.
List<DateTime> scheduleWindow(DateTime today) {
  return <DateTime>[
    for (var offset = -7; offset <= 7; offset++)
      DateTime(today.year, today.month, today.day + offset),
  ];
}

/// Stable `YYYY-MM-DD` cache key for [day] (local calendar date).
String scheduleDateKey(DateTime day) {
  final year = day.year.toString().padLeft(4, '0');
  final month = day.month.toString().padLeft(2, '0');
  final date = day.day.toString().padLeft(2, '0');
  return '$year-$month-$date';
}

/// Matches [entry] against [catalog] by normalized title and, when present,
/// episode number.
///
/// * [ScheduleAvailabilityKind.available] — the show (and episode, when
///   specified) is present in connected storage.
/// * [ScheduleAvailabilityKind.airedMissing] — the show exists but the aired
///   episode is not stored yet.
/// * [ScheduleAvailabilityKind.notAvailable] — the title is not in the library.
ScheduleAvailability matchScheduleToCatalog(
  ScheduleEntry entry,
  MediaCatalog catalog,
) {
  final target = ScheduleService.normalizeTitle(entry.title);
  if (target.isEmpty) {
    return ScheduleAvailability.notAvailable();
  }

  MediaItem? match;
  for (final item in catalog.items) {
    if (ScheduleService.normalizeTitle(item.title) == target ||
        (item.originalTitle != null &&
            ScheduleService.normalizeTitle(item.originalTitle!) == target)) {
      match = item;
      break;
    }
  }
  if (match == null) {
    for (final item in catalog.items) {
      final candidate = ScheduleService.normalizeTitle(item.title);
      if (candidate.isNotEmpty &&
          (candidate.contains(target) || target.contains(candidate))) {
        match = item;
        break;
      }
    }
  }

  if (match == null) {
    return ScheduleAvailability.notAvailable();
  }

  final episodeNumber = entry.episodeNumber;
  if (episodeNumber != null) {
    EpisodeItem? episode;
    for (final candidate in match.episodes) {
      if (candidate.episodeNumber == episodeNumber) {
        episode = candidate;
        break;
      }
    }
    if (episode != null) {
      return ScheduleAvailability.available(match, episode);
    }
    return ScheduleAvailability.airedMissing(match);
  }

  if (match.isMovie) {
    final playable =
        (match.storageKey ?? '').isNotEmpty ||
        (match.localFilePath ?? '').isNotEmpty;
    return playable
        ? ScheduleAvailability.available(match)
        : ScheduleAvailability.airedMissing(match);
  }

  return ScheduleAvailability.airedMissing(match);
}

/// Highest episode number in [episodes], or `null` when empty.
int? highestEpisodeNumber(Iterable<EpisodeItem> episodes) {
  int? highest;
  for (final episode in episodes) {
    if (highest == null || episode.episodeNumber > highest) {
      highest = episode.episodeNumber;
    }
  }
  return highest;
}

/// Whether [status] reports an aired episode that is newer than the highest
/// episode stored in [episodes].
bool isAiredEpisodeMissing(
  ShowAiringStatus status,
  Iterable<EpisodeItem> episodes,
) {
  final lastAired = status.lastAiredEpisodeNumber;
  if (lastAired == null) {
    return false;
  }
  final highest = highestEpisodeNumber(episodes);
  return lastAired > (highest ?? 0);
}

/// Formats a countdown as `Xd Yh Zm`, omitting leading zero units.
///
/// Examples: `2d 3h 12m`, `3h 12m`, `12m`. Negative durations clamp to `0m`.
String formatAiringCountdown(Duration remaining) {
  final safe = remaining.isNegative ? Duration.zero : remaining;
  final days = safe.inDays;
  final hours = safe.inHours % 24;
  final minutes = safe.inMinutes % 60;

  final parts = <String>[];
  if (days > 0) {
    parts.add('${days}d');
  }
  if (days > 0 || hours > 0) {
    parts.add('${hours}h');
  }
  parts.add('${minutes}m');
  return parts.join(' ');
}

/// Formats how long ago something aired, e.g. `2 days ago`, `3 hours ago`.
String formatAiredAgo(Duration ago) {
  final safe = ago.isNegative ? Duration.zero : ago;
  if (safe.inDays >= 1) {
    final days = safe.inDays;
    return '$days day${days == 1 ? '' : 's'} ago';
  }
  if (safe.inHours >= 1) {
    final hours = safe.inHours;
    return '$hours hour${hours == 1 ? '' : 's'} ago';
  }
  if (safe.inMinutes >= 1) {
    final minutes = safe.inMinutes;
    return '$minutes minute${minutes == 1 ? '' : 's'} ago';
  }
  return 'just now';
}
