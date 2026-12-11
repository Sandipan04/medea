import 'package:material_ui/material_ui.dart';

import '../../core/catalog/catalog_models.dart';
import '../../core/catalog/progress_controller.dart';
import '../../core/player/playback_helpers.dart';
import '../../core/player/playback_target.dart';
import '../../core/s3/s3_client.dart';
import '../../core/theme/medea_theme.dart';
import '../../core/theme/s3_image.dart';

/// Home / dashboard: hero spotlight, continue watching, and library rails.
///
/// Navigation is delegated through [onOpenItem] and [onPlayTarget] so this
/// feature never imports another feature's internals.
class HomeScreen extends StatelessWidget {
  const HomeScreen({
    super.key,
    required this.catalog,
    required this.s3,
    required this.progressController,
    required this.onOpenItem,
    required this.onPlayTarget,
    required this.onRefresh,
  });

  final MediaCatalog catalog;
  final S3Client? s3;
  final ProgressController progressController;
  final ValueChanged<MediaItem> onOpenItem;
  final ValueChanged<PlaybackTarget> onPlayTarget;
  final Future<void> Function() onRefresh;

  @override
  Widget build(BuildContext context) {
    if (catalog.items.isEmpty) {
      return _EmptyLibrary(onRefresh: onRefresh);
    }

    return AnimatedBuilder(
      animation: progressController,
      builder: (context, _) {
        final spotlight = _pickSpotlight(catalog.items);
        final continueWatching = _continueEntries(catalog, progressController);
        final rails = _libraryRails(catalog);

        return RefreshIndicator(
          onRefresh: onRefresh,
          color: MedeaColors.accent,
          backgroundColor: MedeaColors.surface,
          child: CustomScrollView(
            slivers: <Widget>[
              if (spotlight != null)
                SliverToBoxAdapter(
                  child: _HeroSpotlight(
                    item: spotlight,
                    s3: s3,
                    progressController: progressController,
                    onOpenItem: onOpenItem,
                    onPlayTarget: onPlayTarget,
                  ),
                ),
              if (continueWatching.isNotEmpty)
                SliverToBoxAdapter(
                  child: _Rail(
                    title: 'Continue Watching',
                    child: _ContinueRail(
                      entries: continueWatching,
                      s3: s3,
                      onPlayTarget: onPlayTarget,
                    ),
                  ),
                ),
              for (final rail in rails)
                SliverToBoxAdapter(
                  child: _Rail(
                    title: rail.title,
                    child: _PosterRail(
                      items: rail.items,
                      s3: s3,
                      onOpenItem: onOpenItem,
                    ),
                  ),
                ),
              const SliverToBoxAdapter(child: SizedBox(height: 32)),
            ],
          ),
        );
      },
    );
  }

  /// Newest item with a backdrop, else the newest item overall.
  MediaItem? _pickSpotlight(List<MediaItem> items) {
    if (items.isEmpty) {
      return null;
    }
    final sorted = <MediaItem>[...items]
      ..sort((a, b) => parseAddedAt(b.addedAt).compareTo(parseAddedAt(a.addedAt)));
    final withBackdrop = sorted.firstWhere(
      (item) => (item.backdropKey ?? '').isNotEmpty,
      orElse: () => sorted.first,
    );
    return withBackdrop;
  }

  List<_ContinueEntry> _continueEntries(
    MediaCatalog catalog,
    ProgressController progress,
  ) {
    final entries = <_ContinueEntry>[];
    for (final item in catalog.items) {
      if (item.isMovie) {
        final record = progress.progressFor(item.id);
        if (record != null && !record.completed && record.positionSec >= 10) {
          entries.add(
            _ContinueEntry(item: item, episode: null, record: record),
          );
        }
      } else {
        for (final episode in sortedEpisodes(item)) {
          final record = progress.progressFor(episode.id);
          if (record != null && !record.completed && record.positionSec >= 10) {
            entries.add(
              _ContinueEntry(item: item, episode: episode, record: record),
            );
          }
        }
      }
    }
    entries.sort((a, b) => b.record.updatedAt.compareTo(a.record.updatedAt));
    return entries;
  }

  List<_LibraryRail> _libraryRails(MediaCatalog catalog) {
    final rails = <_LibraryRail>[];
    for (final entry in const <(String, String)>[
      ('movies', 'Recently Added — Movies'),
      ('series', 'Recently Added — Series'),
      ('anime', 'Recently Added — Anime'),
    ]) {
      final items = <MediaItem>[...catalog.itemsForLibrary(entry.$1)]
        ..sort(
          (a, b) => parseAddedAt(b.addedAt).compareTo(parseAddedAt(a.addedAt)),
        );
      if (items.isNotEmpty) {
        rails.add(_LibraryRail(title: entry.$2, items: items));
      }
    }
    return rails;
  }
}

class _LibraryRail {
  const _LibraryRail({required this.title, required this.items});

  final String title;
  final List<MediaItem> items;
}

class _ContinueEntry {
  const _ContinueEntry({
    required this.item,
    required this.episode,
    required this.record,
  });

  final MediaItem item;
  final EpisodeItem? episode;
  final WatchProgress record;

  String get title => item.title;

  String? get episodeLabel =>
      episode == null ? null : episodeCode(episode!);

  String get remaining => formatRemaining(
    record.positionSec,
    record.durationSec,
  );

  String? get imageKey {
    final backdrop = item.backdropKey;
    if (backdrop != null && backdrop.isNotEmpty) {
      return backdrop;
    }
    final poster = item.posterKey;
    return (poster != null && poster.isNotEmpty) ? poster : null;
  }
}

class _HeroSpotlight extends StatelessWidget {
  const _HeroSpotlight({
    required this.item,
    required this.s3,
    required this.progressController,
    required this.onOpenItem,
    required this.onPlayTarget,
  });

  final MediaItem item;
  final S3Client? s3;
  final ProgressController progressController;
  final ValueChanged<MediaItem> onOpenItem;
  final ValueChanged<PlaybackTarget> onPlayTarget;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final target = playbackTargetForItem(item, progressController);
    final imageKey = (item.backdropKey ?? '').isNotEmpty
        ? item.backdropKey
        : item.posterKey;

    return Stack(
      children: <Widget>[
        Positioned.fill(
          child: S3Image(
            s3: s3,
            objectKey: imageKey,
            cacheWidth: 1280,
            fallbackIcon: Icons.movie_outlined,
          ),
        ),
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
                colors: <Color>[
                  MedeaColors.background.withValues(alpha: 0.96),
                  MedeaColors.background.withValues(alpha: 0.55),
                  MedeaColors.background.withValues(alpha: 0.08),
                ],
              ),
            ),
          ),
        ),
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.bottomCenter,
                end: Alignment.topCenter,
                colors: <Color>[
                  MedeaColors.background,
                  MedeaColors.background.withValues(alpha: 0.0),
                ],
                stops: const <double>[0.0, 0.55],
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 44, 28, 32),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 320),
            child: Align(
              alignment: Alignment.bottomLeft,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 620),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text('SPOTLIGHT', style: _kickerStyle),
                    const SizedBox(height: 10),
                    Text(
                      item.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.headlineMedium,
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: <Widget>[
                        if (item.year != null) _Pill(label: '${item.year}'),
                        if (item.rating != null)
                          _Pill(
                            label: item.rating!.toStringAsFixed(1),
                            icon: Icons.star_rounded,
                            iconColor: const Color(0xFFFFC24B),
                          ),
                        _Pill(label: _typeLabel(item)),
                        if (!item.isMovie)
                          _Pill(label: '${item.episodes.length} episodes'),
                      ],
                    ),
                    if (item.overview.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 14),
                      Text(
                        item.overview,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.bodyMedium?.copyWith(
                          color: MedeaColors.textSecondary,
                        ),
                      ),
                    ],
                    const SizedBox(height: 20),
                    Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: <Widget>[
                        FilledButton.icon(
                          onPressed: target == null
                              ? null
                              : () => onPlayTarget(target),
                          icon: const Icon(Icons.play_arrow_rounded),
                          label: const Text('Watch Now'),
                          style: FilledButton.styleFrom(
                            backgroundColor: MedeaColors.accent,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 20,
                              vertical: 14,
                            ),
                          ),
                        ),
                        OutlinedButton.icon(
                          onPressed: () => onOpenItem(item),
                          icon: const Icon(Icons.info_outline_rounded),
                          label: const Text('Details'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: MedeaColors.textPrimary,
                            side: const BorderSide(color: MedeaColors.border),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 20,
                              vertical: 14,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _Rail extends StatelessWidget {
  const _Rail({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: MedeaTheme.pagePadding),
            child: Text(
              title,
              style: Theme.of(context).textTheme.titleLarge,
            ),
          ),
          const SizedBox(height: 12),
          child,
        ],
      ),
    );
  }
}

class _ContinueRail extends StatelessWidget {
  const _ContinueRail({
    required this.entries,
    required this.s3,
    required this.onPlayTarget,
  });

  final List<_ContinueEntry> entries;
  final S3Client? s3;
  final ValueChanged<PlaybackTarget> onPlayTarget;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 168,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: MedeaTheme.pagePadding),
        itemCount: entries.length,
        itemBuilder: (context, index) {
          final entry = entries[index];
          return Padding(
            padding: const EdgeInsets.only(right: 14),
            child: _ContinueCard(
              entry: entry,
              s3: s3,
              onTap: () => onPlayTarget(_targetFor(entry)),
            ),
          );
        },
      ),
    );
  }

  PlaybackTarget _targetFor(_ContinueEntry entry) {
    final episode = entry.episode;
    if (episode != null) {
      return playbackTargetForEpisode(entry.item, episode)!;
    }
    final localPath = entry.item.localFilePath;
    final storageKey = entry.item.storageKey;
    return PlaybackTarget(
      itemId: entry.item.id,
      title: entry.item.title,
      storageKey: (storageKey == null || storageKey.isEmpty) ? null : storageKey,
      localFilePath: (localPath == null || localPath.isEmpty) ? null : localPath,
      externalSubtitles: entry.item.subtitles,
    );
  }
}

class _ContinueCard extends StatelessWidget {
  const _ContinueCard({
    required this.entry,
    required this.s3,
    required this.onTap,
  });

  final _ContinueEntry entry;
  final S3Client? s3;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final fraction = entry.record.fraction;

    return SizedBox(
      width: 272,
      child: Material(
        color: MedeaColors.surface,
        borderRadius: BorderRadius.circular(MedeaTheme.radius),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Stack(
            children: <Widget>[
              Positioned.fill(
                child: S3Image(
                  s3: s3,
                  objectKey: entry.imageKey,
                  cacheWidth: 400,
                  fallbackIcon: Icons.play_circle_outline,
                ),
              ),
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: <Color>[
                        MedeaColors.background.withValues(alpha: 0.1),
                        MedeaColors.background.withValues(alpha: 0.92),
                      ],
                    ),
                  ),
                ),
              ),
              const Positioned(
                left: 12,
                top: 12,
                child: Icon(
                  Icons.play_circle_fill_rounded,
                  color: Colors.white,
                  size: 30,
                ),
              ),
              Positioned(
                left: 12,
                right: 12,
                bottom: 14,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      entry.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.titleMedium,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      <String>[
                        if (entry.episodeLabel != null) entry.episodeLabel!,
                        entry.remaining,
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.bodySmall,
                    ),
                    const SizedBox(height: 8),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(3),
                      child: LinearProgressIndicator(
                        value: fraction,
                        minHeight: 4,
                        backgroundColor: MedeaColors.border,
                        valueColor: const AlwaysStoppedAnimation<Color>(
                          MedeaColors.accent,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PosterRail extends StatelessWidget {
  const _PosterRail({
    required this.items,
    required this.s3,
    required this.onOpenItem,
  });

  final List<MediaItem> items;
  final S3Client? s3;
  final ValueChanged<MediaItem> onOpenItem;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 228,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: MedeaTheme.pagePadding),
        clipBehavior: Clip.none,
        itemCount: items.length,
        itemBuilder: (context, index) {
          final item = items[index];
          return Padding(
            padding: const EdgeInsets.only(right: 14),
            child: _PosterCard(
              item: item,
              s3: s3,
              onTap: () => onOpenItem(item),
            ),
          );
        },
      ),
    );
  }
}

class _PosterCard extends StatefulWidget {
  const _PosterCard({
    required this.item,
    required this.s3,
    required this.onTap,
  });

  final MediaItem item;
  final S3Client? s3;
  final VoidCallback onTap;

  @override
  State<_PosterCard> createState() => _PosterCardState();
}

class _PosterCardState extends State<_PosterCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final textTheme = Theme.of(context).textTheme;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: _hovered ? 1.04 : 1.0,
          duration: const Duration(milliseconds: 140),
          curve: Curves.easeOut,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            width: 140,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(MedeaTheme.radius),
              border: Border.all(
                color: _hovered ? MedeaColors.accent : MedeaColors.border,
                width: _hovered ? 1.5 : 1,
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: Stack(
              children: <Widget>[
                Positioned.fill(
                  child: S3Image(
                    s3: widget.s3,
                    objectKey: item.posterKey,
                    cacheWidth: 300,
                    fallbackIcon: item.isMovie
                        ? Icons.movie_outlined
                        : Icons.tv_outlined,
                  ),
                ),
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: <Color>[
                          Colors.transparent,
                          MedeaColors.background.withValues(alpha: 0.9),
                        ],
                        stops: const <double>[0.45, 1.0],
                      ),
                    ),
                  ),
                ),
                if (item.rating != null)
                  Positioned(
                    top: 8,
                    right: 8,
                    child: _Pill(
                      label: item.rating!.toStringAsFixed(1),
                      icon: Icons.star_rounded,
                      iconColor: const Color(0xFFFFC24B),
                      dense: true,
                    ),
                  ),
                Positioned(
                  left: 10,
                  right: 10,
                  bottom: 10,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        item.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.titleMedium?.copyWith(fontSize: 13),
                      ),
                      if (item.year != null) ...<Widget>[
                        const SizedBox(height: 2),
                        Text(
                          '${item.year}',
                          style: textTheme.bodySmall?.copyWith(fontSize: 11),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({
    required this.label,
    this.icon,
    this.iconColor,
    this.dense = false,
  });

  final String label;
  final IconData? icon;
  final Color? iconColor;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: dense ? 7 : 10,
        vertical: dense ? 3 : 5,
      ),
      decoration: BoxDecoration(
        color: MedeaColors.background.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: MedeaColors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (icon != null) ...<Widget>[
            Icon(icon, size: dense ? 12 : 14, color: iconColor),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: TextStyle(
              fontSize: dense ? 11 : 12,
              fontWeight: FontWeight.w600,
              color: MedeaColors.textPrimary,
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyLibrary extends StatelessWidget {
  const _EmptyLibrary({required this.onRefresh});

  final Future<void> Function() onRefresh;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Icon(
              Icons.movie_filter_outlined,
              size: 48,
              color: MedeaColors.textSecondary,
            ),
            const SizedBox(height: 16),
            Text(
              'Your library is empty',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            Text(
              'Upload your first title, or refresh if you have already added one.',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 20),
            OutlinedButton.icon(
              onPressed: () => onRefresh(),
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Refresh'),
            ),
          ],
        ),
      ),
    );
  }
}

const TextStyle _kickerStyle = TextStyle(
  fontSize: 12,
  fontWeight: FontWeight.w700,
  letterSpacing: 2.4,
  color: MedeaColors.accent,
);

String _typeLabel(MediaItem item) {
  if (item.isMovie) {
    return 'Movie';
  }
  switch (item.libraryId) {
    case 'anime':
      return 'Anime';
    case 'series':
      return 'Series';
    default:
      return 'Series';
  }
}
