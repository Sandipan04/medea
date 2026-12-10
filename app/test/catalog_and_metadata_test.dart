import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:medea/core/catalog/catalog_models.dart';
import 'package:medea/core/metadata/anilist_client.dart';
import 'package:medea/core/metadata/tmdb_client.dart';

http.Response _jsonResponse(Object payload, {int status = 200}) {
  return http.Response.bytes(
    utf8.encode(jsonEncode(payload)),
    status,
    headers: <String, String>{
      'content-type': 'application/json; charset=utf-8',
    },
  );
}

void main() {
  group('MediaCatalog JSON round-trip', () {
    final catalog = MediaCatalog(
      updatedAt: '2026-01-01T00:00:00.000Z',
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
      items: <MediaItem>[
        const MediaItem(
          id: 'dune-123',
          libraryId: 'movies',
          type: 'movie',
          title: 'Dune',
          originalTitle: 'Dune',
          overview: 'Spice must flow.',
          year: 2021,
          rating: 8.0,
          genres: <String>['Science Fiction', 'Adventure'],
          tmdbId: 438631,
          anilistId: null,
          posterKey: 'assets/posters/dune-123.jpg',
          backdropKey: 'assets/backdrops/dune-123.jpg',
          storageKey: 'media/movies/dune-123/Dune.mkv',
          fileName: 'Dune.mkv',
          sizeBytes: 1234,
          subtitles: <SubtitleTrack>[
            SubtitleTrack(
              id: 'media/movies/dune-123/subs/en_Dune.srt',
              lang: 'en',
              label: 'English',
              format: 'srt',
              storageKey: 'media/movies/dune-123/subs/en_Dune.srt',
            ),
          ],
          episodes: <EpisodeItem>[],
          addedAt: '2026-01-01T00:00:00.000Z',
        ),
        MediaItem(
          id: 'severance-456',
          libraryId: 'series',
          type: 'series',
          title: 'Severance',
          originalTitle: null,
          overview: 'Work-life balance.',
          year: 2022,
          rating: 8.7,
          genres: const <String>['Drama', 'Mystery'],
          tmdbId: null,
          anilistId: 999,
          posterKey: 'assets/posters/severance-456.webp',
          backdropKey: null,
          storageKey: null,
          fileName: null,
          sizeBytes: null,
          subtitles: const <SubtitleTrack>[],
          episodes: const <EpisodeItem>[
            EpisodeItem(
              id: 'severance-456-s01e01',
              seasonNumber: 1,
              episodeNumber: 1,
              title: 'Good News About Hell',
              overview: 'Pilot.',
              storageKey: 'media/series/severance-456/s01/e01_severance.mkv',
              fileName: 'severance.mkv',
              sizeBytes: 5000,
              durationSec: 3300,
              subtitles: <SubtitleTrack>[
                SubtitleTrack(
                  id: 'sub1',
                  lang: 'ja',
                  label: 'Japanese',
                  format: 'ass',
                  storageKey: 'media/series/severance-456/s01/subs/ja_sub.ass',
                ),
              ],
              addedAt: '2026-01-02T00:00:00.000Z',
            ),
          ],
          addedAt: '2026-01-01T00:00:00.000Z',
        ),
      ],
    );

    test('survives encode/decode', () {
      final encoded = jsonEncode(catalog.toJson());
      final decoded = MediaCatalog.fromJson(
        jsonDecode(encoded) as Map<String, dynamic>,
      );
      expect(decoded.toJson(), catalog.toJson());
      expect(decoded.items.length, 2);

      final movie = decoded.items.first;
      expect(movie.type, 'movie');
      expect(movie.subtitles.single.format, 'srt');

      final series = decoded.items.last;
      expect(series.episodes.single.seasonNumber, 1);
      expect(series.episodes.single.durationSec, 3300);
      expect(series.episodes.single.subtitles.single.lang, 'ja');
    });

    test('initial seeds the three default libraries', () {
      final initial = MediaCatalog.initial();
      expect(initial.version, 1);
      expect(initial.libraries.map((library) => library.id), <String>[
        'movies',
        'series',
        'anime',
      ]);
      expect(initial.items, isEmpty);
    });

    test('copyWith clears and updates nullable fields', () {
      final media = catalog.items.first;
      final cleared = media.copyWith(originalTitle: null, year: null);
      expect(cleared.originalTitle, isNull);
      expect(cleared.year, isNull);
      expect(cleared.title, media.title);

      final renamed = media.copyWith(title: 'Dune: Part Two');
      expect(renamed.title, 'Dune: Part Two');
      expect(renamed.originalTitle, 'Dune');
    });
  });

  group('ProgressStore JSON round-trip', () {
    test('survives encode/decode', () {
      final store = ProgressStore.empty()
          .withEntry(
            const WatchProgress(
              itemId: 'dune-123',
              positionSec: 300,
              durationSec: 600,
              completed: false,
              updatedAt: '2026-01-03T00:00:00.000Z',
            ),
          )
          .withEntry(
            const WatchProgress(
              itemId: 'severance-456-s01e01',
              positionSec: 3300,
              durationSec: 3300,
              completed: true,
              updatedAt: '2026-01-04T00:00:00.000Z',
            ),
          );

      final encoded = jsonEncode(store.toJson());
      final decoded = ProgressStore.fromJson(
        jsonDecode(encoded) as Map<String, dynamic>,
      );

      expect(decoded.toJson(), store.toJson());
      expect(decoded.entries.length, 2);
      expect(decoded.entries['dune-123']!.fraction, 0.5);
      expect(decoded.entries['severance-456-s01e01']!.completed, isTrue);
    });

    test('empty store has no entries', () {
      final store = ProgressStore.empty();
      expect(store.version, 1);
      expect(store.entries, isEmpty);
      final decoded = ProgressStore.fromJson(<String, dynamic>{});
      expect(decoded.entries, isEmpty);
      expect(decoded.version, 1);
    });
  });

  group('TmdbClient response parsing', () {
    test('parses a movie search result and builds image URLs', () async {
      final client = TmdbClient(
        readToken: 'test-token',
        httpClient: MockClient((request) async {
          expect(request.url.path, contains('/search/movie'));
          expect(request.headers['Authorization'], 'Bearer test-token');
          return _jsonResponse(<String, dynamic>{
            'results': <dynamic>[
              <String, dynamic>{
                'id': 438631,
                'title': 'Dune',
                'original_title': 'Dune',
                'overview': 'Spice must flow.',
                'release_date': '2021-09-15',
                'vote_average': 7.8,
                'genre_ids': <int>[28, 878],
                'poster_path': '/poster.jpg',
                'backdrop_path': '/backdrop.jpg',
              },
            ],
          });
        }),
      );

      final results = await client.search('Dune', isTv: false);
      expect(results, hasLength(1));
      final result = results.single;
      expect(result.source, 'tmdb');
      expect(result.externalId, 438631);
      expect(result.title, 'Dune');
      expect(result.year, 2021);
      expect(result.rating, 7.8);
      expect(result.genres, <String>['Action', 'Science Fiction']);
      expect(result.posterUrl, 'https://image.tmdb.org/t/p/w500/poster.jpg');
      expect(
        result.backdropUrl,
        'https://image.tmdb.org/t/p/w1280/backdrop.jpg',
      );
      client.dispose();
    });

    test('parses a TV search result using name fields', () async {
      final client = TmdbClient(
        readToken: 'test-token',
        httpClient: MockClient((request) async {
          expect(request.url.path, contains('/search/tv'));
          return _jsonResponse(<String, dynamic>{
            'results': <dynamic>[
              <String, dynamic>{
                'id': 42,
                'name': 'Severance',
                'original_name': 'Severance',
                'overview': 'Work.',
                'first_air_date': '2022-02-18',
                'vote_average': 8.7,
                'genre_ids': <int>[18],
                'poster_path': null,
                'backdrop_path': '/bd.jpg',
              },
            ],
          });
        }),
      );

      final results = await client.search('Severance', isTv: true);
      final result = results.single;
      expect(result.title, 'Severance');
      expect(result.year, 2022);
      expect(result.genres, <String>['Drama']);
      expect(result.posterUrl, isNull);
      expect(result.backdropUrl, 'https://image.tmdb.org/t/p/w1280/bd.jpg');
      client.dispose();
    });

    test('returns empty list without a token', () async {
      final client = TmdbClient(readToken: '');
      expect(client.hasToken, isFalse);
      final results = await client.search('anything', isTv: false);
      expect(results, isEmpty);
      client.dispose();
    });
  });

  group('AniListClient response parsing', () {
    test('parses anime, strips HTML and normalizes the score', () async {
      final client = AniListClient(
        httpClient: MockClient((request) async {
          expect(request.url.toString(), 'https://graphql.anilist.co');
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final variables = body['variables'] as Map<String, dynamic>;
          expect(variables['search'], 'Frieren');
          return _jsonResponse(<String, dynamic>{
            'data': <String, dynamic>{
              'Page': <String, dynamic>{
                'media': <dynamic>[
                  <String, dynamic>{
                    'id': 154587,
                    'title': <String, dynamic>{
                      'romaji': 'Sousou no Frieren',
                      'english': 'Frieren: Beyond Journey\'s End',
                      'native': '葬送のフリーレン',
                    },
                    'description':
                        'A mage named <i>Frieren</i>.<br>Second &amp; third.',
                    'seasonYear': 2023,
                    'averageScore': 85,
                    'genres': <String>['Adventure', 'Drama', 'Fantasy'],
                    'coverImage': <String, dynamic>{
                      'large': 'https://s4.anilist.co/poster.jpg',
                    },
                    'bannerImage': 'https://s4.anilist.co/banner.jpg',
                  },
                ],
              },
            },
          });
        }),
      );

      final results = await client.searchAnime('Frieren');
      expect(results, hasLength(1));
      final result = results.single;
      expect(result.source, 'anilist');
      expect(result.externalId, 154587);
      expect(result.title, 'Sousou no Frieren');
      expect(result.originalTitle, '葬送のフリーレン');
      expect(result.year, 2023);
      expect(result.rating, closeTo(8.5, 1e-9));
      expect(result.genres, <String>['Adventure', 'Drama', 'Fantasy']);
      expect(result.posterUrl, 'https://s4.anilist.co/poster.jpg');
      expect(result.backdropUrl, 'https://s4.anilist.co/banner.jpg');
      expect(result.overview, 'A mage named Frieren.\nSecond & third.');
      client.dispose();
    });

    test('stripHtml removes tags and normalizes entities', () {
      expect(
        AniListClient.stripHtml('<b>Bold</b> <p>text</p> a &quot;quote&quot;'),
        'Bold text\na "quote"',
      );
      expect(AniListClient.stripHtml(null), '');
    });
  });
}
