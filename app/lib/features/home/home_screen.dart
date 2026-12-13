import 'package:material_ui/material_ui.dart';

import '../../core/catalog/catalog_models.dart';
import '../../core/catalog/progress_controller.dart';
import '../../core/metadata/schedule_service.dart';
import '../../core/player/playback_helpers.dart';
import '../../core/player/playback_target.dart';
import '../../core/s3/s3_client.dart';
import '../../core/theme/medea_theme.dart';
import '../../core/theme/s3_image.dart';
import '../../core/theme/section_header.dart';

/// Home / dashboard: full-bleed cinematic hero, continue watching, poster
/// grids, and a right-hand Quick Picks + Mini Schedule sidebar.
///
/// Navigation is delegated through [onOpenItem], [onPlayTarget], and
/// [onOpenSchedule] so this feature never imports another feature's internals.
class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.catalog,
    required this.s3,
    required this.progressController,
    required this.onOpenItem,
    required this.onPlayTarget,
    required this.onRefresh,
    this.scheduleSource,
    this.onOpenSchedule,
    this.tmdbToken,
  });

  final MediaCatalog catalog;
  final S3Client? s3;
  final ProgressController progressController;
  final ValueChanged<MediaItem> onOpenItem;
  final ValueChanged<PlaybackTarget> onPlayTarget;
  final Future<void> Function() onRefresh;

  /// Optional release-schedule source for the Mini Schedule widget.
  final ScheduleDataSource? scheduleSource;

  /// Invoked by the Mini Schedule `More ->` action.
  final VoidCallback? onOpenSchedule;

  /// TMDB read token forwarded to [scheduleSource].
  final String? tmdbToken;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _heroIndex = 0;
  List<ScheduleEntry> _schedule = const <ScheduleEntry>[];
  bool _scheduleLoading = false;

  @override
  void initState() {
    super.initState();
    _loadSchedule();
  }

  @override
  void didUpdateWidget(covariant HomeScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.scheduleSource, widget.scheduleSource)) {
      _loadSchedule();
    }
  }

  Future<void> _loadSchedule() async {
    final source = widget.scheduleSource;
    if (source == null) {
      return;
    }
    setState(() => _scheduleLoading = true);
    try {
      final now = DateTime.now().toUtc();
      final entries = await source.fetchSchedule(
        start: now.subtract(const Duration(hours: 12)),
        end: now.add(const Duration(days: 8)),
        tmdbToken: widget.tmdbToken,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _schedule = entries;
        _scheduleLoading = false;
      });
    } catch (_) {
      if (!mounted) {
        return;
      }
      setState(() => _scheduleLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.catalog.items.isEmpty) {
      return _EmptyLibrary(onRefresh: widget.onRefresh);
    }

    return AnimatedBuilder(
      animation: widget.progressController,
      builder: (context, _) {
        final heroItems = _heroItems(widget.catalog.items);
        final currentHero = heroItems.isEmpty
            ? null
            : heroItems[_heroIndex.clamp(0, heroItems.length - 1).toInt()];
        final continueWatching = _continueEntries(
          widget.catalog,
          widget.progressController,
        );

        return RefreshIndicator(
          onRefresh: widget.onRefresh,
          color: MedeaTheme.accentOf(context),
          backgroundColor: MedeaColors.surface,
          child: CustomScrollView(
            slivers: <Widget>[
              if (currentHero != null)
                SliverToBoxAdapter(
                  child: _HeroCarousel(
                    items: heroItems,
                    index: _heroIndex,
                    s3: widget.s3,
                    progressController: widget.progressController,
                    onOpenItem: widget.onOpenItem,
                    onPlayTarget: widget.onPlayTarget,
                    onIndexChanged: (value) =>
                        setState(() => _heroIndex = value),
                  ),
                ),
              SliverToBoxAdapter(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final wide = constraints.maxWidth >= 1100;
                    final mainColumn = _MainColumn(
                      catalog: widget.catalog,
                      s3: widget.s3,
                      continueWatching: continueWatching,
                      onOpenItem: widget.onOpenItem,
                      onPlayTarget: widget.onPlayTarget,
                    );
                    if (!wide) {
                      return Padding(
                        padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            mainColumn,
                            const SizedBox(height: 28),
                            _TopRatedSection(
                              items: widget.catalog.items,
                              s3: widget.s3,
                              onOpenItem: widget.onOpenItem,
                            ),
                            if (widget.scheduleSource != null) ...<Widget>[
                              const SizedBox(height: 28),
                              _MiniSchedule(
                                entries: _schedule,
                                loading: _scheduleLoading,
                                onOpenSchedule: widget.onOpenSchedule,
                              ),
                            ],
                          ],
                        ),
                      );
                    }

                    return Padding(
                      padding: const EdgeInsets.fromLTRB(28, 24, 28, 0),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Expanded(flex: 72, child: mainColumn),
                          const SizedBox(width: 28),
                          Expanded(
                            flex: 28,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                _TopRatedSection(
                                  items: widget.catalog.items,
                                  s3: widget.s3,
                                  onOpenItem: widget.onOpenItem,
                                ),
                                if (widget.scheduleSource != null) ...<Widget>[
                                  const SizedBox(height: 28),
                                  _MiniSchedule(
                                    entries: _schedule,
                                    loading: _scheduleLoading,
                                    onOpenSchedule: widget.onOpenSchedule,
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
              const SliverToBoxAdapter(child: SizedBox(height: 40)),
            ],
          ),
        );
      },
    );
  }

  List<MediaItem> _heroItems(List<MediaItem> items) {
    final sorted = <MediaItem>[...items]
      ..sort((a, b) => parseAddedAt(b.addedAt).compareTo(parseAddedAt(a.addedAt)));
    final withArt = sorted
        .where(
          (item) =>
              (item.backdropKey ?? '').isNotEmpty ||
              (item.posterKey ?? '').isNotEmpty ||
              (item.backdropUrl ?? '').isNotEmpty ||
              (item.posterUrl ?? '').isNotEmpty,
        )
        .take(5)
        .toList(growable: false);
    if (withArt.isNotEmpty) {
      return withArt;
    }
    return sorted.take(5).toList(growable: false);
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
    return entries.take(20).toList(growable: false);
  }
}

// ---------------------------------------------------------------------------
// Hero
// ---------------------------------------------------------------------------

class _HeroCarousel extends StatelessWidget {
  const _HeroCarousel({
    required this.items,
    required this.index,
    required this.s3,
    required this.progressController,
    required this.onOpenItem,
    required this.onPlayTarget,
    required this.onIndexChanged,
  });

  final List<MediaItem> items;
  final int index;
  final S3Client? s3;
  final ProgressController progressController;
  final ValueChanged<MediaItem> onOpenItem;
  final ValueChanged<PlaybackTarget> onPlayTarget;
  final ValueChanged<int> onIndexChanged;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) {
      return const SizedBox.shrink();
    }
    final safeIndex = index.clamp(0, items.length - 1);
    final item = items[safeIndex];
    final wide = MediaQuery.sizeOf(context).width >= 800;
    final height = wide ? 520.0 : 400.0;

    final imageKey = (item.backdropKey ?? '').isNotEmpty
        ? item.backdropKey
        : item.posterKey;
    final imageUrl = (item.backdropKey ?? '').isNotEmpty
        ? item.backdropUrl
        : item.posterUrl;

    return SizedBox(
      height: height,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          S3Image(
            key: ValueKey<String>(item.id),
            s3: s3,
            objectKey: imageKey,
            imageUrl: imageUrl,
            cacheWidth: 1600,
            fallbackIcon: item.isMovie
                ? Icons.movie_outlined
                : Icons.tv_outlined,
          ),
          // Left-to-right fade so the copy always sits on a readable bed.
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
                colors: <Color>[
                  MedeaColors.background.withValues(alpha: 0.94),
                  MedeaColors.background.withValues(alpha: 0.55),
                  MedeaColors.background.withValues(alpha: 0.05),
                ],
                stops: const <double>[0.0, 0.55, 1.0],
              ),
            ),
          ),
          // Bottom-to-top fade into the canvas.
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.bottomCenter,
                end: Alignment.topCenter,
                colors: <Color>[
                  MedeaColors.background,
                  MedeaColors.background.withValues(alpha: 0.55),
                  Colors.transparent,
                ],
                stops: const <double>[0.0, 0.38, 1.0],
              ),
            ),
          ),
          Positioned(
            left: wide ? 40 : 20,
            right: wide ? 40 : 20,
            bottom: 28,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: _HeroCopy(
                item: item,
                wide: wide,
                progressController: progressController,
                onOpenItem: onOpenItem,
                onPlayTarget: onPlayTarget,
              ),
            ),
          ),
          Positioned(
            right: wide ? 32 : 16,
            bottom: 24,
            child: _HeroPager(
              count: items.length,
              index: safeIndex,
              onPrevious: safeIndex == 0
                  ? null
                  : () => onIndexChanged(safeIndex - 1),
              onNext: safeIndex >= items.length - 1
                  ? null
                  : () => onIndexChanged(safeIndex + 1),
              onSelect: onIndexChanged,
            ),
          ),
        ],
      ),
    );
  }
}

class _HeroCopy extends StatelessWidget {
  const _HeroCopy({
    required this.item,
    required this.wide,
    required this.progressController,
    required this.onOpenItem,
    required this.onPlayTarget,
  });

  final MediaItem item;
  final bool wide;
  final ProgressController progressController;
  final ValueChanged<MediaItem> onOpenItem;
  final ValueChanged<PlaybackTarget> onPlayTarget;

  @override
  Widget build(BuildContext context) {
    final accent = MedeaTheme.accentOf(context);
    final target = playbackTargetForItem(item, progressController);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            if (item.rating != null)
              _HeroPill(
                icon: Icons.star_rounded,
                iconColor: const Color(0xFFFFC24B),
                label: item.rating!.toStringAsFixed(1),
              ),
            _HeroPill(label: _formatLabel(item)),
            if (item.year != null) _HeroPill(label: '${item.year}'),
          ],
        ),
        const SizedBox(height: 14),
        Text(
          item.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: wide ? 40 : 28,
            height: 1.05,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.6,
            color: MedeaColors.textPrimary,
          ),
        ),
        if (item.overview.isNotEmpty) ...<Widget>[
          const SizedBox(height: 12),
          Text(
            item.overview,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 14,
              height: 1.45,
              color: MedeaColors.textSecondary,
            ),
          ),
        ],
        const SizedBox(height: 20),
        Wrap(
          spacing: 12,
          runSpacing: 10,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            FilledButton.icon(
              onPressed: () {
                if (target != null) {
                  onPlayTarget(target);
                } else {
                  onOpenItem(item);
                }
              },
              icon: const Icon(Icons.play_arrow_rounded),
              label: const Text('Watch Now'),
              style: FilledButton.styleFrom(
                backgroundColor: accent,
                foregroundColor: Theme.of(context).colorScheme.onPrimary,
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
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
                backgroundColor: MedeaColors.background.withValues(alpha: 0.4),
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
    );
  }
}

class _HeroPill extends StatelessWidget {
  const _HeroPill({required this.label, this.icon, this.iconColor});

  final String label;
  final IconData? icon;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: MedeaColors.background.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: MedeaColors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (icon != null) ...<Widget>[
            Icon(icon, size: 13, color: iconColor),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: MedeaColors.textPrimary,
            ),
          ),
        ],
      ),
    );
  }
}

class _HeroPager extends StatelessWidget {
  const _HeroPager({
    required this.count,
    required this.index,
    required this.onPrevious,
    required this.onNext,
    required this.onSelect,
  });

  final int count;
  final int index;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final accent = MedeaTheme.accentOf(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _PagerArrow(icon: Icons.chevron_left_rounded, onTap: onPrevious),
        const SizedBox(width: 6),
        for (var i = 0; i < count; i++)
          GestureDetector(
            onTap: () => onSelect(i),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              margin: const EdgeInsets.symmetric(horizontal: 3),
              width: i == index ? 18 : 7,
              height: 7,
              decoration: BoxDecoration(
                color: i == index
                    ? accent
                    : MedeaColors.textSecondary.withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(999),
              ),
            ),
          ),
        const SizedBox(width: 6),
        _PagerArrow(icon: Icons.chevron_right_rounded, onTap: onNext),
      ],
    );
  }
}

class _PagerArrow extends StatelessWidget {
  const _PagerArrow({required this.icon, required this.onTap});

  final IconData icon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: onTap,
      child: Container(
        width: 30,
        height: 30,
        decoration: BoxDecoration(
          color: MedeaColors.background.withValues(alpha: 0.6),
          shape: BoxShape.circle,
          border: Border.all(color: MedeaColors.border),
        ),
        child: Icon(
          icon,
          size: 18,
          color: onTap == null
              ? MedeaColors.textSecondary.withValues(alpha: 0.4)
              : MedeaColors.textPrimary,
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Main column: continue watching + poster grids
// ---------------------------------------------------------------------------

class _MainColumn extends StatelessWidget {
  const _MainColumn({
    required this.catalog,
    required this.s3,
    required this.continueWatching,
    required this.onOpenItem,
    required this.onPlayTarget,
  });

  final MediaCatalog catalog;
  final S3Client? s3;
  final List<_ContinueEntry> continueWatching;
  final ValueChanged<MediaItem> onOpenItem;
  final ValueChanged<PlaybackTarget> onPlayTarget;

  @override
  Widget build(BuildContext context) {
    final recentlyAdded = <MediaItem>[...catalog.items]
      ..sort((a, b) => parseAddedAt(b.addedAt).compareTo(parseAddedAt(a.addedAt)));
    final movies = <MediaItem>[...catalog.itemsForLibrary('movies')]
      ..sort((a, b) => parseAddedAt(b.addedAt).compareTo(parseAddedAt(a.addedAt)));
    final seriesAnime = <MediaItem>[
      ...catalog.itemsForLibrary('series'),
      ...catalog.itemsForLibrary('anime'),
    ]..sort((a, b) => parseAddedAt(b.addedAt).compareTo(parseAddedAt(a.addedAt)));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (continueWatching.isNotEmpty) ...<Widget>[
          const SectionHeader(title: 'Continue Watching'),
          const SizedBox(height: 14),
          _ContinueStrip(
            entries: continueWatching,
            s3: s3,
            onPlayTarget: onPlayTarget,
          ),
          const SizedBox(height: 30),
        ],
        if (recentlyAdded.isNotEmpty) ...<Widget>[
          const SectionHeader(title: 'Recently Added'),
          const SizedBox(height: 14),
          _PosterGrid(
            items: recentlyAdded.take(12).toList(growable: false),
            s3: s3,
            onOpenItem: onOpenItem,
          ),
          const SizedBox(height: 30),
        ],
        if (movies.isNotEmpty) ...<Widget>[
          const SectionHeader(title: 'Movies'),
          const SizedBox(height: 14),
          _PosterGrid(
            items: movies.take(12).toList(growable: false),
            s3: s3,
            onOpenItem: onOpenItem,
          ),
          const SizedBox(height: 30),
        ],
        if (seriesAnime.isNotEmpty) ...<Widget>[
          const SectionHeader(title: 'Series & Anime'),
          const SizedBox(height: 14),
          _PosterGrid(
            items: seriesAnime.take(12).toList(growable: false),
            s3: s3,
            onOpenItem: onOpenItem,
          ),
        ],
      ],
    );
  }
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

  String get episodeLabel =>
      episode == null ? 'Movie' : 'E${episode!.episodeNumber}';

  String? get imageKey {
    final backdrop = item.backdropKey;
    if (backdrop != null && backdrop.isNotEmpty) {
      return backdrop;
    }
    final poster = item.posterKey;
    return (poster != null && poster.isNotEmpty) ? poster : null;
  }

  String? get imageUrl {
    final backdrop = item.backdropKey;
    if (backdrop != null && backdrop.isNotEmpty) {
      return item.backdropUrl;
    }
    return item.posterUrl;
  }
}

class _ContinueStrip extends StatelessWidget {
  const _ContinueStrip({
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
      height: 150,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        clipBehavior: Clip.none,
        itemCount: entries.length,
        separatorBuilder: (_, _) => const SizedBox(width: 14),
        itemBuilder: (context, index) {
          final entry = entries[index];
          return _ContinueCard(
            entry: entry,
            s3: s3,
            onTap: () {
              final target = _targetFor(entry);
              if (target != null) {
                onPlayTarget(target);
              }
            },
          );
        },
      ),
    );
  }

  PlaybackTarget? _targetFor(_ContinueEntry entry) {
    final episode = entry.episode;
    if (episode != null) {
      return playbackTargetForEpisode(entry.item, episode);
    }
    final localPath = entry.item.localFilePath;
    if (localPath != null && localPath.isNotEmpty) {
      return PlaybackTarget(
        itemId: entry.item.id,
        title: entry.item.title,
        localFilePath: localPath,
        externalSubtitles: entry.item.subtitles,
        externalAudio: entry.item.audioTracks,
        storageId: entry.item.storageId,
        sourceType: entry.item.sourceType,
        sourceId: entry.item.sourceId,
      );
    }
    final key = entry.item.storageKey;
    if (key == null || key.isEmpty) {
      return null;
    }
    return PlaybackTarget(
      itemId: entry.item.id,
      title: entry.item.title,
      storageKey: key,
      externalSubtitles: entry.item.subtitles,
      externalAudio: entry.item.audioTracks,
      storageId: entry.item.storageId,
      sourceType: entry.item.sourceType,
      sourceId: entry.item.sourceId,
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
    final fraction = entry.record.fraction.clamp(0.0, 1.0).toDouble();
    final position = _mmss(entry.record.positionSec);
    final duration = _mmss(entry.record.durationSec);

    return SizedBox(
      width: 250,
      child: Material(
        color: MedeaColors.surface,
        borderRadius: BorderRadius.circular(MedeaTheme.radius),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              S3Image(
                s3: s3,
                objectKey: entry.imageKey,
                imageUrl: entry.imageUrl,
                cacheWidth: 500,
                fallbackIcon: entry.item.isMovie
                    ? Icons.movie_outlined
                    : Icons.tv_outlined,
              ),
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: <Color>[
                      Colors.transparent,
                      MedeaColors.background.withValues(alpha: 0.85),
                    ],
                    stops: const <double>[0.45, 1.0],
                  ),
                ),
              ),
              Positioned(
                top: 8,
                left: 8,
                child: _OverlayPill(label: entry.episodeLabel),
              ),
              Positioned(
                bottom: 10,
                right: 8,
                child: _OverlayPill(label: '$position / $duration'),
              ),
              Positioned(
                left: 10,
                right: 10,
                bottom: 30,
                child: Text(
                  entry.item.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: MedeaColors.textPrimary,
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: ClipRRect(
                  borderRadius: const BorderRadius.vertical(
                    bottom: Radius.circular(MedeaTheme.radius),
                  ),
                  child: LinearProgressIndicator(
                    value: fraction,
                    minHeight: 3,
                    backgroundColor: MedeaColors.border,
                    valueColor: AlwaysStoppedAnimation<Color>(
                      MedeaTheme.accentOf(context),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OverlayPill extends StatelessWidget {
  const _OverlayPill({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: MedeaColors.background.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: MedeaColors.border),
      ),
      child: Text(
        label,
        style: const TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w600,
          color: MedeaColors.textPrimary,
        ),
      ),
    );
  }
}

class _PosterGrid extends StatelessWidget {
  const _PosterGrid({
    required this.items,
    required this.s3,
    required this.onOpenItem,
  });

  final List<MediaItem> items;
  final S3Client? s3;
  final ValueChanged<MediaItem> onOpenItem;

  @override
  Widget build(BuildContext context) {
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.zero,
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 170,
        mainAxisSpacing: 18,
        crossAxisSpacing: 14,
        childAspectRatio: 2 / 3,
      ),
      itemCount: items.length,
      itemBuilder: (context, index) {
        final item = items[index];
        return _PosterGridCard(
          item: item,
          s3: s3,
          onTap: () => onOpenItem(item),
        );
      },
    );
  }
}

class _PosterGridCard extends StatelessWidget {
  const _PosterGridCard({
    required this.item,
    required this.s3,
    required this.onTap,
  });

  final MediaItem item;
  final S3Client? s3;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(MedeaTheme.radius),
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(MedeaTheme.radius),
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  S3Image(
                    s3: s3,
                    objectKey: item.posterKey,
                    imageUrl: item.posterUrl,
                    cacheWidth: 300,
                    fallbackIcon: item.isMovie
                        ? Icons.movie_outlined
                        : Icons.tv_outlined,
                  ),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: <Color>[
                          Colors.transparent,
                          MedeaColors.background.withValues(alpha: 0.7),
                        ],
                        stops: const <double>[0.62, 1.0],
                      ),
                    ),
                  ),
                  if (item.rating != null)
                    Positioned(
                      top: 7,
                      left: 7,
                      child: _RatingBadge(rating: item.rating!),
                    ),
                  Positioned(
                    left: 7,
                    bottom: 7,
                    child: _OverlayPill(label: _bottomPill(item)),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 7),
          Text(
            item.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: MedeaColors.textPrimary,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            _metaLine(item),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 11,
              color: MedeaColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}

class _RatingBadge extends StatelessWidget {
  const _RatingBadge({required this.rating});

  final double rating;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: MedeaColors.background.withValues(alpha: 0.78),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: MedeaColors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          const Icon(Icons.star_rounded, size: 11, color: Color(0xFFFFC24B)),
          const SizedBox(width: 3),
          Text(
            rating.toStringAsFixed(1),
            style: const TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w600,
              color: MedeaColors.textPrimary,
            ),
          ),
        ],
      ),
    );
  }
}

String _bottomPill(MediaItem item) {
  if (item.isMovie) {
    return item.isLocal ? 'Local' : 'Cloud';
  }
  return '${item.episodes.length} EP';
}

String _metaLine(MediaItem item) {
  final parts = <String>[
    if (item.year != null) '${item.year}',
    if (item.genres.isNotEmpty) item.genres.first,
  ];
  return parts.isEmpty ? item.libraryId : parts.join(' · ');
}

// ---------------------------------------------------------------------------
// Sidebar: Quick Picks / Top Rated + Mini Schedule
// ---------------------------------------------------------------------------

class _TopRatedSection extends StatelessWidget {
  const _TopRatedSection({
    required this.items,
    required this.s3,
    required this.onOpenItem,
  });

  final List<MediaItem> items;
  final S3Client? s3;
  final ValueChanged<MediaItem> onOpenItem;

  @override
  Widget build(BuildContext context) {
    final topRated = items.where((item) => item.rating != null).toList()
      ..sort((a, b) => b.rating!.compareTo(a.rating!));
    final picks = topRated.take(8).toList(growable: false);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        const SectionHeader(title: 'Top Rated'),
        const SizedBox(height: 12),
        if (picks.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Text(
              'Rate a few titles to see quick picks.',
              style: TextStyle(fontSize: 12, color: MedeaColors.textSecondary),
            ),
          )
        else
          for (var i = 0; i < picks.length; i++)
            _TopRatedRow(
              rank: i + 1,
              item: picks[i],
              s3: s3,
              onTap: () => onOpenItem(picks[i]),
            ),
      ],
    );
  }
}

class _TopRatedRow extends StatelessWidget {
  const _TopRatedRow({
    required this.rank,
    required this.item,
    required this.s3,
    required this.onTap,
  });

  final int rank;
  final MediaItem item;
  final S3Client? s3;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = MedeaTheme.accentOf(context);
    return InkWell(
      borderRadius: BorderRadius.circular(MedeaTheme.radiusSmall),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(
          children: <Widget>[
            SizedBox(
              width: 22,
              child: Text(
                '$rank',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: accent,
                ),
              ),
            ),
            const SizedBox(width: 6),
            SizedBox(
              width: 42,
              height: 60,
              child: S3Image(
                s3: s3,
                objectKey: item.posterKey,
                imageUrl: item.posterUrl,
                cacheWidth: 120,
                borderRadius: BorderRadius.circular(6),
                fallbackIcon: item.isMovie
                    ? Icons.movie_outlined
                    : Icons.tv_outlined,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: MedeaColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Row(
                    children: <Widget>[
                      const Icon(
                        Icons.star_rounded,
                        size: 12,
                        color: Color(0xFFFFC24B),
                      ),
                      const SizedBox(width: 3),
                      Text(
                        item.rating?.toStringAsFixed(1) ?? '—',
                        style: const TextStyle(
                          fontSize: 11,
                          color: MedeaColors.textSecondary,
                        ),
                      ),
                      if (item.year != null) ...<Widget>[
                        const SizedBox(width: 8),
                        Text(
                          '${item.year}',
                          style: const TextStyle(
                            fontSize: 11,
                            color: MedeaColors.textSecondary,
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MiniSchedule extends StatefulWidget {
  const _MiniSchedule({
    required this.entries,
    required this.loading,
    required this.onOpenSchedule,
  });

  final List<ScheduleEntry> entries;
  final bool loading;
  final VoidCallback? onOpenSchedule;

  @override
  State<_MiniSchedule> createState() => _MiniScheduleState();
}

class _MiniScheduleState extends State<_MiniSchedule> {
  static const List<String> _days = <String>[
    'MON',
    'TUE',
    'WED',
    'THU',
    'FRI',
    'SAT',
    'SUN',
  ];

  late int _selected = DateTime.now().weekday - 1;

  DateTime get _weekStart {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    return today.subtract(Duration(days: now.weekday - 1));
  }

  List<ScheduleEntry> _entriesForDay(int index) {
    final dayStart = _weekStart.add(Duration(days: index));
    final dayEnd = dayStart.add(const Duration(days: 1));
    final list = widget.entries.where((entry) {
      final local = entry.airingAt.toLocal();
      return !local.isBefore(dayStart) && local.isBefore(dayEnd);
    }).toList()..sort((a, b) => a.airingAt.compareTo(b.airingAt));
    return list.take(5).toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final accent = MedeaTheme.accentOf(context);
    final dayEntries = _entriesForDay(_selected);
    final todayIndex = DateTime.now().weekday - 1;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SectionHeader(
          title: 'This Week',
          trailingLabel: 'More',
          onTrailingTap: widget.onOpenSchedule,
        ),
        const SizedBox(height: 12),
        Row(
          children: <Widget>[
            for (var i = 0; i < _days.length; i++)
              Expanded(
                child: GestureDetector(
                  onTap: () => setState(() => _selected = i),
                  child: Container(
                    margin: const EdgeInsets.symmetric(horizontal: 2),
                    padding: const EdgeInsets.symmetric(vertical: 7),
                    decoration: BoxDecoration(
                      color: i == _selected
                          ? accent.withValues(alpha: 0.18)
                          : MedeaColors.surface,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: i == _selected
                            ? accent
                            : (i == todayIndex
                                  ? accent.withValues(alpha: 0.4)
                                  : MedeaColors.border),
                      ),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          _days[i],
                          style: TextStyle(
                            fontSize: 9,
                            fontWeight: FontWeight.w700,
                            color: i == _selected
                                ? accent
                                : MedeaColors.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${_weekStart.add(Duration(days: i)).day}',
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: MedeaColors.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 12),
        if (widget.loading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: SizedBox(
              height: 16,
              width: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          )
        else if (dayEntries.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Text(
              'No airings on this day.',
              style: TextStyle(fontSize: 12, color: MedeaColors.textSecondary),
            ),
          )
        else
          for (final entry in dayEntries)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: <Widget>[
                  SizedBox(
                    width: 46,
                    child: Text(
                      _hhmm(entry.airingAt.toLocal()),
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: accent,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      entry.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        color: MedeaColors.textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    entry.episodeNumber == null
                        ? 'Movie'
                        : 'E${entry.episodeNumber}',
                    style: const TextStyle(
                      fontSize: 11,
                      color: MedeaColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Empty / helpers
// ---------------------------------------------------------------------------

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
            const SizedBox(height: 14),
            Text(
              'Your library is empty',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 6),
            const Text(
              'Add a source in Settings, or drop files into a local folder.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: MedeaColors.textSecondary),
            ),
            const SizedBox(height: 18),
            FilledButton.icon(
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

String _formatLabel(MediaItem item) {
  if (item.isMovie) {
    return 'Movie';
  }
  return item.libraryId == 'anime' ? 'Anime' : 'Series';
}

String _mmss(int seconds) {
  final safe = seconds < 0 ? 0 : seconds;
  final minutes = (safe ~/ 60).toString().padLeft(2, '0');
  final secs = (safe % 60).toString().padLeft(2, '0');
  return '$minutes:$secs';
}

String _hhmm(DateTime value) {
  final hour = value.hour.toString().padLeft(2, '0');
  final minute = value.minute.toString().padLeft(2, '0');
  return '$hour:$minute';
}
