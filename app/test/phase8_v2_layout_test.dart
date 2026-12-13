import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:medea/core/catalog/catalog_models.dart';
import 'package:medea/core/metadata/metadata_service.dart';
import 'package:medea/core/sources/local_media_source.dart';
import 'package:medea/core/sources/source_models.dart';
import 'package:medea/core/theme/medea_theme.dart';
import 'package:medea/core/theme/s3_image.dart';

/// Writes [files] (relative path -> bytes) under [root], creating parents.
Future<void> _writeTree(
  Directory root,
  Map<String, List<int>> files,
) async {
  for (final entry in files.entries) {
    final file = File('${root.path}/${entry.key}');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(entry.value);
  }
}

const MediaItem _baseItem = MediaItem(
  id: 'item-1',
  libraryId: 'movies',
  type: 'movie',
  title: 'Base',
  originalTitle: null,
  overview: '',
  year: 2020,
  rating: null,
  genres: <String>[],
  tmdbId: null,
  anilistId: null,
  posterKey: null,
  backdropKey: null,
  storageKey: 'movies/item-1/item-1.mkv',
  fileName: 'item-1.mkv',
  sizeBytes: 10,
  subtitles: <SubtitleTrack>[],
  episodes: <EpisodeItem>[],
  addedAt: '2026-01-01T00:00:00Z',
);

void main() {
  // ---------------------------------------------------------------------------
  // (a) Metadata persistence: freshly fetched external https artwork survives a
  //     refresh by being stored in the key fields.
  // ---------------------------------------------------------------------------
  group('keyifyExternalImages', () {
    test('moves external https poster/backdrop URLs into the key fields', () {
      final item = _baseItem.copyWith(
        posterUrl: 'https://image.tmdb.org/t/p/w500/poster.jpg',
        backdropUrl: 'https://image.tmdb.org/t/p/w1280/backdrop.jpg',
      );

      final result = keyifyExternalImages(item);

      expect(result.posterKey, 'https://image.tmdb.org/t/p/w500/poster.jpg');
      expect(
        result.backdropKey,
        'https://image.tmdb.org/t/p/w1280/backdrop.jpg',
      );
      // The URL fields are left populated for immediate rendering.
      expect(result.posterUrl, item.posterUrl);
      expect(result.backdropUrl, item.backdropUrl);
    });

    test('preserves real object keys over the URL fields', () {
      final item = _baseItem.copyWith(
        posterKey: 'movies/item-1/poster.jpg',
        posterUrl: 'https://image.tmdb.org/t/p/w500/poster.jpg',
      );

      final result = keyifyExternalImages(item);

      expect(result.posterKey, 'movies/item-1/poster.jpg');
    });

    test('is a no-op when there is nothing to keyify', () {
      final result = keyifyExternalImages(_baseItem);
      expect(identical(result, _baseItem), isTrue);
    });
  });

  // ---------------------------------------------------------------------------
  // (b) S3Image treats an external https objectKey as a direct URL and does not
  //     require an S3 client (so a keyified URL never vanishes).
  // ---------------------------------------------------------------------------
  group('S3Image external URL handling', () {
    testWidgets('renders without an S3 client when the key is an https URL', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: MedeaTheme.dark(),
          home: const Scaffold(
            body: Center(
              child: S3Image(
                s3: null,
                objectKey: 'https://image.tmdb.org/t/p/w500/poster.jpg',
                cacheWidth: 120,
                width: 60,
                height: 90,
              ),
            ),
          ),
        ),
      );

      // The disk cache is unavailable in a unit-test environment, so the URL
      // fetch fails gracefully into the fallback — the key point is that no S3
      // client was needed and nothing throws.
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.takeException(), isNull);
    });

    testWidgets('treats an absolute path key as a local file', (tester) async {
      final directory = Directory.systemTemp.createTempSync('medea_8_img_');
      addTearDown(() => directory.deleteSync(recursive: true));
      final poster = File('${directory.path}/poster.jpg');
      poster.writeAsBytesSync(<int>[0, 1, 2, 3]);

      await tester.pumpWidget(
        MaterialApp(
          theme: MedeaTheme.dark(),
          home: Scaffold(
            body: Center(
              child: S3Image(
                s3: null,
                objectKey: poster.path,
                cacheWidth: 120,
                width: 60,
                height: 90,
              ),
            ),
          ),
        ),
      );

      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byType(S3Image), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  // ---------------------------------------------------------------------------
  // (c) Per-item folder layout: movies/<slug>/ with subtitles/, audio/ and
  //     poster/backdrop, and series/<slug>/season-NN/ subfolders.
  // ---------------------------------------------------------------------------
  group('LocalMediaSource per-item folder layout', () {
    test('scans a movie folder with nested subtitles, audio and artwork',
        () async {
      final root = await Directory.systemTemp.createTemp('medea_8_movie_');
      addTearDown(() => root.delete(recursive: true));

      await _writeTree(root, <String, List<int>>{
        'movies/Inception/Inception.mkv': <int>[0, 1, 2, 3],
        'movies/Inception/poster.jpg': <int>[0, 1],
        'movies/Inception/backdrop.jpg': <int>[0, 1],
        'movies/Inception/subtitles/en.srt': <int>[0, 1],
        'movies/Inception/audio/commentary.mka': <int>[0, 1],
      });

      final scanner = LocalMediaSource(
        config: LocalSourceConfig(directories: <String>[root.path]),
        sourceId: 'local-movie',
      );
      final items = await scanner.scan();

      expect(items, hasLength(1));
      final movie = items.single;
      expect(movie.type, 'movie');
      expect(movie.title, 'Inception');

      // Artwork from the item folder is loaded as the item's poster/backdrop.
      expect(movie.posterKey, endsWith('poster.jpg'));
      expect(movie.backdropKey, endsWith('backdrop.jpg'));

      // Nested subtitles/ and audio/ sidecars are detected.
      expect(movie.subtitles, hasLength(1));
      expect(movie.subtitles.single.format, 'srt');
      expect(movie.subtitles.single.localPath, endsWith('subtitles/en.srt'));
      expect(movie.audioTracks, hasLength(1));
      expect(movie.audioTracks.single.format, 'mka');
      expect(
        movie.audioTracks.single.localPath,
        endsWith('audio/commentary.mka'),
      );
    });

    test('scans a series folder with season subfolders and root artwork',
        () async {
      final root = await Directory.systemTemp.createTemp('medea_8_series_');
      addTearDown(() => root.delete(recursive: true));

      await _writeTree(root, <String, List<int>>{
        'series/Breaking Bad/poster.jpg': <int>[0, 1],
        'series/Breaking Bad/backdrop.jpg': <int>[0, 1],
        'series/Breaking Bad/season-01/Breaking.Bad.S01E01.mkv': <int>[0, 1],
        'series/Breaking Bad/season-01/subtitles/e01_en.srt': <int>[0, 1],
        'series/Breaking Bad/season-01/audio/e01_jpn.mka': <int>[0, 1],
        'series/Breaking Bad/season-01/Breaking.Bad.S01E02.mkv': <int>[0, 1],
      });

      final scanner = LocalMediaSource(
        config: LocalSourceConfig(directories: <String>[root.path]),
        sourceId: 'local-series',
      );
      final items = await scanner.scan();

      expect(items, hasLength(1));
      final series = items.single;
      expect(series.type, 'series');
      expect(series.title, 'Breaking Bad');
      expect(series.episodes, hasLength(2));

      // Series-level artwork lives in the series root (parent of season-NN).
      expect(series.posterKey, endsWith('poster.jpg'));
      expect(series.backdropKey, endsWith('backdrop.jpg'));

      final first = series.episodes.first;
      expect(first.seasonNumber, 1);
      expect(first.episodeNumber, 1);
      // Episode subtitles/audio resolve through the e01_ episode prefix.
      expect(first.subtitles, hasLength(1));
      expect(first.subtitles.single.localPath, endsWith('subtitles/e01_en.srt'));
      expect(first.audioTracks, hasLength(1));
      expect(first.audioTracks.single.localPath, endsWith('audio/e01_jpn.mka'));

      // The second episode has no matching sidecars of its own.
      final second = series.episodes.last;
      expect(second.episodeNumber, 2);
      expect(second.subtitles, isEmpty);
      expect(second.audioTracks, isEmpty);
    });

    test('still supports legacy flat sidecars next to the video', () async {
      final root = await Directory.systemTemp.createTemp('medea_8_flat_');
      addTearDown(() => root.delete(recursive: true));

      await _writeTree(root, <String, List<int>>{
        'Old Movie.mkv': <int>[0, 1],
        'Old Movie.en.srt': <int>[0, 1],
      });

      final scanner = LocalMediaSource(
        config: LocalSourceConfig(directories: <String>[root.path]),
      );
      final items = await scanner.scan();

      expect(items, hasLength(1));
      expect(items.single.subtitles, hasLength(1));
      expect(items.single.subtitles.single.lang, isNotEmpty);
    });
  });
}
