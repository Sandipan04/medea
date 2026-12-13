import 'package:flutter/foundation.dart';

import '../catalog/catalog_models.dart' as catalog;
import '../sources/source_models.dart';

/// Immutable description of a playable title passed into `WatchScreen`.
///
/// Kept deliberately small so screens do not need the full catalog model, and so
/// a movie or a single episode can be described the same way. It lives in
/// `core/` so that every feature can construct one without importing another
/// feature's internals.
@immutable
class PlaybackTarget {
  const PlaybackTarget({
    required this.itemId,
    required this.title,
    this.subtitle,
    this.storageKey,
    this.localFilePath,
    this.externalSubtitles = const <catalog.SubtitleTrack>[],
    this.externalAudio = const <catalog.AudioTrack>[],
    this.season,
    this.episode,
    this.storageId,
    this.sourceType = MediaSourceType.rawS3,
    this.sourceId,
  });

  /// Movie id or episode id, used as the progress key.
  final String itemId;

  /// Title shown in the player's top bar.
  final String title;

  /// Optional secondary line, e.g. `S01 E02 — Episode Name`.
  final String? subtitle;

  /// Object key of the video file in the bucket (remote sources only).
  final String? storageKey;

  /// Absolute path on disk for a locally scanned video file.
  final String? localFilePath;

  /// Sidecar subtitles that can be loaded from the bucket on demand.
  final List<catalog.SubtitleTrack> externalSubtitles;

  /// External audio tracks that can be attached alongside the video.
  final List<catalog.AudioTrack> externalAudio;

  /// Season number when the target is an episode, otherwise `null`.
  final int? season;

  /// Episode number when the target is an episode, otherwise `null`.
  final int? episode;

  /// Storage node id when playing from a Medea Hub Server.
  final String? storageId;

  /// Where this target's media lives.
  final MediaSourceType sourceType;

  /// Id of the registry source that owns this target, so playback and presigned
  /// URLs resolve against the exact source it came from.
  final String? sourceId;

  /// Whether this target plays a file from local disk rather than the bucket.
  bool get isLocal =>
      sourceType == MediaSourceType.local &&
      localFilePath != null &&
      localFilePath!.isNotEmpty;

  /// Whether the target has any playable location (local file or S3 key).
  bool get hasVideo =>
      isLocal || (storageKey != null && storageKey!.isNotEmpty);
}
