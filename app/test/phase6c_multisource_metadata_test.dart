import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:medea/core/catalog/catalog_models.dart';
import 'package:medea/core/config/s3_config.dart';
import 'package:medea/core/sources/catalog_aggregator.dart';
import 'package:medea/core/sources/local_media_source.dart';
import 'package:medea/core/sources/local_override_store.dart';
import 'package:medea/core/sources/secure_key_value_store.dart';
import 'package:medea/core/sources/source_models.dart';
import 'package:medea/core/sources/source_registry.dart';
import 'package:medea/features/setup/setup_screen.dart';

/// A minimal movie item usable wherever a [MediaItem] is needed.
MediaItem _item(String id, {String libraryId = 'movies'}) {
  return MediaItem(
    id: id,
    libraryId: libraryId,
    type: 'movie',
    title: 'Title $id',
    originalTitle: null,
    overview: '',
    year: 2020,
    rating: 7.0,
    genres: const <String>[],
    tmdbId: null,
    anilistId: null,
    posterKey: null,
    backdropKey: null,
    storageKey: null,
    fileName: null,
    sizeBytes: null,
    subtitles: const <SubtitleTrack>[],
    episodes: const <EpisodeItem>[],
    addedAt: '2026-01-01T00:00:00Z',
  );
}

/// A valid raw S3 source used across the aggregation tests.
RawS3Source _rawS3(String id, String label) {
  return RawS3Source(
    id: id,
    label: label,
    s3Config: S3Config(
      endpoint: 'https://s3.example.com',
      bucket: 'bucket-$id',
      region: 'garage',
      accessKeyId: 'AKIA',
      secretAccessKey: 'secret',
    ),
  );
}

void main() {
  // ---------------------------------------------------------------------------
  // (a) Registry persistence + migration from legacy single configs.
  // ---------------------------------------------------------------------------
  group('SourceRegistryRepository migration', () {
    test('migrates legacy S3, server, and local folders on first load', () async {
      final directory = await Directory.systemTemp.createTemp('medea_6c_a_');
      addTearDown(() => directory.delete(recursive: true));

      final store = InMemorySecureKeyValueStore();
      final legacyS3 = S3Config(
        endpoint: 'https://s3.example.com',
        bucket: 'movies',
        region: 'garage',
        accessKeyId: 'AKIA',
        secretAccessKey: 'secret',
      );
      await store.write(
        SourceRegistryRepository.legacyS3Key,
        jsonEncode(legacyS3.toJson()),
      );
      await store.write(
        SourceRegistryRepository.legacyServerKey,
        jsonEncode(<String, dynamic>{
          'serverUrl': 'https://hub.example.com',
          'username': 'alice',
          'role': 'admin',
          'token': 'tok',
          'userId': 'u1',
        }),
      );
      await File('${directory.path}/prefs.json').writeAsString(
        jsonEncode(<String, dynamic>{
          'deviceId': 'device-1',
          'localDirectories': <String>['/media/movies', '/media/shows'],
        }),
      );

      final repository = SourceRegistryRepository(
        store: store,
        directory: directory,
      );
      final registry = await repository.load();

      expect(registry.rawS3Sources, hasLength(1));
      expect(registry.rawS3Sources.single.id, 'raws3-legacy');
      expect(registry.serverSources, hasLength(1));
      expect(registry.serverSources.single.id, 'server-legacy');
      expect(registry.serverSources.single.role, 'admin');
      expect(registry.localSources, hasLength(2));
      expect(
        registry.localSources.map((source) => source.id).toList(),
        <String>['local-legacy-0', 'local-legacy-1'],
      );
      expect(registry.localSources.first.label, 'movies');
      expect(registry.localSources.last.directoryPath, '/media/shows');
      expect(registry.entries, hasLength(4));

      // The migration result is persisted, so a fresh repository must not
      // re-run migration even if the legacy prefs change afterwards.
      await File('${directory.path}/prefs.json').writeAsString(
        jsonEncode(<String, dynamic>{
          'deviceId': 'device-1',
          'localDirectories': <String>[
            '/media/movies',
            '/media/shows',
            '/media/new',
          ],
        }),
      );

      final secondRepo = SourceRegistryRepository(
        store: store,
        directory: directory,
      );
      final second = await secondRepo.load();

      expect(second.localSources, hasLength(2));
      expect(second.entries, hasLength(4));
      expect(
        store.values.containsKey(SourceRegistryRepository.registryKey),
        isTrue,
      );
    });

    test('persists and reloads a hand-built registry round-trip', () async {
      final directory = await Directory.systemTemp.createTemp('medea_6c_a2_');
      addTearDown(() => directory.delete(recursive: true));

      final store = InMemorySecureKeyValueStore();
      final repository = SourceRegistryRepository(
        store: store,
        directory: directory,
      );

      final registry = SourceRegistry(
        entries: <MediaSourceEntry>[
          _rawS3('s3-1', 'Primary Bucket'),
          const LocalFolderSource(
            id: 'local-1',
            label: 'Movies',
            directoryPath: '/movies',
          ),
        ],
      );
      await repository.save(registry);

      final reloaded = await SourceRegistryRepository(
        store: store,
        directory: directory,
      ).load();

      expect(reloaded.rawS3Sources.single.label, 'Primary Bucket');
      expect(reloaded.localSources.single.directoryPath, '/movies');
      expect(File('${directory.path}/sources.json').existsSync(), isTrue);
    });
  });

  // ---------------------------------------------------------------------------
  // (b) Concurrent, per-source-tolerant catalog aggregation with sourceId.
  // ---------------------------------------------------------------------------
  group('aggregateSourceCatalogs', () {
    test('merges items from every source and tags each with its sourceId',
        () async {
      final s3 = _rawS3('s3-1', 'Bucket');
      const local = LocalFolderSource(
        id: 'local-1',
        label: 'Movies',
        directoryPath: '/movies',
      );

      final result = await aggregateSourceCatalogs(
        sources: <MediaSourceEntry>[s3, local],
        load: (source) async {
          if (source.id == 's3-1') {
            return <MediaItem>[_item('s3-item-1'), _item('s3-item-2')];
          }
          return <MediaItem>[_item('local-item-1')];
        },
      );

      expect(result.items, hasLength(3));
      expect(result.failedSourceIds, isEmpty);
      final byId = <String, MediaItem>{
        for (final item in result.items) item.id: item,
      };
      expect(byId['s3-item-1']!.sourceId, 's3-1');
      expect(byId['s3-item-2']!.sourceId, 's3-1');
      expect(byId['local-item-1']!.sourceId, 'local-1');
    });

    test('tolerates one failing source without blocking the rest', () async {
      final good = _rawS3('s3-good', 'Good');
      final bad = _rawS3('s3-bad', 'Bad');

      final result = await aggregateSourceCatalogs(
        sources: <MediaSourceEntry>[good, bad],
        load: (source) async {
          if (source.id == 's3-bad') {
            throw StateError('unreachable bucket');
          }
          return <MediaItem>[_item('good-item')];
        },
      );

      expect(result.items, hasLength(1));
      expect(result.items.single.sourceId, 's3-good');
      expect(result.failedSourceIds, contains('s3-bad'));
      expect(result.hasFailures, isTrue);
    });

    test('starts every loader before awaiting any of them (concurrency)',
        () async {
      final first = _rawS3('s3-a', 'A');
      final second = _rawS3('s3-b', 'B');
      final firstCompleter = Completer<List<MediaItem>>();
      final secondCompleter = Completer<List<MediaItem>>();

      var started = 0;
      final future = aggregateSourceCatalogs(
        sources: <MediaSourceEntry>[first, second],
        load: (source) {
          started++;
          return source.id == 's3-a'
              ? firstCompleter.future
              : secondCompleter.future;
        },
      );

      // Give the event loop a chance to run up to the first await.
      await Future<void>.delayed(Duration.zero);

      expect(started, 2);
      expect(firstCompleter.isCompleted, isFalse);
      expect(secondCompleter.isCompleted, isFalse);

      firstCompleter.complete(<MediaItem>[_item('a1')]);
      secondCompleter.complete(<MediaItem>[_item('b1')]);

      final result = await future;
      expect(result.items.map((item) => item.sourceId).toList(),
          <String?>['s3-a', 's3-b']);
    });
  });

  // ---------------------------------------------------------------------------
  // (c) Local metadata overrides: persistence + merge during a scan.
  // ---------------------------------------------------------------------------
  group('LocalOverrideStore', () {
    test('saveOverride persists and reload reads it from disk', () async {
      final directory = await Directory.systemTemp.createTemp('medea_6c_c_');
      addTearDown(() => directory.delete(recursive: true));

      final store = LocalOverrideStore(directory: directory);
      final edited = _item('item-1').copyWith(
        title: 'Edited Title',
        year: 2001,
        genres: const <String>['Action', 'Sci-Fi'],
        overview: 'Edited overview',
      );
      await store.saveOverride(edited);

      final loaded = await LocalOverrideStore(directory: directory).load();
      expect(loaded.containsKey('item-1'), isTrue);
      expect(loaded['item-1']!.title, 'Edited Title');
      expect(loaded['item-1']!.year, 2001);
      expect(loaded['item-1']!.genres, <String>['Action', 'Sci-Fi']);
    });

    test('scan merges stored overrides over the live local scan', () async {
      final directory = await Directory.systemTemp.createTemp('medea_6c_c2_');
      addTearDown(() => directory.delete(recursive: true));

      final video = File('${directory.path}/Sample Movie.mp4');
      await video.writeAsBytes(<int>[0, 1, 2, 3, 4]);

      final scanner = LocalMediaSource(
        config: LocalSourceConfig(directories: <String>[directory.path]),
        sourceId: 'local-x',
      );

      final scanned = await scanner.scan();
      expect(scanned, hasLength(1));
      final base = scanned.single;
      expect(base.sourceType, MediaSourceType.local);
      expect(base.sourceId, 'local-x');
      expect(base.localFilePath, isNotNull);

      final edited = base.copyWith(
        title: 'Edited Title',
        year: 2001,
        overview: 'Edited overview',
        genres: const <String>['Drama'],
      );

      final merged = await scanner.scan(
        overrides: <String, MediaItem>{base.id: edited},
      );
      expect(merged, hasLength(1));
      final result = merged.single;
      expect(result.title, 'Edited Title');
      expect(result.year, 2001);
      expect(result.overview, 'Edited overview');
      expect(result.genres, <String>['Drama']);
      // File-system fields stay anchored to the real scan.
      expect(result.sourceId, 'local-x');
      expect(result.localFilePath, base.localFilePath);
    });
  });

  // ---------------------------------------------------------------------------
  // (d) Settings screen "+ Add Source" flow with existing sources present.
  // ---------------------------------------------------------------------------
  group('SetupScreen settings', () {
    testWidgets('shows + Add Source and opens the Medea Server form',
        (tester) async {
      // Use synchronous file IO: widget tests run in a fake-async zone where
      // awaited dart:io futures never complete.
      final directory = Directory.systemTemp.createTempSync('medea_6c_d_');
      addTearDown(() => directory.deleteSync(recursive: true));

      final store = InMemorySecureKeyValueStore();
      final registryRepository = SourceRegistryRepository(
        store: store,
        directory: directory,
      );

      final registry = SourceRegistry(
        entries: <MediaSourceEntry>[
          _rawS3('s3-1', 'Test Bucket'),
          const LocalFolderSource(
            id: 'local-1',
            label: 'Movies',
            directoryPath: '/media/movies',
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: SetupScreen(
            registry: registry,
            registryRepository: registryRepository,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Existing sources are listed as cards (labels may also surface in the
      // account/profile rows, so assert presence rather than exact counts).
      expect(find.text('Test Bucket'), findsWidgets);
      expect(find.text('Movies'), findsWidgets);
      // The add-source choices are hidden until the sheet opens.
      expect(find.text('Medea Server'), findsNothing);

      final addButton = find.text('+ Add Source');
      expect(addButton, findsOneWidget);
      await tester.ensureVisible(addButton);
      await tester.tap(addButton);
      await tester.pumpAndSettle();

      expect(find.text('Medea Server'), findsOneWidget);
      expect(find.text('Raw S3 Bucket'), findsOneWidget);
      expect(find.text('Local Folder'), findsOneWidget);

      await tester.tap(find.text('Medea Server'));
      await tester.pumpAndSettle();

      expect(find.text('Server URL'), findsOneWidget);
      expect(find.text('Username'), findsOneWidget);
    });
  });
}
