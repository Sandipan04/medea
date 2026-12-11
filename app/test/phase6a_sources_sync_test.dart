import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:medea/core/catalog/catalog_models.dart';
import 'package:medea/core/catalog/catalog_repository.dart';
import 'package:medea/core/config/s3_config.dart';
import 'package:medea/core/s3/s3_client.dart';
import 'package:medea/core/sources/local_media_source.dart';
import 'package:medea/core/sources/source_models.dart';

/// A [WatchProgress] fixture with an explicit UTC timestamp.
WatchProgress _progress({
  required String itemId,
  required int positionSec,
  required String updatedAt,
  int durationSec = 1000,
  bool completed = false,
}) {
  return WatchProgress(
    itemId: itemId,
    positionSec: positionSec,
    durationSec: durationSec,
    completed: completed,
    updatedAt: updatedAt,
  );
}

S3Client _client({http.Client? httpClient}) {
  return S3Client(
    config: S3Config(
      endpoint: 'https://example.com',
      bucket: 'test',
      accessKeyId: 'AKIDEXAMPLE',
      secretAccessKey: 'secret',
    ),
    httpClient: httpClient,
  );
}

void main() {
  // ---------------------------------------------------------------------------
  // LocalMediaSource: pure filename parsing
  // ---------------------------------------------------------------------------
  group('LocalMediaSource.parseEpisodeInfo', () {
    test('parses S01E02', () {
      final ref = LocalMediaSource.parseEpisodeInfo('Show Name S01E02 1080p');
      expect(ref, isNotNull);
      expect(ref!.season, 1);
      expect(ref.episode, 2);
    });

    test('parses 1x02', () {
      final ref = LocalMediaSource.parseEpisodeInfo('Show Name 1x02');
      expect(ref, isNotNull);
      expect(ref!.season, 1);
      expect(ref.episode, 2);
    });

    test('parses "Episode 02" as season 1', () {
      final ref = LocalMediaSource.parseEpisodeInfo('Some Show Episode 02');
      expect(ref, isNotNull);
      expect(ref!.season, 1);
      expect(ref.episode, 2);
    });

    test('returns null for a standalone movie', () {
      expect(LocalMediaSource.parseEpisodeInfo('My Movie (2019)'), isNull);
    });
  });

  group('LocalMediaSource.cleanMediaTitle', () {
    test('strips episode markers, noise and years', () {
      expect(
        LocalMediaSource.cleanMediaTitle('Show Name S01E02 1080p WEB-DL x264'),
        'Show Name',
      );
    });

    test('strips bracketed groups', () {
      expect(
        LocalMediaSource.cleanMediaTitle('[Group] My Movie 2019 [1080p]'),
        'My Movie',
      );
    });
  });

  // ---------------------------------------------------------------------------
  // LocalMediaSource: filesystem scan
  // ---------------------------------------------------------------------------
  group('LocalMediaSource.scan', () {
    late Directory tempDir;
    late List<MediaItem> items;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('medea_phase6a_');
      // Two episodes of the same show -> one grouped series item.
      File('${tempDir.path}/Show Name S01E02.mkv').writeAsStringSync('');
      File('${tempDir.path}/Show Name S01E03.mkv').writeAsStringSync('');
      // A standalone movie with a language-tagged sidecar subtitle.
      File('${tempDir.path}/My Movie (2019).mp4').writeAsStringSync('');
      File('${tempDir.path}/My Movie (2019).en.srt').writeAsStringSync('');

      final source = LocalMediaSource(
        config: LocalSourceConfig(directories: <String>[tempDir.path]),
      );
      items = await source.scan();
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('groups S01E02 + S01E03 into a single series item', () {
      final series = items.where((item) => item.type == 'series').toList();
      expect(series, hasLength(1));

      final show = series.single;
      expect(show.title.toLowerCase(), contains('show name'));
      expect(show.libraryId, 'series');
      expect(show.sourceType, MediaSourceType.local);
      expect(show.episodes, hasLength(2));

      final numbers = show.episodes
          .map((episode) => (episode.seasonNumber, episode.episodeNumber))
          .toList();
      expect(numbers, <(int, int)>[(1, 2), (1, 3)]);

      for (final episode in show.episodes) {
        expect(episode.localFilePath, isNotNull);
        expect(episode.localFilePath, endsWith('.mkv'));
        expect(episode.storageKey, isEmpty);
      }
      expect(show.localFilePath, isNotNull);
    });

    test('treats a standalone file as a local movie', () {
      final movies = items.where((item) => item.type == 'movie').toList();
      expect(movies, hasLength(1));

      final movie = movies.single;
      expect(movie.title.toLowerCase(), contains('my movie'));
      expect(movie.libraryId, 'movies');
      expect(movie.year, 2019);
      expect(movie.sourceType, MediaSourceType.local);
      expect(movie.localFilePath, isNotNull);
      expect(movie.localFilePath, endsWith('.mp4'));
      expect(movie.storageKey, isNull);
      expect(movie.episodes, isEmpty);
    });

    test('auto-detects a language-tagged sidecar subtitle', () {
      final movie = items.singleWhere((item) => item.type == 'movie');
      expect(movie.subtitles, hasLength(1));

      final track = movie.subtitles.single;
      expect(track.lang, 'en');
      expect(track.format, 'srt');
      expect(track.localPath, isNotNull);
      expect(track.localPath, endsWith('My Movie (2019).en.srt'));
      expect(track.storageKey, isEmpty);
    });

    test('every scanned item is tagged local', () {
      expect(items, isNotEmpty);
      for (final item in items) {
        expect(item.sourceType, MediaSourceType.local);
      }
    });
  });

  // ---------------------------------------------------------------------------
  // Per-device progress: Last-Write-Wins merge
  // ---------------------------------------------------------------------------
  group('mergeProgressStores (per-device LWW)', () {
    ProgressStore storeOf(List<WatchProgress> entries) {
      var store = ProgressStore.empty();
      for (final entry in entries) {
        store = store.withEntry(entry);
      }
      return store;
    }

    test('newer updatedAt wins per item without losing other items', () {
      // Device A watched item-1 further (newer) and item-2 (old).
      final deviceA = storeOf(<WatchProgress>[
        _progress(
          itemId: 'item-1',
          positionSec: 500,
          updatedAt: '2026-01-02T00:00:00.000Z',
        ),
        _progress(
          itemId: 'item-2',
          positionSec: 12,
          updatedAt: '2026-01-01T00:00:00.000Z',
        ),
      ]);

      // Device B has a STALE item-1 but a brand-new item-3.
      final deviceB = storeOf(<WatchProgress>[
        _progress(
          itemId: 'item-1',
          positionSec: 100,
          updatedAt: '2026-01-01T12:00:00.000Z',
        ),
        _progress(
          itemId: 'item-3',
          positionSec: 42,
          updatedAt: '2026-01-03T00:00:00.000Z',
        ),
      ]);

      final merged = mergeProgressStores(<ProgressStore>[deviceA, deviceB]);

      // Newer item-1 from device A wins.
      expect(merged.entries['item-1']!.positionSec, 500);
      // Device A's item-2 is preserved.
      expect(merged.entries['item-2']!.positionSec, 12);
      // Device B's item-3 is preserved.
      expect(merged.entries['item-3']!.positionSec, 42);
      expect(merged.entries, hasLength(3));
    });

    test('merge is order-independent across 3 devices', () {
      final newest = storeOf(<WatchProgress>[
        _progress(
          itemId: 'shared',
          positionSec: 900,
          updatedAt: '2026-05-01T00:00:00.000Z',
        ),
      ]);
      final middle = storeOf(<WatchProgress>[
        _progress(
          itemId: 'shared',
          positionSec: 400,
          updatedAt: '2026-04-01T00:00:00.000Z',
          // A different item only in this store.
        ),
        _progress(
          itemId: 'middle-only',
          positionSec: 7,
          updatedAt: '2026-04-01T00:00:00.000Z',
        ),
      ]);
      final oldest = storeOf(<WatchProgress>[
        _progress(
          itemId: 'shared',
          positionSec: 50,
          updatedAt: '2026-03-01T00:00:00.000Z',
        ),
      ]);

      final forward = mergeProgressStores(<ProgressStore>[newest, middle, oldest]);
      final backward = mergeProgressStores(<ProgressStore>[
        oldest,
        middle,
        newest,
      ]);

      expect(forward.entries['shared']!.positionSec, 900);
      expect(backward.entries['shared']!.positionSec, 900);
      expect(forward.entries['middle-only']!.positionSec, 7);
      expect(backward.entries['middle-only']!.positionSec, 7);
    });

    test('keeps a single device record untouched', () {
      final only = storeOf(<WatchProgress>[
        _progress(
          itemId: 'solo',
          positionSec: 33,
          updatedAt: '2026-01-01T00:00:00.000Z',
        ),
      ]);
      final merged = mergeProgressStores(<ProgressStore>[only]);
      expect(merged.entries['solo']!.positionSec, 33);
    });
  });

  // ---------------------------------------------------------------------------
  // S3Client: ListObjectsV2 XML parsing
  // ---------------------------------------------------------------------------
  group('S3Client ListObjectsV2 parsing', () {
    test('parseListKeys extracts and unescapes keys', () {
      const xml = '''
        <ListBucketResult>
          <Contents><Key>meta/users/p1/devices/a.json</Key></Contents>
          <Contents><Key>meta/users/p1/devices/b&amp;c.json</Key></Contents>
        </ListBucketResult>
      ''';
      expect(S3Client.parseListKeys(xml), <String>[
        'meta/users/p1/devices/a.json',
        'meta/users/p1/devices/b&c.json',
      ]);
    });

    test('parseIsTruncated and parseContinuationToken', () {
      const truncated = '''
        <IsTruncated>true</IsTruncated>
        <NextContinuationToken>tok-123</NextContinuationToken>
      ''';
      expect(S3Client.parseIsTruncated(truncated), isTrue);
      expect(S3Client.parseContinuationToken(truncated), 'tok-123');

      const complete = '<IsTruncated>false</IsTruncated>';
      expect(S3Client.parseIsTruncated(complete), isFalse);
      expect(S3Client.parseContinuationToken(complete), isNull);
    });

    test('listObjectKeys signs a ListObjectsV2 GET and paginates', () async {
      final requests = <Uri>[];
      final client = MockClient((request) async {
        requests.add(request.url);
        final isSecondPage =
            request.url.queryParameters['continuation-token'] == 'tok-1';
        final xml = isSecondPage
            ? '''
              <ListBucketResult>
                <IsTruncated>false</IsTruncated>
                <Contents><Key>meta/users/p1/devices/d2.json</Key></Contents>
              </ListBucketResult>
            '''
            : '''
              <ListBucketResult>
                <IsTruncated>true</IsTruncated>
                <NextContinuationToken>tok-1</NextContinuationToken>
                <Contents><Key>meta/users/p1/devices/d1.json</Key></Contents>
              </ListBucketResult>
            ''';
        return http.Response(xml, 200);
      });

      final s3 = _client(httpClient: client);
      final keys = await s3.listObjectKeys('meta/users/p1/devices/');
      s3.dispose();

      expect(keys, <String>[
        'meta/users/p1/devices/d1.json',
        'meta/users/p1/devices/d2.json',
      ]);

      // Two pages were fetched.
      expect(requests, hasLength(2));

      // Path-style addressing onto the bucket root.
      expect(requests.first.path, '/test/');
      expect(requests.first.queryParameters['list-type'], '2');
      expect(requests.first.queryParameters['prefix'], 'meta/users/p1/devices/');
      expect(
        requests.first.queryParameters.containsKey('continuation-token'),
        isFalse,
      );

      // The second page carries the continuation token.
      expect(requests[1].queryParameters['continuation-token'], 'tok-1');
    });
  });
}
