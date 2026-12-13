import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:medea/core/catalog/catalog_models.dart';
import 'package:medea/core/catalog/catalog_repository.dart';
import 'package:medea/core/catalog/progress_controller.dart';
import 'package:medea/core/config/s3_config.dart';
import 'package:medea/core/metadata/schedule_service.dart';
import 'package:medea/core/s3/s3_client.dart';
import 'package:medea/core/theme/medea_theme.dart';
import 'package:medea/features/browse/browse_screen.dart';
import 'package:medea/features/home/home_screen.dart';
import 'package:medea/features/schedule/schedule_screen.dart';

// ---------------------------------------------------------------------------
// Fixtures
// ---------------------------------------------------------------------------

S3Config _testConfig() => S3Config(
  endpoint: 'http://localhost',
  bucket: 'test',
  accessKeyId: 'test-key',
  secretAccessKey: 'test-secret',
);

http.Response _jsonResponse(Object payload, {int status = 200}) {
  return http.Response.bytes(
    utf8.encode(jsonEncode(payload)),
    status,
    headers: <String, String>{
      'content-type': 'application/json; charset=utf-8',
    },
  );
}

/// [CatalogRepository] test double that never touches the network.
class _FakeCatalogRepository extends CatalogRepository {
  _FakeCatalogRepository() : super(s3: S3Client(config: _testConfig()));

  @override
  Future<ProgressStore> loadProgress() async => ProgressStore.empty();

  @override
  Future<void> saveProgress(ProgressStore store) async {}
}

/// In-memory [ScheduleDataSource] for widget tests.
class _FakeScheduleSource implements ScheduleDataSource {
  _FakeScheduleSource(this.entries);

  final List<ScheduleEntry> entries;
  ShowAiringStatus status = const ShowAiringStatus();

  @override
  Future<List<ScheduleEntry>> fetchSchedule({
    required DateTime start,
    required DateTime end,
    String? tmdbToken,
  }) async => entries;

  @override
  Future<ShowAiringStatus> fetchShowAiringStatus(
    MediaItem item, {
    String? tmdbToken,
  }) async => status;
}

const MediaItem _severance = MediaItem(
  id: 'severance',
  libraryId: 'series',
  type: 'series',
  title: 'Severance',
  originalTitle: null,
  overview: 'Work-life balance taken to an uncomfortable extreme.',
  year: 2022,
  rating: 8.7,
  genres: <String>['Drama', 'Mystery'],
  tmdbId: null,
  anilistId: null,
  posterKey: null,
  backdropKey: null,
  storageKey: null,
  fileName: null,
  sizeBytes: null,
  subtitles: <SubtitleTrack>[],
  episodes: <EpisodeItem>[
    EpisodeItem(
      id: 'sev-s1e1',
      seasonNumber: 1,
      episodeNumber: 1,
      title: 'Good News About Hell',
      overview: '',
      storageKey: 'media/sev-s1e1.mkv',
      fileName: 'sev-s1e1.mkv',
      sizeBytes: 100,
      durationSec: 1200,
      subtitles: <SubtitleTrack>[],
      addedAt: '2026-01-02T00:00:00.000Z',
    ),
    EpisodeItem(
      id: 'sev-s1e2',
      seasonNumber: 1,
      episodeNumber: 2,
      title: 'Half Loop',
      overview: '',
      storageKey: 'media/sev-s1e2.mkv',
      fileName: 'sev-s1e2.mkv',
      sizeBytes: 100,
      durationSec: 1200,
      subtitles: <SubtitleTrack>[],
      addedAt: '2026-01-02T00:00:00.000Z',
    ),
  ],
  addedAt: '2026-01-04T00:00:00.000Z',
);

const MediaItem _frieren = MediaItem(
  id: 'frieren',
  libraryId: 'anime',
  type: 'series',
  title: 'Frieren',
  originalTitle: 'Sousou no Frieren',
  overview: 'A journey beyond the end.',
  year: 2023,
  rating: 8.9,
  genres: <String>['Adventure', 'Fantasy'],
  tmdbId: null,
  anilistId: null,
  posterKey: null,
  backdropKey: null,
  storageKey: null,
  fileName: null,
  sizeBytes: null,
  subtitles: <SubtitleTrack>[],
  episodes: <EpisodeItem>[
    EpisodeItem(
      id: 'frieren-s1e1',
      seasonNumber: 1,
      episodeNumber: 1,
      title: "The Journey's End",
      overview: '',
      storageKey: 'media/frieren-s1e1.mkv',
      fileName: 'frieren-s1e1.mkv',
      sizeBytes: 100,
      durationSec: 1440,
      subtitles: <SubtitleTrack>[],
      addedAt: '2026-01-03T00:00:00.000Z',
    ),
  ],
  addedAt: '2026-01-03T00:00:00.000Z',
);

const MediaItem _dune = MediaItem(
  id: 'dune',
  libraryId: 'movies',
  type: 'movie',
  title: 'Dune',
  originalTitle: null,
  overview: 'Spice must flow.',
  year: 2021,
  rating: 8.0,
  genres: <String>['Sci-Fi', 'Adventure'],
  tmdbId: null,
  anilistId: null,
  posterKey: null,
  backdropKey: null,
  storageKey: 'media/dune.mkv',
  fileName: 'dune.mkv',
  sizeBytes: 1000,
  subtitles: <SubtitleTrack>[],
  episodes: <EpisodeItem>[],
  addedAt: '2026-01-01T00:00:00.000Z',
);

MediaCatalog _sampleCatalog() => MediaCatalog(
  updatedAt: '2026-01-06T00:00:00.000Z',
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
  items: const <MediaItem>[_dune, _severance, _frieren],
);

Future<ProgressController> _makeController() async {
  final controller = ProgressController(repository: _FakeCatalogRepository());
  await controller.load();
  return controller;
}

/// Entries anchored around "today" so the weekly timeline has content.
List<ScheduleEntry> _todayEntries() {
  final now = DateTime.now().toUtc();
  final today = DateTime.utc(now.year, now.month, now.day);
  return <ScheduleEntry>[
    ScheduleEntry(
      id: 'anilist:1',
      title: 'Frieren',
      libraryType: LibraryType.anime,
      airingAt: today.add(const Duration(hours: 10)),
      sourceProvider: ScheduleProvider.anilist,
      episodeNumber: 1,
      format: 'TV',
    ),
    ScheduleEntry(
      id: 'anilist:2',
      title: 'Severance',
      libraryType: LibraryType.series,
      airingAt: today.add(const Duration(hours: 14)),
      sourceProvider: ScheduleProvider.anilist,
      episodeNumber: 9,
      format: 'TV',
    ),
    ScheduleEntry(
      id: 'anilist:3',
      title: 'Some Unreleased Show',
      libraryType: LibraryType.anime,
      airingAt: today.add(const Duration(hours: 20)),
      sourceProvider: ScheduleProvider.anilist,
      episodeNumber: 4,
      format: 'TV',
    ),
  ];
}

Future<void> _pumpAt(WidgetTester tester, Size size, Widget child) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  return tester.pumpWidget(
    MaterialApp(theme: MedeaTheme.dark(), home: Scaffold(body: child)),
  );
}

void main() {
  // -------------------------------------------------------------------------
  // ScheduleService — AniList GraphQL parsing
  // -------------------------------------------------------------------------
  group('ScheduleService AniList parsing', () {
    test('parses airingSchedules into ScheduleEntry list (sorted, UTC)', () async {
      final service = ScheduleService(
        httpClient: MockClient((request) async {
          expect(request.url.toString(), ScheduleService.anilistEndpoint);
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['query'], contains('airingSchedules'));
          return _jsonResponse(<String, dynamic>{
            'data': <String, dynamic>{
              'Page': <String, dynamic>{
                'airingSchedules': <Map<String, dynamic>>[
                  // Deliberately out of order to exercise chronological sort.
                  <String, dynamic>{
                    'airingAt': 1700000100,
                    'episode': 2,
                    'media': <String, dynamic>{
                      'id': 21,
                      'title': <String, dynamic>{
                        'romaji': 'Sousou no Frieren',
                        'english': 'Frieren: Beyond Journey\'s End',
                      },
                      'format': 'TV',
                      'coverImage': <String, dynamic>{
                        'large': 'https://img.example/frieren.jpg',
                      },
                    },
                  },
                  <String, dynamic>{
                    'airingAt': 1700000000,
                    'episode': null,
                    'media': <String, dynamic>{
                      'id': 42,
                      'title': <String, dynamic>{
                        'romaji': 'Dune',
                        'english': null,
                      },
                      'format': 'MOVIE',
                      'coverImage': <String, dynamic>{'large': ''},
                    },
                  },
                ],
              },
            },
          });
        }),
      );
      addTearDown(service.dispose);

      final entries = await service.fetchSchedule(
        start: DateTime.utc(2023, 11, 1),
        end: DateTime.utc(2023, 12, 1),
      );

      expect(entries, hasLength(2));

      // Sorted chronologically: the Dune movie (earlier) comes first.
      final first = entries.first;
      expect(first.title, 'Dune');
      expect(first.libraryType, LibraryType.anime);
      expect(first.sourceProvider, ScheduleProvider.anilist);
      expect(first.episodeNumber, isNull);
      expect(first.posterUrl, isNull); // empty coverImage.large -> null
      expect(first.id, 'anilist:42');
      expect(first.airingAt.isUtc, isTrue);
      expect(
        first.airingAt,
        DateTime.fromMillisecondsSinceEpoch(1700000000000, isUtc: true),
      );

      // English title is preferred over romaji; poster + episode parsed.
      final second = entries.last;
      expect(second.title, 'Frieren: Beyond Journey\'s End');
      expect(second.episodeNumber, 2);
      expect(second.posterUrl, 'https://img.example/frieren.jpg');
      expect(second.format, 'TV');
    });

    test('returns empty list on non-2xx response', () async {
      final service = ScheduleService(
        httpClient: MockClient(
          (_) async => http.Response('nope', 500),
        ),
      );
      addTearDown(service.dispose);

      final entries = await service.fetchSchedule(
        start: DateTime.utc(2023, 11, 1),
        end: DateTime.utc(2023, 12, 1),
      );
      expect(entries, isEmpty);
    });
  });

  // -------------------------------------------------------------------------
  // Availability matcher
  // -------------------------------------------------------------------------
  group('matchScheduleToCatalog', () {
    final catalog = _sampleCatalog();

    ScheduleEntry entry(String title, int? episode) => ScheduleEntry(
      id: 'anilist:x',
      title: title,
      libraryType: LibraryType.anime,
      airingAt: DateTime.utc(2026, 12, 12, 12),
      sourceProvider: ScheduleProvider.anilist,
      episodeNumber: episode,
    );

    test('available when the show and episode are present', () {
      final result = matchScheduleToCatalog(entry('Severance', 1), catalog);
      expect(result.kind, ScheduleAvailabilityKind.available);
      expect(result.isAvailable, isTrue);
      expect(result.matchedItem?.id, 'severance');
      expect(result.episode?.episodeNumber, 1);
      expect(result.label, 'Available');
    });

    test('airedMissing when the show exists but the episode is absent', () {
      final result = matchScheduleToCatalog(entry('Severance', 9), catalog);
      expect(result.kind, ScheduleAvailabilityKind.airedMissing);
      expect(result.matchedItem?.id, 'severance');
      expect(result.episode, isNull);
      expect(result.label, 'Aired • Missing');
    });

    test('notAvailable when the title is not in the catalog', () {
      final result = matchScheduleToCatalog(entry('Ghost Show', 1), catalog);
      expect(result.kind, ScheduleAvailabilityKind.notAvailable);
      expect(result.matchedItem, isNull);
      expect(result.label, 'Not Available');
    });

    test('available movie without episode number when playable', () {
      final result = matchScheduleToCatalog(entry('Dune', null), catalog);
      expect(result.kind, ScheduleAvailabilityKind.available);
      expect(result.matchedItem?.id, 'dune');
      expect(result.episode, isNull);
    });
  });

  // -------------------------------------------------------------------------
  // Countdown formatting + missing-episode detection
  // -------------------------------------------------------------------------
  group('countdown + missing episode logic', () {
    test('formatAiringCountdown renders d/h/m units', () {
      expect(
        formatAiringCountdown(const Duration(days: 2, hours: 3, minutes: 12)),
        '2d 3h 12m',
      );
      expect(
        formatAiringCountdown(const Duration(hours: 5, minutes: 7)),
        '5h 7m',
      );
      expect(formatAiringCountdown(const Duration(minutes: 9)), '9m');
      expect(
        formatAiringCountdown(const Duration(seconds: -30)),
        '0m',
      );
    });

    test('isAiredEpisodeMissing detects newer aired episodes', () {
      const episodes = <EpisodeItem>[
        EpisodeItem(
          id: 'e1',
          seasonNumber: 1,
          episodeNumber: 1,
          title: '',
          overview: '',
          storageKey: 'k',
          fileName: 'f',
          sizeBytes: 1,
          durationSec: 1,
          subtitles: <SubtitleTrack>[],
          addedAt: '2026-01-01T00:00:00.000Z',
        ),
        EpisodeItem(
          id: 'e3',
          seasonNumber: 1,
          episodeNumber: 3,
          title: '',
          overview: '',
          storageKey: 'k',
          fileName: 'f',
          sizeBytes: 1,
          durationSec: 1,
          subtitles: <SubtitleTrack>[],
          addedAt: '2026-01-01T00:00:00.000Z',
        ),
      ];

      // Aired episode 5 > highest stored (3) -> missing.
      expect(
        isAiredEpisodeMissing(
          const ShowAiringStatus(lastAiredEpisodeNumber: 5),
          episodes,
        ),
        isTrue,
      );
      // Aired episode 3 == highest stored -> not missing.
      expect(
        isAiredEpisodeMissing(
          const ShowAiringStatus(lastAiredEpisodeNumber: 3),
          episodes,
        ),
        isFalse,
      );
      // Unknown last-aired -> never missing.
      expect(
        isAiredEpisodeMissing(const ShowAiringStatus(), episodes),
        isFalse,
      );
      // Empty storage with any aired episode -> missing.
      expect(
        isAiredEpisodeMissing(
          const ShowAiringStatus(lastAiredEpisodeNumber: 1),
          const <EpisodeItem>[],
        ),
        isTrue,
      );
    });

    test('formatAiredAgo produces relative labels', () {
      expect(formatAiredAgo(const Duration(days: 2)), '2 days ago');
      expect(formatAiredAgo(const Duration(days: 1)), '1 day ago');
      expect(formatAiredAgo(const Duration(hours: 3)), '3 hours ago');
      expect(formatAiredAgo(const Duration(minutes: 5)), '5 minutes ago');
    });
  });

  // -------------------------------------------------------------------------
  // Unified ±7-day window + per-day caching / pagination
  // -------------------------------------------------------------------------
  group('scheduleWindow', () {
    test('returns 15 consecutive days from today-7 to today+7', () {
      final today = DateTime(2026, 12, 13);
      final window = scheduleWindow(today);

      expect(window, hasLength(15));
      expect(window.first, DateTime(2026, 12, 6));
      expect(window.last, DateTime(2026, 12, 20));
      expect(window[7], today); // today sits in the middle

      // Every entry is normalised to midnight and strictly increasing.
      for (var i = 0; i < window.length; i++) {
        expect(window[i].hour, 0);
        expect(window[i].minute, 0);
        if (i > 0) {
          expect(window[i].isAfter(window[i - 1]), isTrue);
        }
      }
    });

    test('scheduleDateKey formats YYYY-MM-DD with zero padding', () {
      expect(scheduleDateKey(DateTime(2026, 1, 5)), '2026-01-05');
      expect(scheduleDateKey(DateTime(2026, 12, 13)), '2026-12-13');
    });
  });

  group('ScheduleService.fetchScheduleForDay', () {
    test('caches a single day so repeat calls hit the network once', () async {
      var requests = 0;
      final service = ScheduleService(
        httpClient: MockClient((request) async {
          requests++;
          return _jsonResponse(<String, dynamic>{
            'data': <String, dynamic>{
              'Page': <String, dynamic>{
                'pageInfo': <String, dynamic>{'hasNextPage': false},
                'airingSchedules': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'airingAt':
                        DateTime.utc(2026, 12, 13, 12).millisecondsSinceEpoch ~/
                        1000,
                    'episode': 1,
                    'media': <String, dynamic>{
                      'id': 1,
                      'title': <String, dynamic>{'romaji': 'Show', 'english': null},
                      'format': 'TV',
                      'coverImage': <String, dynamic>{'large': ''},
                    },
                  },
                ],
              },
            },
          });
        }),
      );
      addTearDown(service.dispose);

      final day = DateTime(2026, 12, 13);
      final first = await service.fetchScheduleForDay(day: day);
      final second = await service.fetchScheduleForDay(day: day);

      expect(first, hasLength(1));
      expect(second, hasLength(1));
      expect(requests, 1); // second call served from the in-memory cache
    });

    test('paginates a day that exceeds one AniList page', () async {
      var requests = 0;
      final service = ScheduleService(
        httpClient: MockClient((request) async {
          requests++;
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final variables = body['variables'] as Map<String, dynamic>;
          final page = variables['page'] as int;
          final hasNext = page < 2;
          return _jsonResponse(<String, dynamic>{
            'data': <String, dynamic>{
              'Page': <String, dynamic>{
                'pageInfo': <String, dynamic>{'hasNextPage': hasNext},
                'airingSchedules': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'airingAt':
                        DateTime.utc(2026, 12, 13, page)
                            .millisecondsSinceEpoch ~/
                        1000,
                    'episode': page,
                    'media': <String, dynamic>{
                      'id': page,
                      'title': <String, dynamic>{
                        'romaji': 'Show $page',
                        'english': null,
                      },
                      'format': 'TV',
                      'coverImage': <String, dynamic>{'large': ''},
                    },
                  },
                ],
              },
            },
          });
        }),
      );
      addTearDown(service.dispose);

      final entries = await service.fetchScheduleForDay(
        day: DateTime(2026, 12, 13),
      );

      expect(requests, 2);
      expect(entries, hasLength(2));
    });
  });

  // -------------------------------------------------------------------------
  // Widget rendering at desktop + mobile viewports
  // -------------------------------------------------------------------------
  const desktop = Size(1440, 900);
  const mobile = Size(390, 844);

  group('UI renders without overflow', () {
    for (final size in <Size>[desktop, mobile]) {
      final label = '${size.width.toInt()}x${size.height.toInt()}';

      testWidgets('HomeScreen @ $label', (tester) async {
        final controller = await _makeController();
        addTearDown(controller.dispose);

        await _pumpAt(
          tester,
          size,
          HomeScreen(
            catalog: _sampleCatalog(),
            s3: null,
            progressController: controller,
            onOpenItem: (_) {},
            onPlayTarget: (_) {},
            onRefresh: () async {},
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
      });

      testWidgets('BrowseScreen @ $label', (tester) async {
        await _pumpAt(
          tester,
          size,
          BrowseScreen(
            catalog: _sampleCatalog(),
            s3: null,
            onOpenItem: (_) {},
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
      });

      testWidgets('ScheduleScreen @ $label', (tester) async {
        final source = _FakeScheduleSource(_todayEntries());
        await _pumpAt(
          tester,
          size,
          ScheduleScreen(
            scheduleSource: source,
            catalog: _sampleCatalog(),
            s3: null,
            onOpenItem: (_) {},
            onPlayTarget: (_) {},
          ),
        );
        // Resolve the initial fetch + rebuild.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('ScheduleScreen unified view renders @ mobile', (
      tester,
    ) async {
      final source = _FakeScheduleSource(_todayEntries());
      await _pumpAt(
        tester,
        mobile,
        ScheduleScreen(
          scheduleSource: source,
          catalog: _sampleCatalog(),
          s3: null,
          onOpenItem: (_) {},
          onPlayTarget: (_) {},
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // The broken Weekly/Monthly toggle is gone in favour of a single
      // unified 15-day window.
      expect(find.text('Weekly'), findsNothing);
      expect(find.text('Monthly'), findsNothing);

      // Today is centred and highlighted in the date pill bar.
      expect(find.text('TODAY'), findsOneWidget);

      // Switching the type filter re-renders without error.
      await tester.tap(find.text('Movies'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(tester.takeException(), isNull);
    });
  });
}
