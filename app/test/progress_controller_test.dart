import 'package:flutter_test/flutter_test.dart';
import 'package:medea/core/catalog/catalog_models.dart';
import 'package:medea/core/catalog/catalog_repository.dart';
import 'package:medea/core/catalog/progress_controller.dart';
import 'package:medea/core/config/s3_config.dart';
import 'package:medea/core/s3/s3_client.dart';

/// [CatalogRepository] test double that never touches the network.
class _FakeCatalogRepository extends CatalogRepository {
  _FakeCatalogRepository()
    : super(
        s3: S3Client(
          config: S3Config(
            endpoint: 'http://localhost',
            bucket: 'test',
            accessKeyId: 'test-key',
            secretAccessKey: 'test-secret',
          ),
        ),
      );

  ProgressStore initial = ProgressStore.empty();
  int saveCount = 0;
  ProgressStore? lastSaved;

  @override
  Future<ProgressStore> loadProgress() async => initial;

  @override
  Future<void> saveProgress(ProgressStore store) async {
    saveCount += 1;
    lastSaved = store;
  }
}

WatchProgress _progress({
  required String itemId,
  required int positionSec,
  required int durationSec,
  bool completed = false,
}) {
  return WatchProgress(
    itemId: itemId,
    positionSec: positionSec,
    durationSec: durationSec,
    completed: completed,
    updatedAt: '2026-01-01T00:00:00.000Z',
  );
}

void main() {
  group('resumePositionFor thresholds', () {
    late _FakeCatalogRepository repository;
    late ProgressController controller;

    setUp(() async {
      repository = _FakeCatalogRepository();
      repository.initial = ProgressStore(
        entries: <String, WatchProgress>{
          'below-threshold': _progress(
            itemId: 'below-threshold',
            positionSec: 5,
            durationSec: 1000,
          ),
          'mid': _progress(itemId: 'mid', positionSec: 100, durationSec: 1000),
          'near-end': _progress(
            itemId: 'near-end',
            positionSec: 980,
            durationSec: 1000,
          ),
          'completed-flag': _progress(
            itemId: 'completed-flag',
            positionSec: 300,
            durationSec: 1000,
            completed: true,
          ),
          'short-last-30s': _progress(
            itemId: 'short-last-30s',
            positionSec: 25,
            durationSec: 50,
          ),
          'short-ok': _progress(
            itemId: 'short-ok',
            positionSec: 15,
            durationSec: 50,
          ),
        },
      );
      controller = ProgressController(repository: repository);
      await controller.load();
    });

    tearDown(() => controller.dispose());

    test('unknown item has no resume position', () {
      expect(controller.resumePositionFor('missing'), isNull);
    });

    test('position under 10s returns null', () {
      expect(controller.resumePositionFor('below-threshold'), isNull);
    });

    test('mid-video returns the saved duration', () {
      expect(controller.resumePositionFor('mid'), const Duration(seconds: 100));
    });

    test('last 30 seconds returns null', () {
      expect(controller.resumePositionFor('near-end'), isNull);
      expect(controller.resumePositionFor('short-last-30s'), isNull);
    });

    test('completed record returns null', () {
      expect(controller.resumePositionFor('completed-flag'), isNull);
    });

    test('short but resumable video returns duration', () {
      expect(
        controller.resumePositionFor('short-ok'),
        const Duration(seconds: 15),
      );
    });
  });

  group('completion detection', () {
    test('>= 90% marks the item completed and clears resume', () async {
      final repository = _FakeCatalogRepository();
      final controller = ProgressController(repository: repository);

      await controller.updateProgress(
        itemId: 'movie',
        positionSec: 900,
        durationSec: 1000,
        forceSync: true,
      );
      final progress = controller.progressFor('movie');
      expect(progress, isNotNull);
      expect(progress!.completed, isTrue);
      expect(controller.resumePositionFor('movie'), isNull);

      await controller.updateProgress(
        itemId: 'other',
        positionSec: 890,
        durationSec: 1000,
        forceSync: true,
      );
      expect(controller.progressFor('other')!.completed, isFalse);

      controller.dispose();
    });

    test('non-positive duration is ignored', () async {
      final repository = _FakeCatalogRepository();
      final controller = ProgressController(repository: repository);

      await controller.updateProgress(
        itemId: 'bad',
        positionSec: 10,
        durationSec: 0,
      );
      expect(controller.progressFor('bad'), isNull);

      controller.dispose();
    });
  });

  group('remote write throttling', () {
    test('writes at most once per 15s unless forced', () async {
      final repository = _FakeCatalogRepository();
      var now = DateTime.utc(2026, 1, 1, 12, 0, 0);
      final controller = ProgressController(
        repository: repository,
        clock: () => now,
      );

      // First write is immediate (no previous sync timestamp).
      await controller.updateProgress(
        itemId: 'ep',
        positionSec: 10,
        durationSec: 1000,
      );
      expect(repository.saveCount, 1);

      // +5s: still inside the 15s window, no write.
      now = now.add(const Duration(seconds: 5));
      await controller.updateProgress(
        itemId: 'ep',
        positionSec: 15,
        durationSec: 1000,
      );
      expect(repository.saveCount, 1);

      // +11s (16s total): window elapsed, write again.
      now = now.add(const Duration(seconds: 11));
      await controller.updateProgress(
        itemId: 'ep',
        positionSec: 16,
        durationSec: 1000,
      );
      expect(repository.saveCount, 2);

      // forceSync bypasses the throttle.
      await controller.updateProgress(
        itemId: 'ep',
        positionSec: 17,
        durationSec: 1000,
        forceSync: true,
      );
      expect(repository.saveCount, 3);

      controller.dispose();
    });

    test('in-memory progress updates without a remote write', () async {
      final repository = _FakeCatalogRepository();
      final controller = ProgressController(
        repository: repository,
        clock: () => DateTime.utc(2026, 1, 1, 12, 0, 0),
      );

      await controller.updateProgress(
        itemId: 'ep',
        positionSec: 10,
        durationSec: 1000,
      );
      await controller.updateProgress(
        itemId: 'ep',
        positionSec: 12,
        durationSec: 1000,
      );

      // Position is always kept in memory even when the write is throttled.
      expect(controller.progressFor('ep')!.positionSec, 12);
      expect(repository.saveCount, 1);

      controller.dispose();
    });
  });
}
