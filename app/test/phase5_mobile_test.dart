import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:medea/core/catalog/catalog_models.dart';
import 'package:medea/core/catalog/catalog_repository.dart';
import 'package:medea/core/catalog/progress_controller.dart';
import 'package:medea/core/config/s3_config.dart';
import 'package:medea/core/s3/s3_client.dart';
import 'package:medea/core/theme/medea_theme.dart';
import 'package:medea/features/browse/browse_screen.dart';
import 'package:medea/features/details/details_screen.dart';
import 'package:medea/features/home/home_screen.dart';
import 'package:medea/features/uploader/uploader_screen.dart';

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

  @override
  Future<ProgressStore> loadProgress() async => ProgressStore.empty();

  @override
  Future<void> saveProgress(ProgressStore store) async {}
}

/// [CatalogRepository] test double for the uploader that returns a fixture.
class _FakeUploadRepository extends CatalogRepository {
  _FakeUploadRepository() : super(s3: S3Client(config: _testConfig()));

  @override
  Future<MediaCatalog> loadCatalog({bool forceRefresh = false}) async =>
      _sampleCatalog();

  @override
  Future<void> saveCatalog(MediaCatalog catalog) async {}
}

const MediaItem _movie = MediaItem(
  id: 'inception',
  libraryId: 'movies',
  type: 'movie',
  title: 'Inception',
  originalTitle: null,
  overview: 'Dreams within dreams, a heist across the layers of the mind.',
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

const MediaItem _series = MediaItem(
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
  ],
  items: const <MediaItem>[_movie, _series],
);

Future<ProgressController> _makeController() async {
  final controller = ProgressController(repository: _FakeCatalogRepository());
  await controller.load();
  return controller;
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

/// Pumps [screen] at [size] and asserts the frame laid out without throwing.
Future<void> _expectNoOverflow(
  WidgetTester tester,
  Size size,
  Widget Function(S3Client s3) build,
) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final s3 = S3Client(config: _testConfig());
  addTearDown(s3.dispose);

  await tester.pumpWidget(
    MaterialApp(theme: MedeaTheme.dark(), home: build(s3)),
  );
  await tester.pump();

  expect(tester.takeException(), isNull);
}

const List<Size> _phoneSizes = <Size>[
  Size(390, 844),
  Size(360, 800),
  Size(412, 915),
];

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

void main() {
  group('narrow phone layouts render without overflow', () {
    for (final size in _phoneSizes) {
      final label = '${size.width.toInt()}x${size.height.toInt()}';

      testWidgets('HomeScreen @ $label', (tester) async {
        final controller = await _makeController();
        addTearDown(controller.dispose);

        await _expectNoOverflow(
          tester,
          size,
          (s3) => Scaffold(
            body: HomeScreen(
              catalog: _sampleCatalog(),
              s3: s3,
              progressController: controller,
              onOpenItem: (_) {},
              onPlayTarget: (_) {},
              onRefresh: () async {},
            ),
          ),
        );
      });

      testWidgets('BrowseScreen @ $label', (tester) async {
        await _expectNoOverflow(
          tester,
          size,
          (s3) => Scaffold(
            body: BrowseScreen(
              catalog: _sampleCatalog(),
              s3: s3,
              onOpenItem: (_) {},
            ),
          ),
        );
      });

      testWidgets('DetailsScreen (movie) @ $label', (tester) async {
        final controller = await _makeController();
        addTearDown(controller.dispose);

        await _expectNoOverflow(
          tester,
          size,
          (s3) => DetailsScreen(
            item: _movie,
            s3: s3,
            progressController: controller,
            onPlayTarget: (_) {},
          ),
        );
      });

      testWidgets('DetailsScreen (series) @ $label', (tester) async {
        final controller = await _makeController();
        addTearDown(controller.dispose);

        await _expectNoOverflow(
          tester,
          size,
          (s3) => DetailsScreen(
            item: _series,
            s3: s3,
            progressController: controller,
            onPlayTarget: (_) {},
          ),
        );
      });

      testWidgets('UploaderScreen @ $label', (tester) async {
        final repository = _FakeUploadRepository();

        await _expectNoOverflow(
          tester,
          size,
          (s3) => UploaderScreen(s3: s3, repository: repository),
        );

        // Let the async catalog load settle, then re-check for late errors.
        await tester.pump();
        expect(tester.takeException(), isNull);
      });
    }
  });
}
