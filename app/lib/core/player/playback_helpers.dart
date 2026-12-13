import '../catalog/catalog_models.dart';
import '../catalog/progress_controller.dart';
import 'playback_target.dart';

/// Catalog-level playback helpers shared by the Home and Details screens.
///
/// These functions contain the "what should play next" logic so it can be unit
/// tested without a widget tree.

/// Returns [item]'s episodes ordered by season, then episode number.
List<EpisodeItem> sortedEpisodes(MediaItem item) {
  final episodes = <EpisodeItem>[...item.episodes];
  episodes.sort((a, b) {
    final season = a.seasonNumber.compareTo(b.seasonNumber);
    return season != 0 ? season : a.episodeNumber.compareTo(b.episodeNumber);
  });
  return episodes;
}

/// Episodes grouped by season number, with seasons in ascending order.
Map<int, List<EpisodeItem>> groupBySeason(MediaItem item) {
  final grouped = <int, List<EpisodeItem>>{};
  for (final episode in sortedEpisodes(item)) {
    grouped.putIfAbsent(episode.seasonNumber, () => <EpisodeItem>[]).add(episode);
  }
  return grouped;
}

/// Resolves the episode that should play when the user presses "Play" on a
/// series: a started-but-unfinished episode first, then the first unwatched
/// episode, then the very first episode.
///
/// Returns `null` when the series has no episodes.
EpisodeItem? nextUpEpisode(MediaItem item, ProgressController progress) {
  final episodes = sortedEpisodes(item);
  if (episodes.isEmpty) {
    return null;
  }

  EpisodeItem? inProgress;
  EpisodeItem? firstUnwatched;
  for (final episode in episodes) {
    final record = progress.progressFor(episode.id);
    final watched = record?.completed ?? false;
    final started =
        record != null && !record.completed && record.positionSec >= 10;
    if (started) {
      inProgress ??= episode;
    }
    if (!watched) {
      firstUnwatched ??= episode;
    }
  }

  return inProgress ?? firstUnwatched ?? episodes.first;
}

/// Builds a [PlaybackTarget] for a single episode, or `null` when the episode
/// has no video file.
PlaybackTarget? playbackTargetForEpisode(MediaItem item, EpisodeItem episode) {
  final localPath = episode.localFilePath;
  if (localPath == null || localPath.isEmpty) {
    if (episode.storageKey.isEmpty) {
      return null;
    }
  }
  return PlaybackTarget(
    itemId: episode.id,
    title: item.title,
    subtitle: '${episodeCode(episode)} — ${episode.title}',
    storageKey: episode.storageKey.isEmpty ? null : episode.storageKey,
    localFilePath: (localPath == null || localPath.isEmpty) ? null : localPath,
    externalSubtitles: episode.subtitles,
    externalAudio: episode.audioTracks,
    season: episode.seasonNumber,
    episode: episode.episodeNumber,
    storageId: item.storageId,
    sourceType: item.sourceType,
    sourceId: item.sourceId,
  );
}

/// Builds the [PlaybackTarget] for "Play" on [item].
///
/// Movies resolve to their own file; series/anime resolve to the next-up
/// episode. Returns `null` when there is nothing playable.
PlaybackTarget? playbackTargetForItem(
  MediaItem item,
  ProgressController progress,
) {
  if (item.isMovie) {
    final localPath = item.localFilePath;
    if (localPath != null && localPath.isNotEmpty) {
      return PlaybackTarget(
        itemId: item.id,
        title: item.title,
        localFilePath: localPath,
        externalSubtitles: item.subtitles,
        externalAudio: item.audioTracks,
        storageId: item.storageId,
        sourceType: item.sourceType,
        sourceId: item.sourceId,
      );
    }
    final key = item.storageKey;
    if (key == null || key.isEmpty) {
      return null;
    }
    return PlaybackTarget(
      itemId: item.id,
      title: item.title,
      storageKey: key,
      externalSubtitles: item.subtitles,
      externalAudio: item.audioTracks,
      storageId: item.storageId,
      sourceType: item.sourceType,
      sourceId: item.sourceId,
    );
  }

  final episode = nextUpEpisode(item, progress);
  if (episode == null) {
    return null;
  }
  return playbackTargetForEpisode(item, episode);
}

/// `S01 E04` for [episode].
String episodeCode(EpisodeItem episode) {
  final season = episode.seasonNumber.toString().padLeft(2, '0');
  final number = episode.episodeNumber.toString().padLeft(2, '0');
  return 'S$season E$number';
}

/// Human readable duration for [seconds], e.g. `1h 32m`, `48m`, `45s`.
String formatDuration(num? seconds) {
  if (seconds == null || seconds <= 0) {
    return '—';
  }
  final total = seconds.round();
  final hours = total ~/ 3600;
  final minutes = (total % 3600) ~/ 60;
  if (hours > 0) {
    return minutes > 0 ? '${hours}h ${minutes}m' : '${hours}h';
  }
  if (minutes > 0) {
    return '${minutes}m';
  }
  return '${total}s';
}

/// Remaining watch time, e.g. `23m left`.
String formatRemaining(int positionSec, int durationSec) {
  final remaining = durationSec - positionSec;
  if (remaining <= 0) {
    return 'Finished';
  }
  return '${formatDuration(remaining)} left';
}

/// Human readable file size for [bytes], e.g. `1.4 GB`, `820 MB`.
String formatBytes(int? bytes) {
  if (bytes == null || bytes <= 0) {
    return '—';
  }
  const units = <String>['B', 'KB', 'MB', 'GB', 'TB'];
  var size = bytes.toDouble();
  var unit = 0;
  while (size >= 1024 && unit < units.length - 1) {
    size /= 1024;
    unit++;
  }
  final digits = size >= 100 || unit == 0 ? 0 : 1;
  return '${size.toStringAsFixed(digits)} ${units[unit]}';
}

/// Parses an ISO-8601 timestamp, falling back to the epoch so sorting is safe.
DateTime parseAddedAt(String value) {
  return DateTime.tryParse(value) ?? DateTime.fromMillisecondsSinceEpoch(0);
}
