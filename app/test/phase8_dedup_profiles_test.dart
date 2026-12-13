import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:medea/core/catalog/catalog_dedup.dart';
import 'package:medea/core/catalog/catalog_models.dart';
import 'package:medea/core/catalog/catalog_repository.dart';
import 'package:medea/core/catalog/profile_models.dart';
import 'package:medea/core/config/s3_config.dart';
import 'package:medea/core/s3/s3_client.dart';
import 'package:medea/core/sources/source_models.dart';

// ---------------------------------------------------------------------------
// Fixtures
// ---------------------------------------------------------------------------

SubtitleTrack _sub({
  required String id,
  required String lang,
  String format = 'srt',
  String storageKey = '',
  String? localPath,
}) {
  return SubtitleTrack(
    id: id,
    lang: lang,
    label: lang,
    format: format,
    storageKey: storageKey,
    localPath: localPath,
  );
}

AudioTrack _audio({
  required String id,
  required String lang,
  String format = 'mka',
  String storageKey = '',
  String? localPath,
}) {
  return AudioTrack(
    id: id,
    lang: lang,
    label: lang,
    format: format,
    storageKey: storageKey,
    localPath: localPath,
  );
}

MediaItem _movie({
  required String id,
  required String sourceId,
  required MediaSourceType sourceType,
  int? tmdbId,
  String title = 'Blade Runner 2049',
  int? year = 2017,
  String fileName = 'Blade.Runner.2049.1080p.mkv',
  String? localFilePath,
  String? storageKey,
  String? storageId,
  List<SubtitleTrack> subtitles = const <SubtitleTrack>[],
  List<AudioTrack> audioTracks = const <AudioTrack>[],
}) {
  return MediaItem(
    id: id,
    libraryId: 'movies',
    type: 'movie',
    title: title,
    originalTitle: null,
    overview: '',
    year: year,
    rating: null,
    genres: const <String>[],
    tmdbId: tmdbId,
    anilistId: null,
    posterKey: null,
    backdropKey: null,
    storageKey: storageKey,
    fileName: fileName,
    sizeBytes: 1000,
    subtitles: subtitles,
    audioTracks: audioTracks,
    episodes: const <EpisodeItem>[],
    addedAt: '2026-01-01T00:00:00.000Z',
    sourceType: sourceType,
    localFilePath: localFilePath,
    storageId: storageId,
    sourceId: sourceId,
  );
}

EpisodeItem _episode({
  required String id,
  required int season,
  required int episode,
  String title = 'Episode',
  String overview = '',
  String fileName = 'Show.S01E01.1080p.mkv',
  String storageKey = '',
  String? localFilePath,
  List<SubtitleTrack> subtitles = const <SubtitleTrack>[],
  List<AudioTrack> audioTracks = const <AudioTrack>[],
}) {
  return EpisodeItem(
    id: id,
    seasonNumber: season,
    episodeNumber: episode,
    title: title,
    overview: overview,
    storageKey: storageKey,
    fileName: fileName,
    sizeBytes: 500,
    durationSec: 2700,
    subtitles: subtitles,
    audioTracks: audioTracks,
    addedAt: '2026-01-01T00:00:00.000Z',
    localFilePath: localFilePath,
  );
}

MediaItem _series({
  required String id,
  required String sourceId,
  required MediaSourceType sourceType,
  int? tmdbId,
  String title = 'The Show',
  int? year = 2020,
  String? storageId,
  required List<EpisodeItem> episodes,
}) {
  return MediaItem(
    id: id,
    libraryId: 'series',
    type: 'series',
    title: title,
    originalTitle: null,
    overview: '',
    year: year,
    rating: null,
    genres: const <String>[],
    tmdbId: tmdbId,
    anilistId: null,
    posterKey: null,
    backdropKey: null,
    storageKey: null,
    fileName: null,
    sizeBytes: null,
    subtitles: const <SubtitleTrack>[],
    audioTracks: const <AudioTrack>[],
    episodes: episodes,
    addedAt: '2026-01-01T00:00:00.000Z',
    sourceType: sourceType,
    storageId: storageId,
    sourceId: sourceId,
  );
}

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

ProgressStore _storeOf(List<WatchProgress> entries) {
  var store = ProgressStore.empty();
  for (final entry in entries) {
    store = store.withEntry(entry);
  }
  return store;
}

/// A tiny in-memory S3 backend served through [MockClient], enough for
/// `getObject`, `putObject` and `listObjectKeys` (path-style `/bucket/key`).
class _MemoryS3 {
  final Map<String, List<int>> objects = <String, List<int>>{};

  http.Client client() {
    return MockClient((request) async {
      final query = request.url.queryParameters;
      if (request.method == 'GET' && query['list-type'] == '2') {
        final prefix = query['prefix'] ?? '';
        final keys = objects.keys
            .where((key) => key.startsWith(prefix))
            .toList()
          ..sort();
        final contents = keys
            .map((key) => '<Contents><Key>$key</Key></Contents>')
            .join();
        return http.Response(
          '<ListBucketResult>$contents</ListBucketResult>',
          200,
        );
      }
      final key = _keyFromPath(request.url.path);
      if (request.method == 'PUT') {
        objects[key] = List<int>.from(request.bodyBytes);
        return http.Response('', 200);
      }
      if (request.method == 'GET') {
        final data = objects[key];
        if (data == null) {
          return http.Response('Not found', 404);
        }
        return http.Response.bytes(data, 200);
      }
      return http.Response('', 200);
    });
  }

  static String _keyFromPath(String path) {
    const bucketPrefix = '/test/';
    if (path.startsWith(bucketPrefix)) {
      return path.substring(bucketPrefix.length);
    }
    return path.startsWith('/') ? path.substring(1) : path;
  }
}

S3Client _s3Client(_MemoryS3 backend) {
  return S3Client(
    config: S3Config(
      endpoint: 'https://example.com',
      bucket: 'test',
      accessKeyId: 'AKIDEXAMPLE',
      secretAccessKey: 'secret',
    ),
    httpClient: backend.client(),
  );
}

void main() {
  // ---------------------------------------------------------------------------
  // Task 1: Duplicate merging across sources and within one storage
  // ---------------------------------------------------------------------------
  group('mergeDuplicateCatalogItems: movies across Local + S3 + Medea Server', () {
    test('collapses three copies into one item with three variants', () {
      final items = <MediaItem>[
        _movie(
          id: 'm-local',
          sourceId: 'src-local',
          sourceType: MediaSourceType.local,
          tmdbId: 335984,
          fileName: 'Blade.Runner.2049.1080p.mkv',
          localFilePath: '/media/Blade.Runner.2049.1080p.mkv',
        ),
        _movie(
          id: 'm-server',
          sourceId: 'src-server',
          sourceType: MediaSourceType.medeaServer,
          tmdbId: 335984,
          fileName: 'Blade.Runner.2049.2160p.mkv',
          storageKey: 'movies/br2049.mkv',
          storageId: 'node-1',
        ),
        _movie(
          id: 'm-s3',
          sourceId: 'src-s3',
          sourceType: MediaSourceType.rawS3,
          tmdbId: 335984,
          fileName: 'Blade.Runner.2049.720p.mkv',
          storageKey: 'movies/br2049.mkv',
        ),
      ];

      final merged = mergeDuplicateCatalogItems(items);
      expect(merged, hasLength(1));

      final movie = merged.single;
      expect(movie.variants, hasLength(3));
      expect(
        movie.variants.map((v) => v.sourceId).toSet(),
        <String>{'src-local', 'src-server', 'src-s3'},
      );

      // Backward-compatible single-source fields mirror the primary variant.
      expect(movie.primaryVariant.sourceType, MediaSourceType.local);
      expect(movie.sourceType, MediaSourceType.local);
      expect(movie.sourceId, 'src-local');
      expect(movie.localFilePath, '/media/Blade.Runner.2049.1080p.mkv');
      expect(movie.primaryVariant.qualityTag, '1080p');

      // Variant ordering follows local -> medeaServer -> rawS3.
      expect(
        movie.variants.map((v) => v.sourceType).toList(),
        <MediaSourceType>[
          MediaSourceType.local,
          MediaSourceType.medeaServer,
          MediaSourceType.rawS3,
        ],
      );
      expect(movie.variants[0].displayLabel, 'Local • 1080p');
    });

    test('uses normalized title + year when no external ids exist', () {
      final items = <MediaItem>[
        _movie(
          id: 'a',
          sourceId: 'src-local',
          sourceType: MediaSourceType.local,
          title: 'Spider-Man: Into the Spider-Verse!',
          year: 2018,
          localFilePath: '/m/spidey.mkv',
        ),
        _movie(
          id: 'b',
          sourceId: 'src-s3',
          sourceType: MediaSourceType.rawS3,
          title: 'spider man into the spider verse',
          year: 2018,
          storageKey: 'movies/spidey.mkv',
        ),
      ];
      final merged = mergeDuplicateCatalogItems(items);
      expect(merged, hasLength(1));
      expect(merged.single.variants, hasLength(2));
    });
  });

  group('mergeDuplicateCatalogItems: duplicate episode files', () {
    test('collapses duplicate copies of one episode within one storage', () {
      final series = _series(
        id: 's-1',
        sourceId: 'src-s3',
        sourceType: MediaSourceType.rawS3,
        tmdbId: 1399,
        episodes: <EpisodeItem>[
          _episode(
            id: 'e-1a',
            season: 1,
            episode: 1,
            fileName: 'The.Show.S01E01.1080p.mkv',
            storageKey: 'shows/s01e01.1080p.mkv',
          ),
          _episode(
            id: 'e-1b',
            season: 1,
            episode: 1,
            fileName: 'The.Show.S01E01.2160p.mkv',
            storageKey: 'shows/s01e01.2160p.mkv',
          ),
        ],
      );

      final merged = mergeDuplicateCatalogItems(<MediaItem>[series]);
      expect(merged, hasLength(1));

      final episodes = merged.single.episodes;
      expect(episodes, hasLength(1));
      expect(episodes.single.variants, hasLength(2));
      expect(
        episodes.single.variants.map((v) => v.fileName).toSet(),
        <String>{
          'The.Show.S01E01.1080p.mkv',
          'The.Show.S01E01.2160p.mkv',
        },
      );
    });

    test('merges episode lists across sources by (season, episode)', () {
      final items = <MediaItem>[
        _series(
          id: 's-local',
          sourceId: 'src-local',
          sourceType: MediaSourceType.local,
          tmdbId: 1399,
          episodes: <EpisodeItem>[
            _episode(
              id: 'l-1',
              season: 1,
              episode: 1,
              localFilePath: '/tv/s01e01.mkv',
            ),
          ],
        ),
        _series(
          id: 's-server',
          sourceId: 'src-server',
          sourceType: MediaSourceType.medeaServer,
          tmdbId: 1399,
          episodes: <EpisodeItem>[
            _episode(
              id: 'sr-1',
              season: 1,
              episode: 1,
              storageKey: 'tv/s01e01.mkv',
            ),
            _episode(
              id: 'sr-2',
              season: 1,
              episode: 2,
              storageKey: 'tv/s01e02.mkv',
            ),
          ],
        ),
        _series(
          id: 's-s3',
          sourceId: 'src-s3',
          sourceType: MediaSourceType.rawS3,
          tmdbId: 1399,
          episodes: <EpisodeItem>[
            _episode(
              id: 's3-1',
              season: 1,
              episode: 1,
              storageKey: 'tv/s01e01.mkv',
            ),
          ],
        ),
      ];

      final merged = mergeDuplicateCatalogItems(items);
      expect(merged, hasLength(1));

      final episodes = merged.single.episodes;
      expect(episodes, hasLength(2));

      final ep1 = episodes.firstWhere((e) => e.episodeNumber == 1);
      expect(ep1.variants, hasLength(3));
      expect(ep1.primaryVariant.sourceType, MediaSourceType.local);

      final ep2 = episodes.firstWhere((e) => e.episodeNumber == 2);
      expect(ep2.variants, hasLength(1));
    });

    test('prioritizes best available episode metadata when merging', () {
      final items = <MediaItem>[
        _series(
          id: 's-a',
          sourceId: 'src-local',
          sourceType: MediaSourceType.local,
          tmdbId: 1,
          episodes: <EpisodeItem>[
            _episode(id: 'a1', season: 1, episode: 1, overview: 'Short.'),
          ],
        ),
        _series(
          id: 's-b',
          sourceId: 'src-server',
          sourceType: MediaSourceType.medeaServer,
          tmdbId: 1,
          episodes: <EpisodeItem>[
            _episode(
              id: 'b1',
              season: 1,
              episode: 1,
              overview: 'A much longer and richer overview of the episode.',
            ).copyWith(
              airDate: '2020-01-05',
              stillUrl: 'https://img/e1.jpg',
              runtimeMin: 52,
            ),
          ],
        ),
      ];
      final merged = mergeDuplicateCatalogItems(items);
      final ep = merged.single.episodes.single;
      expect(ep.overview, contains('richer overview'));
      expect(ep.airDate, '2020-01-05');
      expect(ep.stillUrl, 'https://img/e1.jpg');
      expect(ep.runtimeMin, 52);
    });
  });

  // ---------------------------------------------------------------------------
  // Task 2: Cross-source subtitle & audio track aggregation
  // ---------------------------------------------------------------------------
  group('cross-source subtitle & audio aggregation', () {
    MediaItem mergedMovie() {
      final items = <MediaItem>[
        _movie(
          id: 'm-local',
          sourceId: 'src-local',
          sourceType: MediaSourceType.local,
          tmdbId: 1,
          localFilePath: '/m/br.mkv',
          subtitles: <SubtitleTrack>[
            _sub(id: 'en', lang: 'en', localPath: '/m/br.en.srt'),
          ],
          audioTracks: <AudioTrack>[
            _audio(id: 'ja', lang: 'ja', localPath: '/m/br.ja.mka'),
          ],
        ),
        _movie(
          id: 'm-server',
          sourceId: 'src-server',
          sourceType: MediaSourceType.medeaServer,
          tmdbId: 1,
          storageKey: 'movies/br.mkv',
          storageId: 'node-1',
          subtitles: <SubtitleTrack>[
            _sub(id: 'es', lang: 'es', storageKey: 'subs/br.es.srt'),
          ],
          audioTracks: <AudioTrack>[
            _audio(id: 'en', lang: 'en', storageKey: 'audio/br.en.mka'),
          ],
        ),
        _movie(
          id: 'm-s3',
          sourceId: 'src-s3',
          sourceType: MediaSourceType.rawS3,
          tmdbId: 1,
          storageKey: 'movies/br.mkv',
          subtitles: <SubtitleTrack>[
            _sub(id: 'fr', lang: 'fr', storageKey: 'subs/br.fr.srt'),
            // Exact duplicate of the same track: must be de-duplicated.
            _sub(id: 'fr', lang: 'fr', storageKey: 'subs/br.fr.srt'),
          ],
        ),
      ];
      return mergeDuplicateCatalogItems(items).single;
    }

    test('aggregates all subtitle tracks tagged with their source', () {
      final movie = mergedMovie();
      final tracks = movie.allSubtitleTracks;
      expect(tracks, hasLength(3));

      final byLang = <String, SubtitleTrack>{
        for (final track in tracks) track.lang: track,
      };
      expect(byLang['en']!.sourceId, 'src-local');
      expect(byLang['en']!.sourceType, MediaSourceType.local);
      expect(byLang['en']!.sourceLabel, 'Local');
      expect(byLang['en']!.localPath, '/m/br.en.srt');

      expect(byLang['es']!.sourceId, 'src-server');
      expect(byLang['es']!.sourceLabel, 'OCI Server');
      expect(byLang['es']!.storageKey, 'subs/br.es.srt');
      expect(byLang['es']!.storageId, 'node-1');

      expect(byLang['fr']!.sourceId, 'src-s3');
      expect(byLang['fr']!.sourceLabel, 'Garage S3');
    });

    test('aggregates all external audio tracks tagged with their source', () {
      final movie = mergedMovie();
      final tracks = movie.allAudioTracks;
      expect(tracks, hasLength(2));

      final byLang = <String, AudioTrack>{
        for (final track in tracks) track.lang: track,
      };
      expect(byLang['ja']!.sourceId, 'src-local');
      expect(byLang['ja']!.sourceType, MediaSourceType.local);
      expect(byLang['en']!.sourceId, 'src-server');
      expect(byLang['en']!.sourceLabel, 'OCI Server');
    });
  });

  // ---------------------------------------------------------------------------
  // Task 4: Client profile source filtering
  // ---------------------------------------------------------------------------
  group('filterItemsForProfile', () {
    List<MediaItem> mergedCatalog() {
      return mergeDuplicateCatalogItems(<MediaItem>[
        _movie(
          id: 'm-local',
          sourceId: 'src-local',
          sourceType: MediaSourceType.local,
          tmdbId: 1,
          localFilePath: '/m/movie.mkv',
        ),
        _movie(
          id: 'm-server',
          sourceId: 'src-server',
          sourceType: MediaSourceType.medeaServer,
          tmdbId: 1,
          storageKey: 'movies/movie.mkv',
        ),
        _series(
          id: 's-local',
          sourceId: 'src-local',
          sourceType: MediaSourceType.local,
          tmdbId: 2,
          episodes: <EpisodeItem>[
            _episode(id: 'l-1', season: 1, episode: 1, localFilePath: '/t/e1.mkv'),
          ],
        ),
        _series(
          id: 's-server',
          sourceId: 'src-server',
          sourceType: MediaSourceType.medeaServer,
          tmdbId: 2,
          episodes: <EpisodeItem>[
            _episode(id: 'sr-1', season: 1, episode: 1, storageKey: 't/e1.mkv'),
            _episode(id: 'sr-2', season: 1, episode: 2, storageKey: 't/e2.mkv'),
          ],
        ),
      ]);
    }

    test('null or empty allowed sources returns everything untouched', () {
      final catalog = mergedCatalog();
      expect(filterItemsForProfile(catalog, null), same(catalog));
      expect(filterItemsForProfile(catalog, const <String>[]), same(catalog));
    });

    test('explicit subset hides items and rebases to allowed variants', () {
      final catalog = mergedCatalog();
      final onlyLocal = filterItemsForProfile(catalog, <String>['src-local']);
      expect(onlyLocal, hasLength(2));

      final movie = onlyLocal.firstWhere((item) => item.isMovie);
      expect(movie.variants.map((v) => v.sourceId).toSet(), <String>{'src-local'});
      expect(movie.sourceType, MediaSourceType.local);

      final series = onlyLocal.firstWhere((item) => !item.isMovie);
      // Episode 2 exists only on the server, so it is hidden.
      expect(series.episodes, hasLength(1));
      expect(series.episodes.single.episodeNumber, 1);
    });

    test('profile with only server access hides local-only titles', () {
      final catalog = mergedCatalog();
      final onlyServer = filterItemsForProfile(catalog, <String>['src-server']);
      for (final item in onlyServer) {
        for (final variant in item.variants) {
          expect(variant.sourceId, 'src-server');
        }
      }
      final series = onlyServer.firstWhere((item) => !item.isMovie);
      expect(series.episodes, hasLength(2));
    });

    test('profile pointing at an unknown source yields an empty catalog', () {
      final catalog = mergedCatalog();
      expect(
        filterItemsForProfile(catalog, <String>['src-missing']),
        isEmpty,
      );
    });
  });

  // ---------------------------------------------------------------------------
  // Task 4: Raw S3 per-device LWW sync + Profile A/B isolation
  // ---------------------------------------------------------------------------
  group('Raw S3 per-device progress sync', () {
    late Directory root;
    late _MemoryS3 backend;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('medea_phase8_sync_');
      backend = _MemoryS3();
    });

    tearDown(() async {
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
    });

    CatalogRepository repository({
      required String dirName,
      required String profileId,
      required String deviceId,
    }) {
      return CatalogRepository(
        s3: _s3Client(backend),
        cacheDirectory: Directory('${root.path}/$dirName'),
        deviceId: deviceId,
        profileId: profileId,
      );
    }

    test('two devices merge with Last-Write-Wins semantics', () async {
      final deviceA = repository(
        dirName: 'deviceA',
        profileId: 'profile-1',
        deviceId: 'dev-A',
      );
      final deviceB = repository(
        dirName: 'deviceB',
        profileId: 'profile-1',
        deviceId: 'dev-B',
      );

      // Device A: newer position for item-1.
      await deviceA.saveProgress(_storeOf(<WatchProgress>[
        _progress(
          itemId: 'item-1',
          positionSec: 500,
          updatedAt: '2026-02-01T00:00:00.000Z',
        ),
      ]));

      // Device B: stale item-1 plus a fresh item-2.
      await deviceB.saveProgress(_storeOf(<WatchProgress>[
        _progress(
          itemId: 'item-1',
          positionSec: 100,
          updatedAt: '2026-01-01T00:00:00.000Z',
        ),
        _progress(
          itemId: 'item-2',
          positionSec: 42,
          updatedAt: '2026-02-05T00:00:00.000Z',
        ),
      ]));

      // Both device files exist under the same profile prefix.
      expect(
        backend.objects.containsKey('meta/users/profile-1/devices/dev-A.json'),
        isTrue,
      );
      expect(
        backend.objects.containsKey('meta/users/profile-1/devices/dev-B.json'),
        isTrue,
      );

      final merged = await deviceA.loadProgress();
      expect(merged.entries['item-1']!.positionSec, 500); // newer wins
      expect(merged.entries['item-2']!.positionSec, 42); // fresh item kept
    });

    test('Profile A and Profile B progress stays isolated', () async {
      final profileA = repository(
        dirName: 'profileA',
        profileId: 'A',
        deviceId: 'dev-1',
      );
      final profileB = repository(
        dirName: 'profileB',
        profileId: 'B',
        deviceId: 'dev-1',
      );

      await profileA.saveProgress(_storeOf(<WatchProgress>[
        _progress(
          itemId: 'shared',
          positionSec: 700,
          updatedAt: '2026-03-01T00:00:00.000Z',
        ),
      ]));
      await profileB.saveProgress(_storeOf(<WatchProgress>[
        _progress(
          itemId: 'shared',
          positionSec: 30,
          updatedAt: '2026-03-02T00:00:00.000Z',
        ),
        _progress(
          itemId: 'b-only',
          positionSec: 5,
          updatedAt: '2026-03-02T00:00:00.000Z',
        ),
      ]));

      // Device files live under separate per-profile prefixes.
      expect(
        backend.objects.containsKey('meta/users/A/devices/dev-1.json'),
        isTrue,
      );
      expect(
        backend.objects.containsKey('meta/users/B/devices/dev-1.json'),
        isTrue,
      );

      final loadA = await profileA.loadProgress();
      final loadB = await profileB.loadProgress();

      // Profile A keeps its own position and never sees Profile B's entries.
      expect(loadA.entries['shared']!.positionSec, 700);
      expect(loadA.entries.containsKey('b-only'), isFalse);

      // Profile B keeps its newer position plus its own extra item.
      expect(loadB.entries['shared']!.positionSec, 30);
      expect(loadB.entries['b-only']!.positionSec, 5);
      expect(loadB.entries, hasLength(2));
    });

    test('local progress cache is isolated per profile id', () async {
      final profileA = repository(
        dirName: 'cache-same',
        profileId: 'A',
        deviceId: 'dev-1',
      );
      final profileB = repository(
        dirName: 'cache-same',
        profileId: 'B',
        deviceId: 'dev-1',
      );

      // Pure local caches (no remote backend) for the same device directory.
      final localA = CatalogRepository(
        cacheDirectory: Directory('${root.path}/cache-local'),
        profileId: 'A',
      );
      final localB = CatalogRepository(
        cacheDirectory: Directory('${root.path}/cache-local'),
        profileId: 'B',
      );

      await localA.saveProgress(_storeOf(<WatchProgress>[
        _progress(
          itemId: 'a-item',
          positionSec: 10,
          updatedAt: '2026-01-01T00:00:00.000Z',
        ),
      ]));
      await localB.saveProgress(_storeOf(<WatchProgress>[
        _progress(
          itemId: 'b-item',
          positionSec: 20,
          updatedAt: '2026-01-01T00:00:00.000Z',
        ),
      ]));

      final fromA = await localA.loadProgress();
      final fromB = await localB.loadProgress();
      expect(fromA.entries.keys, <String>['a-item']);
      expect(fromB.entries.keys, <String>['b-item']);

      // Sanity: profile-scoped cache files exist.
      final files = Directory('${root.path}/cache-local')
          .listSync()
          .map((entity) => entity.uri.pathSegments.last)
          .toSet();
      expect(files, containsAll(<String>['progress_A.json', 'progress_B.json']));

      // Keep the unused remote repositories alive so lints stay happy.
      expect(profileA.profileId, 'A');
      expect(profileB.profileId, 'B');
    });

    test('progress JSON round-trips with per-profile device keys', () {
      final key = deviceProgressKey('profile-x', 'device-y');
      expect(key, 'meta/users/profile-x/devices/device-y.json');

      final store = _storeOf(<WatchProgress>[
        _progress(
          itemId: 'x',
          positionSec: 5,
          updatedAt: '2026-01-01T00:00:00.000Z',
        ),
      ]);
      final decoded = Map<String, dynamic>.from(
        jsonDecode(jsonEncode(store.toJson())) as Map,
      );
      final roundTripped = ProgressStore.fromJson(decoded);
      expect(roundTripped.entries['x']!.positionSec, 5);
    });
  });

  // ---------------------------------------------------------------------------
  // ClientProfile model
  // ---------------------------------------------------------------------------
  group('ClientProfile', () {
    test('source visibility and PIN helpers', () {
      const allSources = ClientProfile(
        id: 'p1',
        name: 'All',
        createdAt: '2026-01-01T00:00:00.000Z',
      );
      expect(allSources.allowsAllSources, isTrue);
      expect(allSources.sourceFilter, isNull);
      expect(allSources.allowsSource('anything'), isTrue);

      final scoped = ClientProfile(
        id: 'p2',
        name: 'Scoped',
        pinHash: hashPin('1234'),
        allowedSourceIds: <String>['src-local', 'src-s3'],
        createdAt: '2026-01-01T00:00:00.000Z',
      );
      expect(scoped.allowsAllSources, isFalse);
      expect(scoped.sourceFilter, <String>['src-local', 'src-s3']);
      expect(scoped.allowsSource('src-local'), isTrue);
      expect(scoped.allowsSource('src-server'), isFalse);
      expect(scoped.hasPin, isTrue);
      expect(verifyClientPin(scoped, '1234'), isTrue);
      expect(verifyClientPin(scoped, '0000'), isFalse);

      final store = ClientProfileStore.empty()
          .withProfile(allSources)
          .withProfile(scoped);
      expect(store.byId('p2')!.name, 'Scoped');
      final removed = store.withoutProfile('p1');
      expect(removed.byId('p1'), isNull);
      expect(removed.profiles, hasLength(1));

      final restored =
          ClientProfileStore.fromJson(store.toJson());
      expect(restored.profiles, hasLength(2));
      expect(restored.byId('p2')!.allowedSourceIds, <String>['src-local', 'src-s3']);
    });
  });
}
