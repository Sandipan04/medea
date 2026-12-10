import 'package:flutter/foundation.dart';

import '../../core/catalog/catalog_models.dart' as catalog;

/// Immutable description of a playable title passed into `WatchScreen`.
///
/// Kept deliberately small so `features/watch` does not depend on the full
/// catalog model, and so a movie or a single episode can be described the same
/// way.
@immutable
class PlaybackTarget {
  const PlaybackTarget({
    required this.itemId,
    required this.title,
    this.subtitle,
    required this.storageKey,
    this.externalSubtitles = const <catalog.SubtitleTrack>[],
  });

  /// Movie id or episode id, used as the progress key.
  final String itemId;

  /// Title shown in the player's top bar.
  final String title;

  /// Optional secondary line, e.g. `S01 E02 — Episode Name`.
  final String? subtitle;

  /// Object key of the video file in the bucket.
  final String storageKey;

  /// Sidecar subtitles that can be loaded from the bucket on demand.
  final List<catalog.SubtitleTrack> externalSubtitles;
}
