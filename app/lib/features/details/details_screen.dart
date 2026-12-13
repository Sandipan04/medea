import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/catalog/catalog_models.dart';
import '../../core/catalog/item_deletion_service.dart';
import '../../core/catalog/progress_controller.dart';
import '../../core/metadata/metadata_models.dart';
import '../../core/metadata/schedule_service.dart';
import '../../core/player/playback_helpers.dart';
import '../../core/player/playback_target.dart';
import '../../core/s3/s3_client.dart';
import '../../core/theme/medea_theme.dart';
import '../../core/theme/s3_image.dart';
import 'metadata_editor_sheet.dart';

/// Title detail screen: wide backdrop header, metadata, and either a movie file
/// panel or a season/episode browser.
class DetailsScreen extends StatefulWidget {
  const DetailsScreen({
    super.key,
    required this.item,
    required this.s3,
    required this.progressController,
    required this.onPlayTarget,
    this.onSearchMetadata,
    this.onSaveMetadata,
    this.onItemUpdated,
    this.onFetchEpisodeDetails,
    this.scheduleSource,
    this.tmdbToken,
    this.onTransfer,
    this.deletionService,
  });

  final MediaItem item;
  final S3Client? s3;
  final ProgressController progressController;
  final ValueChanged<PlaybackTarget> onPlayTarget;

  /// Optional release-schedule source used for the next-episode banner.
  final ScheduleDataSource? scheduleSource;

  /// TMDB read token forwarded to [scheduleSource].
  final String? tmdbToken;

  /// Resolves external metadata matches for the in-editor re-fetch bar.
  final Future<List<MetadataSearchResult>> Function(
    MetadataProvider provider,
    String query,
    bool isTv,
  )?
  onSearchMetadata;

  /// Persists an edited item to its owning source.
  final Future<MediaItem> Function(MediaItem edited)? onSaveMetadata;

  /// Notifies the shell that an item was edited so it can patch its in-memory
  /// catalog immediately (Home/Browse reflect the new poster without a wait).
  final ValueChanged<MediaItem>? onItemUpdated;

  /// Fetches per-episode metadata (overview / air date / still / runtime) for a
  /// season from TMDB or AniList. When `null`, the fetch action is hidden.
  final Future<List<EpisodeMetadata>> Function(
    MediaItem item,
    int seasonNumber,
  )?
  onFetchEpisodeDetails;

  /// Opens the cross-storage transfer flow for this item. When `null` the
  /// action is hidden.
  final Future<void> Function(MediaItem item)? onTransfer;

  /// Performs source-aware deletion (server admin / local / raw S3). When
  /// `null`, no delete actions are offered.
  final ItemDeletionService? deletionService;

  @override
  State<DetailsScreen> createState() => _DetailsScreenState();
}

class _DetailsScreenState extends State<DetailsScreen> {
  late MediaItem _item;
  int? _season;
  ShowAiringStatus? _airingStatus;
  Timer? _countdownTimer;

  /// Currently selected movie copy; `null` falls back to the primary variant.
  MediaVariant? _movieVariant;
  bool _fetchingEpisodes = false;

  @override
  void initState() {
    super.initState();
    _item = widget.item;
    if (_item.isMovie) {
      if (_item.variants.isNotEmpty) {
        _movieVariant = pickPrimaryVariant(_item.variants);
      }
    } else {
      final next = nextUpEpisode(_item, widget.progressController);
      final grouped = groupBySeason(_item);
      final seasons = grouped.keys.toList()..sort();
      _season = next?.seasonNumber ?? (seasons.isEmpty ? null : seasons.first);
      _loadAiringStatus();
    }
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    super.dispose();
  }

  Future<void> _loadAiringStatus() async {
    final source = widget.scheduleSource;
    if (source == null || _item.isMovie) {
      return;
    }
    try {
      final status = await source.fetchShowAiringStatus(
        _item,
        tmdbToken: widget.tmdbToken,
      );
      if (!mounted) {
        return;
      }
      setState(() => _airingStatus = status);
      _startCountdownTimer();
    } catch (_) {
      // Offline or provider error: fail silently, no banner is shown.
    }
  }

  /// Repaints the countdown banner every 30s while a future airing exists.
  void _startCountdownTimer() {
    _countdownTimer?.cancel();
    final status = _airingStatus;
    if (status == null || !status.hasUpcoming) {
      return;
    }
    _countdownTimer = Timer.periodic(const Duration(seconds: 30), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      final next = status.nextAiringAt;
      if (next == null || !next.isAfter(DateTime.now().toUtc())) {
        timer.cancel();
      }
      setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) {
    final item = _item;

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        leading: IconButton(
          tooltip: 'Back',
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
      ),
      body: AnimatedBuilder(
        animation: widget.progressController,
        builder: (context, _) {
          return CustomScrollView(
            slivers: <Widget>[
              SliverToBoxAdapter(child: _buildHeader(context, item)),
              if (item.isMovie)
                SliverToBoxAdapter(child: _buildMovieSection(item))
              else
                ..._buildSeriesSlivers(item),
              const SliverToBoxAdapter(child: SizedBox(height: 40)),
            ],
          );
        },
      ),
    );
  }

  Widget _buildHeader(BuildContext context, MediaItem item) {
    final textTheme = Theme.of(context).textTheme;
    final hasBackdrop = (item.backdropKey ?? '').isNotEmpty ||
        (item.backdropUrl ?? '').isNotEmpty;
    final imageKey = hasBackdrop ? item.backdropKey : item.posterKey;
    final imageUrl = hasBackdrop ? item.backdropUrl : item.posterUrl;
    final topInset = MediaQuery.paddingOf(context).top + kToolbarHeight + 8;

    return Stack(
      children: <Widget>[
        Positioned.fill(
          child: S3Image(
            s3: widget.s3,
            objectKey: imageKey,
            imageUrl: imageUrl,
            cacheWidth: 1280,
            fallbackIcon: Icons.movie_outlined,
          ),
        ),
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: <Color>[
                  MedeaColors.background.withValues(alpha: 0.55),
                  MedeaColors.background.withValues(alpha: 0.82),
                  MedeaColors.background,
                ],
                stops: const <double>[0.0, 0.55, 1.0],
              ),
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(28, topInset, 28, 28),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= 700;
              final posterWidth = wide ? 196.0 : 128.0;
              final poster = _buildPoster(item, posterWidth);

              final info = Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      item.title,
                      style: wide
                          ? textTheme.headlineMedium
                          : textTheme.headlineSmall,
                    ),
                    if ((item.originalTitle ?? '').isNotEmpty &&
                        item.originalTitle != item.title) ...<Widget>[
                      const SizedBox(height: 6),
                      Text(
                        item.originalTitle!,
                        style: textTheme.bodySmall?.copyWith(
                          fontStyle: FontStyle.italic,
                        ),
                      ),
                    ],
                    const SizedBox(height: 14),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: <Widget>[
                        if (item.year != null) _MetaPill(label: '${item.year}'),
                        if (item.rating != null)
                          _MetaPill(
                            label: item.rating!.toStringAsFixed(1),
                            icon: Icons.star_rounded,
                            iconColor: const Color(0xFFFFC24B),
                          ),
                        _MetaPill(label: _typeLabel(item)),
                        if (!item.isMovie)
                          _MetaPill(label: '${item.episodes.length} episodes'),
                      ],
                    ),
                    if (item.genres.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: <Widget>[
                          for (final genre in item.genres)
                            _GenreChip(label: genre),
                        ],
                      ),
                    ],
                    if (item.overview.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 16),
                      Text(item.overview, style: textTheme.bodyMedium),
                    ],
                    const SizedBox(height: 20),
                    _buildActions(item),
                  ],
                ),
              );

              final posterWidget = Padding(
                padding: EdgeInsets.only(right: wide ? 24 : 0),
                child: poster,
              );

              if (wide) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: <Widget>[posterWidget, info],
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[posterWidget, info],
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildPoster(MediaItem item, double width) {
    return SizedBox(
      width: width,
      height: width * 1.5,
      child: S3Image(
        s3: widget.s3,
        objectKey: item.posterKey,
        imageUrl: item.posterUrl,
        cacheWidth: 320,
        borderRadius: BorderRadius.circular(MedeaTheme.radius),
        fallbackIcon: item.isMovie ? Icons.movie_outlined : Icons.tv_outlined,
      ),
    );
  }

  Widget _buildActions(MediaItem item) {
    final progress = widget.progressController;
    final target = playbackTargetForItem(
      item,
      progress,
      variant: item.isMovie ? _movieVariant : null,
    );
    final resume = target == null ? null : progress.resumePositionFor(target.itemId);
    final primaryLabel = resume != null
        ? 'Resume'
        : (item.isMovie ? 'Play' : 'Play next');

    final movieRecord = item.isMovie ? progress.progressFor(item.id) : null;
    final hasMovieProgress =
        movieRecord != null && movieRecord.positionSec > 0;

    return Wrap(
      spacing: 12,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        FilledButton.icon(
          onPressed: target == null ? null : () => widget.onPlayTarget(target),
          icon: const Icon(Icons.play_arrow_rounded),
          label: Text(primaryLabel),
          style: FilledButton.styleFrom(
            backgroundColor: MedeaColors.accent,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
          ),
        ),
        if (item.isMovie && hasMovieProgress)
          OutlinedButton.icon(
            onPressed: target == null
                ? null
                : () => _startOverMovie(item, target),
            icon: const Icon(Icons.replay_rounded),
            label: const Text('Start Over'),
            style: OutlinedButton.styleFrom(
              foregroundColor: MedeaColors.textPrimary,
              side: const BorderSide(color: MedeaColors.border),
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
            ),
          ),
        if (widget.onSearchMetadata != null && widget.onSaveMetadata != null)
          OutlinedButton.icon(
            onPressed: _editMetadata,
            icon: const Icon(Icons.edit_rounded),
            label: const Text('Edit Metadata'),
            style: OutlinedButton.styleFrom(
              foregroundColor: MedeaColors.textPrimary,
              side: const BorderSide(color: MedeaColors.border),
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
            ),
          ),
        if (widget.onTransfer != null)
          OutlinedButton.icon(
            onPressed: () => widget.onTransfer!(item),
            icon: const Icon(Icons.swap_horiz_rounded),
            label: const Text('Transfer to another storage…'),
            style: OutlinedButton.styleFrom(
              foregroundColor: MedeaColors.textPrimary,
              side: const BorderSide(color: MedeaColors.border),
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
            ),
          ),
        if (widget.deletionService?.canDeleteItem(item) ?? false)
          OutlinedButton.icon(
            onPressed: () => _confirmAndDeleteItem(item),
            icon: const Icon(Icons.delete_outline_rounded),
            label: const Text('Delete Item…'),
            style: OutlinedButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
              side: BorderSide(color: Theme.of(context).colorScheme.error),
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
            ),
          ),
      ],
    );
  }

  Future<void> _confirmAndDeleteItem(MediaItem item) async {
    final service = widget.deletionService;
    if (service == null) {
      return;
    }
    final request = service.describeItem(item);
    final confirmed = await _showDeleteConfirmation(request);
    if (!confirmed || !mounted) {
      return;
    }
    try {
      await service.deleteItem(item);
      if (!mounted) {
        return;
      }
      Navigator.of(context).maybePop();
    } catch (error) {
      _showDeleteError(error);
    }
  }

  Future<void> _confirmAndDeleteEpisode(
    MediaItem item,
    EpisodeItem episode,
  ) async {
    final service = widget.deletionService;
    if (service == null) {
      return;
    }
    final request = service.describeEpisode(item, episode);
    final confirmed = await _showDeleteConfirmation(request);
    if (!confirmed || !mounted) {
      return;
    }
    try {
      await service.deleteEpisode(item, episode);
      if (!mounted) {
        return;
      }
      setState(() {
        _item = _item.copyWith(
          episodes: <EpisodeItem>[
            for (final existing in _item.episodes)
              if (existing.id != episode.id) existing,
          ],
        );
      });
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text('Deleted ${request.title}.')),
      );
    } catch (error) {
      _showDeleteError(error);
    }
  }

  Future<bool> _showDeleteConfirmation(DeleteRequest request) async {
    final files = request.targets.isEmpty
        ? const <String>['(no files recorded for this entry)']
        : request.targets;
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Delete permanently?'),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    'This removes “${request.title}” from '
                    '${request.sourceLabel}. This cannot be undone.',
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Files to remove:',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 6),
                  for (final target in files)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 2),
                      child: Text(
                        '• $target',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                ],
              ),
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.error,
                foregroundColor: Theme.of(context).colorScheme.onError,
              ),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Delete'),
            ),
          ],
        );
      },
    );
    return result ?? false;
  }

  void _showDeleteError(Object error) {
    if (!mounted) {
      return;
    }
    final message = error is DeletionNotAllowedException ||
            error is BucketReadOnlyException
        ? error.toString()
        : 'Delete failed: $error';
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: Theme.of(context).colorScheme.error,
      ),
    );
  }

  Future<void> _editMetadata() async {
    final onSearch = widget.onSearchMetadata;
    final onSave = widget.onSaveMetadata;
    if (onSearch == null || onSave == null) {
      return;
    }
    final saved = await showMetadataEditorSheet(
      context: context,
      item: _item,
      onSearch: onSearch,
      onSave: onSave,
    );
    if (saved != null && mounted) {
      setState(() => _item = saved);
      widget.onItemUpdated?.call(saved);
    }
  }

  Future<void> _startOverMovie(MediaItem item, PlaybackTarget target) async {
    final record = widget.progressController.progressFor(item.id);
    if (record != null && record.durationSec > 0) {
      await widget.progressController.updateProgress(
        itemId: item.id,
        positionSec: 0,
        durationSec: record.durationSec,
        forceSync: true,
      );
    }
    widget.onPlayTarget(target);
  }

  /// Fetches per-episode metadata for the selected season (TMDB / AniList),
  /// merges it into the local episode list, and persists the result.
  Future<void> _fetchEpisodeInfo() async {
    final callback = widget.onFetchEpisodeDetails;
    final season = _season;
    if (callback == null || _item.isMovie || season == null) {
      return;
    }
    setState(() => _fetchingEpisodes = true);
    try {
      final metadata = await callback(_item, season);
      if (!mounted) {
        return;
      }
      if (metadata.isEmpty) {
        setState(() => _fetchingEpisodes = false);
        _showSnack('No episode details found for season $season.');
        return;
      }
      final byKey = <String, EpisodeMetadata>{
        for (final entry in metadata)
          '${entry.seasonNumber}:${entry.episodeNumber}': entry,
      };
      final episodes = <EpisodeItem>[
        for (final episode in _item.episodes)
          _applyEpisodeMetadata(
            episode,
            byKey['${episode.seasonNumber}:${episode.episodeNumber}'],
          ),
      ];
      final updated = _item.copyWith(episodes: episodes);
      setState(() {
        _item = updated;
        _fetchingEpisodes = false;
      });
      widget.onItemUpdated?.call(updated);

      final save = widget.onSaveMetadata;
      if (save != null) {
        try {
          final saved = await save(updated);
          if (mounted) {
            setState(() => _item = saved);
            widget.onItemUpdated?.call(saved);
          }
        } catch (_) {
          // Persisting is best effort; the in-memory update still applies.
        }
      }
      if (mounted) {
        _showSnack('Episode details updated for season $season.');
      }
    } catch (error) {
      if (mounted) {
        setState(() => _fetchingEpisodes = false);
        _showSnack('Could not fetch episode details: $error');
      }
    }
  }

  EpisodeItem _applyEpisodeMetadata(
    EpisodeItem episode,
    EpisodeMetadata? metadata,
  ) {
    if (metadata == null) {
      return episode;
    }
    final title = metadata.title;
    final overview = metadata.overview;
    return episode.copyWith(
      title: (title != null && title.trim().isNotEmpty) ? title : episode.title,
      overview: (overview != null && overview.trim().isNotEmpty)
          ? overview
          : episode.overview,
      airDate: (metadata.airDate != null && metadata.airDate!.isNotEmpty)
          ? metadata.airDate
          : episode.airDate,
      stillUrl: (metadata.stillUrl != null && metadata.stillUrl!.isNotEmpty)
          ? metadata.stillUrl
          : episode.stillUrl,
      runtimeMin: metadata.runtimeMin ?? episode.runtimeMin,
    );
  }

  void _showSnack(String message) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  Widget _buildMovieSection(MediaItem item) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 4, 28, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (item.variants.length > 1) ...<Widget>[
            _buildVariantSelector(
              variants: item.variants,
              selected: _movieVariant,
              onSelected: (variant) => setState(() => _movieVariant = variant),
            ),
            const SizedBox(height: 16),
          ],
          Text('File', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 12),
          Container(
            decoration: BoxDecoration(
              color: MedeaColors.surface,
              borderRadius: BorderRadius.circular(MedeaTheme.radius),
              border: Border.all(color: MedeaColors.border),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Column(
              children: <Widget>[
                _InfoRow(label: 'File name', value: item.fileName ?? '―'),
                _InfoRow(label: 'Size', value: formatBytes(item.sizeBytes)),
                _InfoRow(
                  label: 'Subtitle tracks',
                  value: '${item.subtitles.length}',
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Compact `Source / Version` selector shown when a title has more than one
  /// playable copy.
  Widget _buildVariantSelector({
    required List<MediaVariant> variants,
    required MediaVariant? selected,
    required ValueChanged<MediaVariant> onSelected,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          'Source / Version',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            for (final variant in orderedVariants(variants))
              ChoiceChip(
                label: Text(variant.displayLabel),
                showCheckmark: false,
                selected: variant.identity == selected?.identity,
                onSelected: (_) => onSelected(variant),
              ),
          ],
        ),
      ],
    );
  }

  List<Widget> _buildSeriesSlivers(MediaItem item) {
    final banner = _buildAiringBanner(item);
    final grouped = groupBySeason(item);
    final seasons = grouped.keys.toList()..sort();
    if (seasons.isEmpty) {
      return <Widget>[
        if (banner != null)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(28, 4, 28, 12),
              child: banner,
            ),
          ),
        const SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.all(28),
            child: Text(
              'No episodes have been uploaded yet.',
              style: TextStyle(color: MedeaColors.textSecondary),
            ),
          ),
        ),
      ];
    }

    final season = seasons.contains(_season) ? _season! : seasons.first;
    final episodes = grouped[season] ?? const <EpisodeItem>[];

    return <Widget>[
      if (banner != null)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(28, 4, 28, 12),
            child: banner,
          ),
        ),
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(28, 4, 28, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Text('Episodes', style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(width: 8),
                  Text(
                    '${episodes.length} in season',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const Spacer(),
                  if (widget.onFetchEpisodeDetails != null)
                    TextButton.icon(
                      onPressed: _fetchingEpisodes ? null : _fetchEpisodeInfo,
                      icon: _fetchingEpisodes
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.travel_explore_rounded, size: 18),
                      label: const Text('Fetch Episode Info'),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: <Widget>[
                    for (final value in seasons)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: Text('Season $value'),
                          selected: value == season,
                          showCheckmark: false,
                          onSelected: (_) => setState(() => _season = value),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 28),
        sliver: SliverList.builder(
          itemCount: episodes.length,
          itemBuilder: (context, index) {
            final episode = episodes[index];
            return Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _EpisodeRow(
                item: item,
                episode: episode,
                record: widget.progressController.progressFor(episode.id),
                onPlayTarget: widget.onPlayTarget,
                s3: widget.s3,
                onDelete:
                    (widget.deletionService?.canDeleteEpisode(item, episode) ??
                        false)
                    ? () => _confirmAndDeleteEpisode(item, episode)
                    : null,
              ),
            );
          },
        ),
      ),
    ];
  }

  /// Builds the airing status banner (countdown or missing-episode) for the
  /// title, or `null` when there is nothing to show.
  Widget? _buildAiringBanner(MediaItem item) {
    final status = _airingStatus;
    if (status == null) {
      return null;
    }
    final now = DateTime.now().toUtc();
    final nextAt = status.nextAiringAt;
    final nextEpisode = status.nextEpisodeNumber;

    if (nextAt != null && nextEpisode != null && nextAt.isAfter(now)) {
      return _AiringBanner(
        icon: Icons.schedule_rounded,
        accent: true,
        message:
            'Episode $nextEpisode airs in '
            '${formatAiringCountdown(nextAt.difference(now))}',
      );
    }

    if (isAiredEpisodeMissing(status, item.episodes)) {
      final lastAt = status.lastAiredAt;
      final when = lastAt == null
          ? ''
          : ' ${formatAiredAgo(now.difference(lastAt))}';
      return _AiringBanner(
        icon: Icons.info_outline_rounded,
        accent: false,
        message:
            'Episode ${status.lastAiredEpisodeNumber} aired$when '
            '— not yet in your storage',
      );
    }

    return null;
  }

  static String _typeLabel(MediaItem item) {
    if (item.isMovie) {
      return 'Movie';
    }
    return item.libraryId == 'anime' ? 'Anime' : 'Series';
  }
}

/// A slim banner above the episode list for next-episode countdowns and
/// missing-aired-episode notices.
class _AiringBanner extends StatelessWidget {
  const _AiringBanner({
    required this.icon,
    required this.accent,
    required this.message,
  });

  final IconData icon;

  /// Accent-tinted (upcoming) when `true`, muted amber (missing) otherwise.
  final bool accent;
  final String message;

  @override
  Widget build(BuildContext context) {
    final color = accent
        ? MedeaTheme.accentOf(context)
        : const Color(0xFFFFB74D);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(MedeaTheme.radius),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: <Widget>[
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _EpisodeRow extends StatefulWidget {
  const _EpisodeRow({
    required this.item,
    required this.episode,
    required this.record,
    required this.onPlayTarget,
    this.onDelete,
    this.s3,
  });

  final MediaItem item;
  final EpisodeItem episode;
  final WatchProgress? record;
  final ValueChanged<PlaybackTarget> onPlayTarget;

  /// When non-null, shows a delete affordance for this episode.
  final VoidCallback? onDelete;

  /// S3 client used to resolve the episode still image.
  final S3Client? s3;

  @override
  State<_EpisodeRow> createState() => _EpisodeRowState();
}

class _EpisodeRowState extends State<_EpisodeRow> {
  MediaVariant? _selectedVariant;
  bool _overviewExpanded = false;

  @override
  void initState() {
    super.initState();
    if (widget.episode.variants.length > 1) {
      _selectedVariant = pickPrimaryVariant(widget.episode.variants);
    }
  }

  static String _formatAirDate(String value) {
    final parsed = DateTime.tryParse(value);
    if (parsed == null) {
      return value;
    }
    final month = parsed.month.toString().padLeft(2, '0');
    final day = parsed.day.toString().padLeft(2, '0');
    return '${parsed.year}-$month-$day';
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final episode = widget.episode;
    final record = widget.record;
    final watched = record?.completed ?? false;
    final started =
        record != null && !record.completed && record.positionSec >= 10;
    final target = playbackTargetForEpisode(
      widget.item,
      episode,
      variant: _selectedVariant,
    );

    final meta = <String>[
      episodeCode(episode),
      if (episode.airDate != null && episode.airDate!.isNotEmpty)
        _formatAirDate(episode.airDate!),
      if (episode.runtimeMin != null && episode.runtimeMin! > 0)
        '${episode.runtimeMin}m'
      else
        formatDuration(episode.durationSec),
      formatBytes(episode.sizeBytes),
      if (episode.allSubtitleTracks.isNotEmpty)
        '${episode.allSubtitleTracks.length} '
            'subtitle${episode.allSubtitleTracks.length == 1 ? '' : 's'}',
    ].join(' · ');

    final hasStill = episode.stillUrl != null && episode.stillUrl!.isNotEmpty;
    final hasOverview = episode.overview.trim().isNotEmpty;

    return Material(
      color: MedeaColors.surface,
      borderRadius: BorderRadius.circular(MedeaTheme.radiusSmall),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: target == null ? null : () => widget.onPlayTarget(target),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              SizedBox(
                width: 88,
                height: 50,
                child: hasStill
                    ? S3Image(
                        s3: widget.s3,
                        objectKey: episode.stillUrl,
                        cacheWidth: 240,
                        width: 88,
                        height: 50,
                        fit: BoxFit.cover,
                        borderRadius: BorderRadius.circular(
                          MedeaTheme.radiusSmall,
                        ),
                        fallbackIcon: Icons.movie_outlined,
                      )
                    : Container(
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: MedeaColors.surfaceHigh,
                          borderRadius: BorderRadius.circular(
                            MedeaTheme.radiusSmall,
                          ),
                        ),
                        child: Text(
                          'E${episode.episodeNumber.toString().padLeft(2, '0')}',
                          style: textTheme.titleMedium?.copyWith(
                            color: MedeaColors.textPrimary,
                          ),
                        ),
                      ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      episode.title.isEmpty
                          ? 'Episode ${episode.episodeNumber}'
                          : episode.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.titleMedium,
                    ),
                    const SizedBox(height: 3),
                    Text(
                      meta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.bodySmall,
                    ),
                    if (hasOverview) ...<Widget>[
                      const SizedBox(height: 6),
                      Text(
                        episode.overview,
                        maxLines: _overviewExpanded ? null : 2,
                        overflow: _overviewExpanded
                            ? TextOverflow.visible
                            : TextOverflow.ellipsis,
                        style: textTheme.bodySmall?.copyWith(
                          color: MedeaColors.textSecondary,
                          height: 1.35,
                        ),
                      ),
                      if (episode.overview.length > 120)
                        GestureDetector(
                          onTap: () => setState(
                            () => _overviewExpanded = !_overviewExpanded,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(
                              _overviewExpanded ? 'Show less' : 'Show more',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: MedeaTheme.accentOf(context),
                              ),
                            ),
                          ),
                        ),
                    ],
                    if (episode.variants.length > 1) ...<Widget>[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: <Widget>[
                          for (final variant in orderedVariants(
                            episode.variants,
                          ))
                            ChoiceChip(
                              label: Text(variant.displayLabel),
                              selected:
                                  variant.identity ==
                                  _selectedVariant?.identity,
                              showCheckmark: false,
                              visualDensity: VisualDensity.compact,
                              onSelected: (_) =>
                                  setState(() => _selectedVariant = variant),
                            ),
                        ],
                      ),
                    ],
                    if (started) ...<Widget>[
                      const SizedBox(height: 8),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: LinearProgressIndicator(
                          value: record.fraction,
                          minHeight: 4,
                          backgroundColor: MedeaColors.border,
                          valueColor: const AlwaysStoppedAnimation<Color>(
                            MedeaColors.accent,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 10),
              if (widget.onDelete != null)
                IconButton(
                  tooltip: 'Delete episode',
                  onPressed: widget.onDelete,
                  icon: Icon(
                    Icons.delete_outline_rounded,
                    color: Theme.of(context).colorScheme.error,
                  ),
                ),
              Icon(
                watched
                    ? Icons.check_circle_rounded
                    : Icons.play_circle_outline_rounded,
                color: watched
                    ? MedeaColors.success
                    : MedeaColors.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MetaPill extends StatelessWidget {
  const _MetaPill({required this.label, this.icon, this.iconColor});

  final String label;
  final IconData? icon;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: MedeaColors.surface,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: MedeaColors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (icon != null) ...<Widget>[
            Icon(icon, size: 14, color: iconColor),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: MedeaColors.textPrimary,
            ),
          ),
        ],
      ),
    );
  }
}

class _GenreChip extends StatelessWidget {
  const _GenreChip({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: MedeaColors.accentSoft,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: MedeaColors.accent.withValues(alpha: 0.35)),
      ),
      child: Text(
        label,
        style: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w500,
          color: MedeaColors.textPrimary,
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 130,
            child: Text(
              label,
              style: textTheme.bodySmall?.copyWith(color: MedeaColors.textSecondary),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: textTheme.bodyMedium,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}
