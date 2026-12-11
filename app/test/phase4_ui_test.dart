import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:medea/core/catalog/catalog_models.dart';
import 'package:medea/core/catalog/catalog_repository.dart';
import 'package:medea/core/catalog/progress_controller.dart';
import 'package:medea/core/config/s3_config.dart';
import 'package:medea/core/player/playback_helpers.dart';
import 'package:medea/core/player/playback_target.dart';
import 'package:medea/core/s3/s3_client.dart';
import 'package:medea/core/theme/medea_theme.dart';
import 'package:medea/features/browse/browse_filter.dart';
import 'package:medea/features/browse/browse_screen.dart';
import 'package:medea/features/details/details_screen.dart';

// ---------------------------------------------------------------------------
// Fixtures
// ---------------------------------------------------------------------------

S3Config _testConfig() => S3Config(
  endpoint: 'http://localhost',
  bucket: 'test',
  accessKeyId: 'test-key',
  secretAccessKey: 'test-secret',
);

/// [CatalogRepository] test double that never touches the network.
class _FakeCatalogRepository extends CatalogRepository {
  _FakeCatalogRepository() : super(s3: S3Client(config: _testConfig()));

  ProgressStore initial = ProgressStore.empty();

  @override
  Future<ProgressStore> loadProgress() async => initial;

  @override
  Future<void> saveProgress(ProgressStore store) async {}
}

WatchProgress _progress(
  String id, {
  required int positionSec,
  int durationSec = 1200,
  bool completed = false,
}) {
  return WatchProgress(
    itemId: id,
    positionSec: positionSec,
    durationSec: durationSec,
    completed: completed,
    updatedAt: '2026-01-01T00:00:00.000Z',
  );
}

const MediaItem _inception = MediaItem(
  id: 'inception',
  libraryId: 'movies',
  type: 'movie',
  title: 'Inception',
  originalTitle: null,
  overview: 'Dreams within dreams.',
  year: 2010,
  rating: 8.8,
  genres: <String>['Action', 'Sci-Fi'],
  tmdbId: null,
  anilistId: null,
  posterKey: null,
  backdropKey: null,
  storageKey: 'media/inception.mkv',
  fileName: 'inception.mkv',
  sizeBytes: 1000,
  subtitles: <SubtitleTrack>[],
  episodes: <EpisodeItem>[],
  addedAt: '2026-01-05T00:00:00.000Z',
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

const MediaItem _severance = MediaItem(
  id: 'severance',
  libraryId: 'series',
  type: 'series',
  title: 'Severance',
  originalTitle: null,
  overview: 'Work-life balance.',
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
  // Deliberately out of order to exercise sorting by season then number.
  episodes: <EpisodeItem>[
    EpisodeItem(
      id: 'sev-s2e1',
      seasonNumber: 2,
      episodeNumber: 1,
      title: 'Hello Ms. Cobel',
      overview: '',
      storageKey: 'media/sev-s2e1.mkv',
      fileName: 'sev-s2e1.mkv',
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

const List<MediaItem> _sampleItems = <MediaItem>[
  _inception,
  _dune,
  _severance,
  _frieren,
];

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
  items: _sampleItems,
);

Map<String, LibraryType> _libraryTypes() => <String, LibraryType>{
  for (final library in _sampleCatalog().libraries) library.id: library.type,
};

Future<ProgressController> _controllerWith(
  Map<String, WatchProgress> entries,
) async {
  final repository = _FakeCatalogRepository();
  repository.initial = ProgressStore(entries: entries);
  final controller = ProgressController(repository: repository);
  await controller.load();
  return controller;
}

List<String> _visibleTitles(WidgetTester tester) {
  const known = <String>{'Inception', 'Dune', 'Severance', 'Frieren'};
  return tester
      .widgetList<Text>(find.byType(Text))
      .map((text) => text.data)
      .whereType<String>()
      .where(known.contains)
      .toList(growable: false);
}

void _sizeSurface(WidgetTester tester, {double width = 1200}) {
  tester.view.physicalSize = Size(width, 2000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  // -------------------------------------------------------------------------
  // Browse filtering + sorting (pure logic behind BrowseScreen).
  // -------------------------------------------------------------------------
  group('Browse filterAndSortItems', () {
    test('search matches the title', () {
      final result = filterAndSortItems(
        items: _sampleItems,
        libraryTypes: _libraryTypes(),
        query: 'dune',
      );
      expect(result.map((item) => item.id), <String>['dune']);
    });

    test('search matches the original title', () {
      final result = filterAndSortItems(
        items: _sampleItems,
        libraryTypes: _libraryTypes(),
        query: 'sousou',
      );
      expect(result.map((item) => item.id), <String>['frieren']);
    });

    test('search matches genres', () {
      final result = filterAndSortItems(
        items: _sampleItems,
        libraryTypes: _libraryTypes(),
        query: 'mystery',
      );
      expect(result.map((item) => item.id), <String>['severance']);
    });

    test('library filters keep only matching items', () {
      final movies = filterAndSortItems(
        items: _sampleItems,
        libraryTypes: _libraryTypes(),
        filter: BrowseLibraryFilter.movies,
      );
      expect(
        movies.map((item) => item.id).toSet(),
        <String>{'inception', 'dune'},
      );

      final series = filterAndSortItems(
        items: _sampleItems,
        libraryTypes: _libraryTypes(),
        filter: BrowseLibraryFilter.series,
      );
      expect(series.map((item) => item.id), <String>['severance']);

      final anime = filterAndSortItems(
        items: _sampleItems,
        libraryTypes: _libraryTypes(),
        filter: BrowseLibraryFilter.anime,
      );
      expect(anime.map((item) => item.id), <String>['frieren']);
    });

    test('genre filter keeps only items carrying the genre', () {
      final result = filterAndSortItems(
        items: _sampleItems,
        libraryTypes: _libraryTypes(),
        genre: 'Sci-Fi',
      );
      expect(result.map((item) => item.id).toSet(), <String>{
        'inception',
        'dune',
      });
    });

    test('recently added sorts newest first', () {
      final result = filterAndSortItems(
        items: _sampleItems,
        libraryTypes: _libraryTypes(),
      );
      expect(result.map((item) => item.id), <String>[
        'inception',
        'severance',
        'frieren',
        'dune',
      ]);
    });

    test('title A–Z sorts alphabetically', () {
      final result = filterAndSortItems(
        items: _sampleItems,
        libraryTypes: _libraryTypes(),
        sort: BrowseSortOption.titleAZ,
      );
      expect(result.map((item) => item.title), <String>[
        'Dune',
        'Frieren',
        'Inception',
        'Severance',
      ]);
    });

    test('highest rated sorts by rating descending', () {
      final result = filterAndSortItems(
        items: _sampleItems,
        libraryTypes: _libraryTypes(),
        sort: BrowseSortOption.highestRated,
      );
      expect(result.map((item) => item.id), <String>[
        'frieren',
        'inception',
        'severance',
        'dune',
      ]);
    });

    test('year newest sorts by release year descending', () {
      final result = filterAndSortItems(
        items: _sampleItems,
        libraryTypes: _libraryTypes(),
        sort: BrowseSortOption.yearNewest,
      );
      expect(result.map((item) => item.id), <String>[
        'frieren',
        'severance',
        'dune',
        'inception',
      ]);
    });
  });

  // -------------------------------------------------------------------------
  // BrowseScreen widget wiring.
  // -------------------------------------------------------------------------
  group('BrowseScreen widget', () {
    Future<void> pumpBrowse(
      WidgetTester tester,
      MediaCatalog catalog,
    ) async {
      _sizeSurface(tester);
      final s3 = S3Client(config: _testConfig());
      addTearDown(s3.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: MedeaTheme.dark(),
          home: Scaffold(
            body: BrowseScreen(
              catalog: catalog,
              s3: s3,
              onOpenItem: (_) {},
            ),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('typing in the search field filters the grid', (tester) async {
      await pumpBrowse(tester, _sampleCatalog());
      expect(find.text('Inception'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'dune');
      await tester.pump();

      expect(find.text('Dune'), findsOneWidget);
      expect(find.text('Inception'), findsNothing);
      expect(find.text('Severance'), findsNothing);
    });

    testWidgets('the Movies chip filters to movies', (tester) async {
      await pumpBrowse(tester, _sampleCatalog());
      expect(find.text('Severance'), findsOneWidget);

      await tester.tap(find.text('Movies'));
      await tester.pump();

      expect(find.text('Inception'), findsOneWidget);
      expect(find.text('Dune'), findsOneWidget);
      expect(find.text('Severance'), findsNothing);
      expect(find.text('Frieren'), findsNothing);
    });

    testWidgets('the genre dropdown filters the grid', (tester) async {
      await pumpBrowse(tester, _sampleCatalog());

      await tester.tap(find.byType(DropdownButton<String>));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      await tester.tap(find.text('Sci-Fi').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('Inception'), findsOneWidget);
      expect(find.text('Dune'), findsOneWidget);
      expect(find.text('Severance'), findsNothing);
    });

    testWidgets('the sort selector reorders the grid', (tester) async {
      await pumpBrowse(tester, _sampleCatalog());
      expect(_visibleTitles(tester).first, 'Inception');

      await tester.tap(find.byType(DropdownButton<BrowseSortOption>));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      await tester.tap(find.text('Title A–Z').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(_visibleTitles(tester).take(4), <String>[
        'Dune',
        'Frieren',
        'Inception',
        'Severance',
      ]);
    });
  });

  // -------------------------------------------------------------------------
  // Details: season grouping + next-unwatched resolution.
  // -------------------------------------------------------------------------
  group('groupBySeason', () {
    test('groups by season and sorts episodes by number', () {
      final grouped = groupBySeason(_severance);
      expect(grouped.keys.toList(), <int>[1, 2]);
      expect(
        grouped[1]!.map((episode) => episode.episodeNumber),
        <int>[1, 2],
      );
      expect(grouped[2]!.single.episodeNumber, 1);
    });
  });

  group('nextUpEpisode', () {
    test('falls back to the first episode with no progress', () async {
      final controller = await _controllerWith(<String, WatchProgress>{});
      addTearDown(controller.dispose);

      final next = nextUpEpisode(_severance, controller);
      expect(next?.id, 'sev-s1e1');
    });

    test('resumes a started-but-unfinished episode', () async {
      final controller = await _controllerWith(<String, WatchProgress>{
        'sev-s1e1': _progress('sev-s1e1', positionSec: 1200, completed: true),
        'sev-s1e2': _progress('sev-s1e2', positionSec: 120),
      });
      addTearDown(controller.dispose);

      final next = nextUpEpisode(_severance, controller);
      expect(next?.id, 'sev-s1e2');
    });

    test('in-progress wins over an earlier unwatched episode', () async {
      final controller = await _controllerWith(<String, WatchProgress>{
        'sev-s1e2': _progress('sev-s1e2', positionSec: 120),
      });
      addTearDown(controller.dispose);

      final next = nextUpEpisode(_severance, controller);
      expect(next?.id, 'sev-s1e2');
    });

    test('advances to the first unwatched episode when earlier ones finish',
        () async {
      final controller = await _controllerWith(<String, WatchProgress>{
        'sev-s1e1': _progress('sev-s1e1', positionSec: 1200, completed: true),
        'sev-s1e2': _progress('sev-s1e2', positionSec: 1200, completed: true),
      });
      addTearDown(controller.dispose);

      final next = nextUpEpisode(_severance, controller);
      expect(next?.id, 'sev-s2e1');
    });
  });

  // -------------------------------------------------------------------------
  // DetailsScreen widget wiring.
  // -------------------------------------------------------------------------
  group('DetailsScreen widget', () {
    testWidgets('shows season chips and targets the next-up episode',
        (tester) async {
      _sizeSurface(tester);

      final controller = await _controllerWith(<String, WatchProgress>{
        'sev-s1e1': _progress('sev-s1e1', positionSec: 1200, completed: true),
        'sev-s1e2': _progress('sev-s1e2', positionSec: 120),
      });
      addTearDown(controller.dispose);

      final s3 = S3Client(config: _testConfig());
      addTearDown(s3.dispose);

      PlaybackTarget? captured;
      await tester.pumpWidget(
        MaterialApp(
          theme: MedeaTheme.dark(),
          home: DetailsScreen(
            item: _severance,
            s3: s3,
            progressController: controller,
            onPlayTarget: (target) => captured = target,
          ),
        ),
      );
      await tester.pump();

      // Both seasons are offered, and the next-up episode is S01 E02.
      expect(find.text('Season 1'), findsOneWidget);
      expect(find.text('Season 2'), findsOneWidget);
      expect(find.text('Half Loop'), findsOneWidget);

      await tester.ensureVisible(find.text('Resume'));
      await tester.pump();
      await tester.tap(find.text('Resume'));
      await tester.pump();

      expect(captured, isNotNull);
      expect(captured!.itemId, 'sev-s1e2');

      // Switching to season 2 shows its episodes.
      await tester.ensureVisible(find.text('Season 2'));
      await tester.pump();
      await tester.tap(find.text('Season 2'));
      await tester.pump();

      expect(find.text('Hello Ms. Cobel'), findsOneWidget);
      expect(find.text('Half Loop'), findsNothing);
    });
  });
}
