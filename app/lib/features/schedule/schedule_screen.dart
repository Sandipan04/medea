import 'package:material_ui/material_ui.dart';

import '../../core/catalog/catalog_models.dart';
import '../../core/metadata/schedule_service.dart';
import '../../core/player/playback_helpers.dart';
import '../../core/player/playback_target.dart';
import '../../core/s3/s3_client.dart';
import '../../core/theme/medea_theme.dart';
import '../../core/theme/s3_image.dart';

/// Unified release schedule browser covering 7 days before through 7 days
/// after today (15 days total).
///
/// Rows are matched against the connected [MediaCatalog] so each airing shows
/// whether it is already playable, aired-but-missing, or not in storage yet.
/// Navigation is delegated through [onOpenItem] / [onPlayTarget] to keep this
/// feature free of any cross-feature imports.
class ScheduleScreen extends StatefulWidget {
  const ScheduleScreen({
    super.key,
    required this.scheduleSource,
    required this.catalog,
    required this.s3,
    required this.onOpenItem,
    required this.onPlayTarget,
    this.tmdbToken,
  });

  final ScheduleDataSource scheduleSource;
  final MediaCatalog catalog;
  final S3Client? s3;
  final ValueChanged<MediaItem> onOpenItem;
  final ValueChanged<PlaybackTarget> onPlayTarget;

  /// TMDB read token forwarded to [scheduleSource]; may be empty.
  final String? tmdbToken;

  @override
  State<ScheduleScreen> createState() => _ScheduleScreenState();
}

enum _TypeFilter {
  all('All'),
  anime('Anime'),
  series('Series'),
  movies('Movies');

  const _TypeFilter(this.label);

  final String label;

  bool matches(ScheduleEntry entry) => switch (this) {
    _TypeFilter.all => true,
    _TypeFilter.anime => entry.libraryType == LibraryType.anime,
    _TypeFilter.series => entry.libraryType == LibraryType.series,
    _TypeFilter.movies => entry.libraryType == LibraryType.movie,
  };
}

class _ScheduleScreenState extends State<ScheduleScreen> {
  _TypeFilter _type = _TypeFilter.all;
  late DateTime _selectedDay;
  late final List<DateTime> _window;

  List<ScheduleEntry> _entries = const <ScheduleEntry>[];
  bool _loading = true;
  bool _error = false;
  int _requestId = 0;

  @override
  void initState() {
    super.initState();
    final today = _today;
    _window = scheduleWindow(today);
    _selectedDay = today;
    _load();
  }

  @override
  void didUpdateWidget(covariant ScheduleScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.scheduleSource, widget.scheduleSource)) {
      _load();
    }
  }

  DateTime get _today {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  bool get _selectedIsToday => _sameDay(_selectedDay, _today);

  static bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  Future<List<ScheduleEntry>> _fetchDay(DateTime day) {
    final source = widget.scheduleSource;
    if (source is ScheduleService) {
      return source.fetchScheduleForDay(day: day, tmdbToken: widget.tmdbToken);
    }
    final start = DateTime.utc(day.year, day.month, day.day);
    return source.fetchSchedule(
      start: start,
      end: start.add(const Duration(days: 1)),
      tmdbToken: widget.tmdbToken,
    );
  }

  Future<void> _load() async {
    final day = _selectedDay;
    final id = ++_requestId;
    setState(() {
      _loading = true;
      _error = false;
    });
    try {
      final entries = await _fetchDay(day);
      if (!mounted || id != _requestId) {
        return;
      }
      setState(() {
        _entries = entries;
        _loading = false;
      });
    } catch (_) {
      if (!mounted || id != _requestId) {
        return;
      }
      setState(() {
        _entries = const <ScheduleEntry>[];
        _loading = false;
        _error = true;
      });
    }
  }

  void _selectDay(DateTime day) {
    if (_sameDay(day, _selectedDay)) {
      return;
    }
    setState(() => _selectedDay = day);
    _load();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 850;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            _buildTopBar(context),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
              child: _DayPillBar(
                days: _window,
                selectedDay: _selectedDay,
                today: _today,
                onSelect: _selectDay,
              ),
            ),
            const SizedBox(height: 4),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _error
                  ? _ScheduleError(onRetry: _load)
                  : _buildDay(context, wide),
            ),
          ],
        );
      },
    );
  }

  Widget _buildTopBar(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 12),
      child: Wrap(
        spacing: 12,
        runSpacing: 10,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: <Widget>[
          _SegmentedToggle<_TypeFilter>(
            selected: _type,
            onSelect: (value) => setState(() => _type = value),
            options: _TypeFilter.values
                .map((filter) => (filter.label, filter))
                .toList(growable: false),
          ),
        ],
      ),
    );
  }

  Widget _buildDay(BuildContext context, bool wide) {
    final dayStart = DateTime.utc(
      _selectedDay.year,
      _selectedDay.month,
      _selectedDay.day,
    );
    final dayEnd = dayStart.add(const Duration(days: 1));
    final now = DateTime.now();
    final isToday = _selectedIsToday;

    final dayEntries = _entries
        .where((entry) {
          final airing = entry.airingAt.toUtc();
          return _type.matches(entry) &&
              !airing.isBefore(dayStart) &&
              airing.isBefore(dayEnd);
        })
        .toList()
      ..sort((a, b) => a.airingAt.compareTo(b.airingAt));

    final slots = _buildSlots(dayEntries, now: now, isToday: isToday);

    if (slots.isEmpty) {
      return const _EmptySchedule(
        icon: Icons.event_available_outlined,
        message: 'No releases scheduled for this day.',
      );
    }

    return ListView.builder(
      padding: EdgeInsets.fromLTRB(wide ? 20 : 12, 10, wide ? 20 : 12, 28),
      itemCount: slots.length,
      itemBuilder: (context, index) {
        final slot = slots[index];
        if (slot.isNow) {
          return const _NowDivider();
        }
        final entry = slot.entry!;
        return _TimelineRow(
          entry: entry,
          availability: slot.availability!,
          wide: wide,
          cardOnLeft: wide && slot.entryIndex.isEven,
          onTap: () => _handleTap(entry),
        );
      },
    );
  }

  List<_TimelineSlot> _buildSlots(
    List<ScheduleEntry> entries, {
    required DateTime now,
    required bool isToday,
  }) {
    final slots = <_TimelineSlot>[];
    var insertedNow = false;
    var entryIndex = 0;
    for (final entry in entries) {
      final local = entry.airingAt.toLocal();
      final aired = local.isBefore(now);
      if (isToday && !insertedNow && local.isAfter(now)) {
        slots.add(const _TimelineSlot.now());
        insertedNow = true;
      }
      slots.add(
        _TimelineSlot.entry(
          entry,
          matchScheduleToCatalog(entry, widget.catalog),
          aired: aired,
          entryIndex: entryIndex,
        ),
      );
      entryIndex++;
    }
    if (isToday && !insertedNow) {
      slots.add(const _TimelineSlot.now());
    }
    return slots;
  }

  void _handleTap(ScheduleEntry entry) {
    final availability = matchScheduleToCatalog(entry, widget.catalog);
    if (!availability.isAvailable) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Not available in your connected storage yet'),
        ),
      );
      return;
    }
    final item = availability.matchedItem!;
    final episode = availability.episode;
    if (episode != null) {
      final target = playbackTargetForEpisode(item, episode);
      if (target != null) {
        widget.onPlayTarget(target);
        return;
      }
    }
    widget.onOpenItem(item);
  }
}

// ---------------------------------------------------------------------------
// Timeline slots / rows
// ---------------------------------------------------------------------------

class _TimelineSlot {
  const _TimelineSlot.now()
    : isNow = true,
      entry = null,
      availability = null,
      aired = false,
      entryIndex = 0;

  _TimelineSlot.entry(
    this.entry,
    this.availability, {
    required this.aired,
    required this.entryIndex,
  }) : isNow = false;

  final bool isNow;
  final ScheduleEntry? entry;
  final ScheduleAvailability? availability;
  final bool aired;
  final int entryIndex;
}

class _TimelineRow extends StatelessWidget {
  const _TimelineRow({
    required this.entry,
    required this.availability,
    required this.wide,
    required this.cardOnLeft,
    required this.onTap,
  });

  final ScheduleEntry entry;
  final ScheduleAvailability availability;
  final bool wide;
  final bool cardOnLeft;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = MedeaTheme.accentOf(context);
    final aired = entry.airingAt.toLocal().isBefore(DateTime.now());
    final time = _hhmm(entry.airingAt.toLocal());

    final card = Opacity(
      opacity: aired ? 0.5 : 1,
      child: _ScheduleCard(
        entry: entry,
        availability: availability,
        s3: null,
        onTap: onTap,
      ),
    );

    if (!wide) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              SizedBox(
                width: 46,
                child: Padding(
                  padding: const EdgeInsets.only(top: 14, right: 6),
                  child: Text(
                    time,
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: aired ? MedeaColors.textSecondary : accent,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              SizedBox(
                width: 9,
                child: _Spine(accent: accent, aired: aired),
              ),
              const SizedBox(width: 10),
              Expanded(child: card),
            ],
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Expanded(
              child: cardOnLeft
                  ? Align(
                      alignment: Alignment.topRight,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 460),
                        child: card,
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
            const SizedBox(width: 28),
            SizedBox(
              width: 9,
              child: _Spine(accent: accent, aired: aired),
            ),
            const SizedBox(width: 28),
            Expanded(
              child: cardOnLeft
                  ? const SizedBox.shrink()
                  : Align(
                      alignment: Alignment.topLeft,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 460),
                        child: card,
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Vertical spine with a top node dot, stretched to the full row height.
class _Spine extends StatelessWidget {
  const _Spine({required this.accent, required this.aired});

  final Color accent;
  final bool aired;

  @override
  Widget build(BuildContext context) {
    final nodeColor = aired ? MedeaColors.textSecondary : accent;
    return Column(
      mainAxisSize: MainAxisSize.max,
      children: <Widget>[
        const SizedBox(height: 15),
        Container(
          width: 9,
          height: 9,
          decoration: BoxDecoration(
            color: nodeColor,
            shape: BoxShape.circle,
            boxShadow: aired
                ? null
                : <BoxShadow>[
                    BoxShadow(
                      color: accent.withValues(alpha: 0.55),
                      blurRadius: 8,
                    ),
                  ],
          ),
        ),
        Expanded(child: Container(width: 2, color: MedeaColors.border)),
      ],
    );
  }
}

class _NowDivider extends StatelessWidget {
  const _NowDivider();

  @override
  Widget build(BuildContext context) {
    final accent = MedeaTheme.accentOf(context);
    final line = Expanded(
      child: Container(height: 1, color: accent.withValues(alpha: 0.4)),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        children: <Widget>[
          line,
          Container(
            margin: const EdgeInsets.symmetric(horizontal: 10),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
            decoration: BoxDecoration(
              color: accent,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Text(
              'NOW',
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w800,
                letterSpacing: 1,
                color: Theme.of(context).colorScheme.onPrimary,
              ),
            ),
          ),
          line,
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Day pills
// ---------------------------------------------------------------------------

class _DayPillBar extends StatefulWidget {
  const _DayPillBar({
    required this.days,
    required this.selectedDay,
    required this.today,
    required this.onSelect,
  });

  final List<DateTime> days;
  final DateTime selectedDay;
  final DateTime today;
  final ValueChanged<DateTime> onSelect;

  @override
  State<_DayPillBar> createState() => _DayPillBarState();
}

class _DayPillBarState extends State<_DayPillBar> {
  static const double _itemWidth = 56;
  static const double _gap = 6;
  static const double _height = 64;

  final ScrollController _controller = ScrollController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _centerToday(animate: false);
      }
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _centerToday({required bool animate}) {
    if (!_controller.hasClients) {
      return;
    }
    final index = widget.days.indexWhere(
      (day) => _sameDay(day, widget.today),
    );
    if (index < 0) {
      return;
    }
    final viewport = _controller.position.viewportDimension;
    final target =
        index * (_itemWidth + _gap) - (viewport - _itemWidth) / 2;
    final clamped = target.clamp(
      _controller.position.minScrollExtent,
      _controller.position.maxScrollExtent,
    );
    if (animate) {
      _controller.animateTo(
        clamped,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOutCubic,
      );
    } else {
      _controller.jumpTo(clamped);
    }
  }

  static bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: _height,
      child: ListView.separated(
        controller: _controller,
        scrollDirection: Axis.horizontal,
        itemCount: widget.days.length,
        separatorBuilder: (_, _) => const SizedBox(width: _gap),
        itemBuilder: (context, index) {
          final day = widget.days[index];
          final isSelected = _sameDay(day, widget.selectedDay);
          final isToday = _sameDay(day, widget.today);
          return _DayPill(
            day: day,
            selected: isSelected,
            today: isToday,
            width: _itemWidth,
            onTap: () => widget.onSelect(day),
          );
        },
      ),
    );
  }
}

class _DayPill extends StatelessWidget {
  const _DayPill({
    required this.day,
    required this.selected,
    required this.today,
    required this.width,
    required this.onTap,
  });

  final DateTime day;
  final bool selected;
  final bool today;
  final double width;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = MedeaTheme.accentOf(context);
    final borderColor = selected
        ? accent
        : (today ? accent.withValues(alpha: 0.4) : MedeaColors.border);
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: width,
        padding: const EdgeInsets.symmetric(vertical: 5),
        decoration: BoxDecoration(
          color: selected
              ? accent.withValues(alpha: 0.18)
              : MedeaColors.surface,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: borderColor),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              today ? 'TODAY' : _weekdayNames[day.weekday - 1].toUpperCase(),
              style: TextStyle(
                fontSize: 9,
                fontWeight: FontWeight.w700,
                color: selected ? accent : MedeaColors.textSecondary,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              '${day.day}',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: selected ? accent : MedeaColors.textPrimary,
              ),
            ),
            Text(
              _monthNames[day.month - 1],
              style: const TextStyle(
                fontSize: 8,
                fontWeight: FontWeight.w500,
                color: MedeaColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Segmented toggle
// ---------------------------------------------------------------------------

class _SegmentedToggle<T> extends StatelessWidget {
  const _SegmentedToggle({
    required this.options,
    required this.selected,
    required this.onSelect,
  });

  final List<(String, T)> options;
  final T selected;
  final ValueChanged<T> onSelect;

  @override
  Widget build(BuildContext context) {
    final accent = MedeaTheme.accentOf(context);
    final onAccent = Theme.of(context).colorScheme.onPrimary;
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: MedeaColors.surface,
        borderRadius: BorderRadius.circular(MedeaTheme.radiusSmall),
        border: Border.all(color: MedeaColors.border),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            for (final option in options)
              GestureDetector(
                onTap: () => onSelect(option.$2),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: option.$2 == selected ? accent : Colors.transparent,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    option.$1,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: option.$2 == selected
                          ? onAccent
                          : MedeaColors.textSecondary,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Schedule card
// ---------------------------------------------------------------------------

class _ScheduleCard extends StatelessWidget {
  const _ScheduleCard({
    required this.entry,
    required this.availability,
    required this.s3,
    required this.onTap,
  });

  final ScheduleEntry entry;
  final ScheduleAvailability availability;
  final S3Client? s3;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final subtitle = <String>[
      entry.format ?? _libraryLabel(entry.libraryType),
      _providerLabel(entry.sourceProvider),
    ].join(' • ');

    return Container(
      decoration: BoxDecoration(
        color: MedeaColors.surface,
        borderRadius: BorderRadius.circular(MedeaTheme.radius),
        border: Border.all(color: MedeaColors.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: S3Image(
                    s3: s3,
                    objectKey: null,
                    imageUrl: entry.posterUrl,
                    cacheWidth: 160,
                    width: 46,
                    height: 66,
                    fallbackIcon: Icons.movie_filter_outlined,
                    semanticLabel: entry.title,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        entry.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          height: 1.25,
                          color: MedeaColors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: <Widget>[
                          _EpisodeBadge(entry: entry),
                          const SizedBox(width: 6),
                          Flexible(
                            child: _AvailabilityPill(
                              availability: availability,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11,
                          color: MedeaColors.textSecondary,
                        ),
                      ),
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

class _EpisodeBadge extends StatelessWidget {
  const _EpisodeBadge({required this.entry});

  final ScheduleEntry entry;

  @override
  Widget build(BuildContext context) {
    final accent = MedeaTheme.accentOf(context);
    final label = entry.episodeNumber == null
        ? 'MOVIE'
        : 'EP ${entry.episodeNumber}';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.3,
          color: accent,
        ),
      ),
    );
  }
}

class _AvailabilityPill extends StatelessWidget {
  const _AvailabilityPill({required this.availability});

  final ScheduleAvailability availability;

  @override
  Widget build(BuildContext context) {
    final Color color = switch (availability.kind) {
      ScheduleAvailabilityKind.available => MedeaColors.success,
      ScheduleAvailabilityKind.airedMissing => const Color(0xFFFFB74D),
      ScheduleAvailabilityKind.notAvailable => MedeaColors.textSecondary,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(
        availability.label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Empty / error states
// ---------------------------------------------------------------------------

class _EmptySchedule extends StatelessWidget {
  const _EmptySchedule({required this.icon, required this.message});

  final IconData icon;
  final String message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, size: 40, color: MedeaColors.textSecondary),
            const SizedBox(height: 12),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 13,
                color: MedeaColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ScheduleError extends StatelessWidget {
  const _ScheduleError({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Icon(
              Icons.cloud_off_rounded,
              size: 40,
              color: MedeaColors.textSecondary,
            ),
            const SizedBox(height: 12),
            const Text(
              "Couldn't load the schedule.",
              style: TextStyle(fontSize: 14, color: MedeaColors.textPrimary),
            ),
            const SizedBox(height: 4),
            const Text(
              'Check your connection and try again.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                color: MedeaColors.textSecondary,
              ),
            ),
            const SizedBox(height: 14),
            OutlinedButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Retry'),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

String _libraryLabel(LibraryType type) => switch (type) {
  LibraryType.movie => 'Movie',
  LibraryType.series => 'Series',
  LibraryType.anime => 'Anime',
};

String _providerLabel(ScheduleProvider provider) =>
    provider == ScheduleProvider.anilist ? 'AniList' : 'TMDB';

const List<String> _monthNames = <String>[
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

const List<String> _weekdayNames = <String>[
  'Mon',
  'Tue',
  'Wed',
  'Thu',
  'Fri',
  'Sat',
  'Sun',
];

String _hhmm(DateTime value) {
  final hour = value.hour.toString().padLeft(2, '0');
  final minute = value.minute.toString().padLeft(2, '0');
  return '$hour:$minute';
}
