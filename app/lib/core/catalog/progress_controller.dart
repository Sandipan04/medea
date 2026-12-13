import 'package:flutter/foundation.dart';

import 'catalog_models.dart';
import 'catalog_repository.dart';

/// In-memory watch-progress state with throttled remote persistence.
///
/// This is a thin [ChangeNotifier] over [CatalogRepository] so that UI code can
/// observe progress without knowing about S3. Remote writes are coalesced: at
/// most one `meta/progress.json` write happens every [syncInterval], unless the
/// caller forces a flush (used on pause and on player exit).
class ProgressController extends ChangeNotifier {
  ProgressController({
    required this.repository,
    this.syncInterval = const Duration(seconds: 15),
    DateTime Function()? clock,
    String? profileId,
    String? deviceId,
    this.fetchRemote,
    this.pushRemote,
  }) : _clock = clock ?? DateTime.now {
    _profileId = (profileId == null || profileId.isEmpty) ? null : profileId;
    _deviceId = deviceId ?? '';
    _applyToRepository();
  }

  final CatalogRepository repository;
  final Duration syncInterval;
  final DateTime Function() _clock;

  /// Optional pull from a Medea Hub Server (`GET /api/progress`).
  final Future<ProgressStore> Function()? fetchRemote;

  /// Optional push to a Medea Hub Server (`POST /api/progress`).
  final Future<void> Function(WatchProgress progress)? pushRemote;

  String? _profileId;
  String _deviceId = '';

  /// The active profile, or `null` for local-only / legacy progress.
  String? get profileId => _profileId;

  /// The stable per-install device identifier used for per-device progress.
  String get deviceId => _deviceId;

  ProgressStore _store = ProgressStore.empty();
  DateTime? _lastSyncAt;
  bool _writing = false;
  bool _disposed = false;

  /// Current in-memory progress store.
  ProgressStore get store => _store;

  /// The saved progress for [itemId], or `null` when nothing is recorded.
  WatchProgress? progressFor(String itemId) => _store.entries[itemId];

  /// Where playback should resume for [itemId], or `null` when it should start
  /// from the beginning.
  ///
  /// A resume position is only offered when a record exists, is not completed,
  /// is at least 10 seconds in, and is more than 30 seconds from the end.
  Duration? resumePositionFor(String itemId) {
    final progress = _store.entries[itemId];
    if (progress == null) {
      return null;
    }
    if (progress.completed) {
      return null;
    }
    if (progress.positionSec < 10) {
      return null;
    }
    if (progress.durationSec - progress.positionSec <= 30) {
      return null;
    }
    return Duration(seconds: progress.positionSec);
  }

  /// Switches the active profile (and optional device id) and notifies listeners
  /// so the caller can reload progress for the new profile.
  void switchProfile(String? profileId, {String? deviceId}) {
    _profileId = (profileId == null || profileId.isEmpty) ? null : profileId;
    if (deviceId != null && deviceId.isNotEmpty) {
      _deviceId = deviceId;
    }
    _applyToRepository();
    notifyListeners();
  }

  void _applyToRepository() {
    repository.profileId = _profileId;
    if (_deviceId.isNotEmpty) {
      repository.deviceId = _deviceId;
    }
  }

  /// Loads the progress store and notifies listeners.
  ///
  /// When a server connection is configured, remote progress is merged with the
  /// local cache using Last-Write-Wins so a reconnect never discards newer local
  /// or remote positions. If the server is unreachable, the local cache is used.
  Future<void> load() async {
    _applyToRepository();
    final local = await repository.loadProgress();
    var store = local;

    final fetch = fetchRemote;
    if (fetch != null) {
      try {
        final remote = await fetch();
        store = mergeProgressStores(<ProgressStore>[remote, local]);
      } catch (error) {
        // Offline: fall back to the local cache already loaded above.
        debugPrint('ProgressController: failed to fetch server progress: $error');
      }
    }

    if (_disposed) {
      return;
    }
    _store = store;
    notifyListeners();
  }

  /// Records a playback position for [itemId].
  ///
  /// The in-memory map is updated immediately (and listeners notified) so the
  /// UI stays responsive. Remote persistence is throttled to [syncInterval]
  /// unless [forceSync] is `true`. Network failures are swallowed so playback
  /// is never interrupted when offline.
  Future<void> updateProgress({
    required String itemId,
    required int positionSec,
    required int durationSec,
    bool forceSync = false,
  }) async {
    if (durationSec <= 0) {
      return;
    }

    final completed = positionSec / durationSec >= 0.90;
    final progress = WatchProgress(
      itemId: itemId,
      positionSec: positionSec,
      durationSec: durationSec,
      completed: completed,
      updatedAt: _clock().toUtc().toIso8601String(),
    );

    _store = _store.withEntry(progress);
    if (!_disposed) {
      notifyListeners();
    }

    final now = _clock();
    final due =
        forceSync ||
        _lastSyncAt == null ||
        now.difference(_lastSyncAt!) >= syncInterval;
    if (!due || _writing) {
      return;
    }

    _lastSyncAt = now;
    _writing = true;
    try {
      _applyToRepository();
      await repository.saveProgress(_store);

      // Mirror the update to the Medea Hub Server when connected. Failures are
      // swallowed so playback and local persistence are never interrupted.
      final push = pushRemote;
      if (push != null) {
        try {
          await push(progress);
        } catch (error) {
          debugPrint(
            'ProgressController: failed to push progress to server: $error',
          );
        }
      }
    } catch (error) {
      // Persisting progress must never interrupt playback (e.g. when offline).
      debugPrint('ProgressController: failed to sync progress: $error');
    } finally {
      _writing = false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
