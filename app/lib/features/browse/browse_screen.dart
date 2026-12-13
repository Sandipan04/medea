import 'package:material_ui/material_ui.dart';

import '../../core/catalog/catalog_models.dart';
import '../../core/s3/s3_client.dart';
import '../../core/sources/source_models.dart';
import '../../core/theme/medea_theme.dart';
import '../../core/theme/s3_image.dart';
import 'browse_filter.dart';

/// Source-scoped filter for the browse grid.
enum _SourceFilter {
  all('All'),
  local('Local'),
  cloud('Cloud');

  const _SourceFilter(this.label);

  final String label;
}

/// Filterable catalog with instant search, a collapsible desktop filter rail,
/// and a mobile filter bottom sheet.
class BrowseScreen extends StatefulWidget {
  const BrowseScreen({
    super.key,
    required this.catalog,
    required this.s3,
    required this.onOpenItem,
  });

  final MediaCatalog catalog;
  final S3Client? s3;
  final ValueChanged<MediaItem> onOpenItem;

  @override
  State<BrowseScreen> createState() => _BrowseScreenState();
}

class _BrowseScreenState extends State<BrowseScreen> {
  final TextEditingController _searchController = TextEditingController();

  String _query = '';
  BrowseLibraryFilter _filter = BrowseLibraryFilter.all;
  String? _genre;
  BrowseSortOption _sort = BrowseSortOption.recentlyAdded;
  _SourceFilter _sourceFilter = _SourceFilter.all;
  bool _sidebarOpen = true;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  List<MediaItem> _visibleItems({
    required bool showSourceFilter,
  }) {
    final allItems = widget.catalog.items;
    final sourceItems = showSourceFilter
        ? allItems.where((item) {
            return switch (_sourceFilter) {
              _SourceFilter.all => true,
              _SourceFilter.local => item.sourceType == MediaSourceType.local,
              _SourceFilter.cloud =>
                item.sourceType == MediaSourceType.rawS3 ||
                    item.sourceType == MediaSourceType.medeaServer,
            };
          }).toList(growable: false)
        : allItems;
    return filterAndSortItems(
      items: sourceItems,
      libraryTypes: _libraryTypes,
      query: _query,
      filter: _filter,
      genre: _genre,
      sort: _sort,
    );
  }

  bool get _hasLocal =>
      widget.catalog.items.any((item) => item.sourceType == MediaSourceType.local);

  bool get _hasCloud => widget.catalog.items.any(
    (item) =>
        item.sourceType == MediaSourceType.rawS3 ||
        item.sourceType == MediaSourceType.medeaServer,
  );

  @override
  Widget build(BuildContext context) {
    final showSourceFilter = _hasLocal && _hasCloud;
    final items = _visibleItems(showSourceFilter: showSourceFilter);
    final genres = collectGenres(widget.catalog.items);

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 900;
        if (wide) {
          return _buildDesktop(
            context,
            items: items,
            genres: genres,
            showSourceFilter: showSourceFilter,
          );
        }
        return _buildMobile(
          context,
          items: items,
          genres: genres,
          showSourceFilter: showSourceFilter,
        );
      },
    );
  }

  Widget _buildDesktop(
    BuildContext context, {
    required List<MediaItem> items,
    required List<String> genres,
    required bool showSourceFilter,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (_sidebarOpen)
          SizedBox(
            width: 210,
            child: DecoratedBox(
              decoration: const BoxDecoration(
                color: MedeaColors.surface,
                border: Border(right: BorderSide(color: MedeaColors.border)),
              ),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 18, 16, 24),
                child: _FilterPanel(
                  showSourceFilter: showSourceFilter,
                  source: _sourceFilter,
                  onSource: (value) => setState(() => _sourceFilter = value),
                  library: _filter,
                  onLibrary: (value) => setState(() => _filter = value),
                  genres: genres,
                  genre: _genre,
                  onGenre: (value) => setState(() => _genre = value),
                  sort: _sort,
                  onSort: (value) => setState(() => _sort = value),
                ),
              ),
            ),
          ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  MedeaTheme.pagePadding,
                  16,
                  MedeaTheme.pagePadding,
                  8,
                ),
                child: Row(
                  children: <Widget>[
                    IconButton(
                      tooltip: _sidebarOpen ? 'Hide filters' : 'Show filters',
                      icon: Icon(
                        _sidebarOpen
                            ? Icons.filter_list_off_rounded
                            : Icons.filter_list_rounded,
                      ),
                      onPressed: () =>
                          setState(() => _sidebarOpen = !_sidebarOpen),
                    ),
                    const SizedBox(width: 4),
                    Expanded(child: _buildSearchField()),
                    const SizedBox(width: 12),
                    _GenreDropdown(
                      genres: genres,
                      value: _genre,
                      onChanged: (value) => setState(() => _genre = value),
                    ),
                    const SizedBox(width: 12),
                    _SortDropdown(
                      value: _sort,
                      onChanged: (value) => setState(() => _sort = value),
                    ),
                  ],
                ),
              ),
              _buildCountHeader(context, items.length),
              Expanded(child: _buildGrid(context, items, showSourceFilter)),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildMobile(
    BuildContext context, {
    required List<MediaItem> items,
    required List<String> genres,
    required bool showSourceFilter,
  }) {
    final activeCount = _activeFilterCount(showSourceFilter);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(
            MedeaTheme.pagePadding,
            14,
            MedeaTheme.pagePadding,
            8,
          ),
          child: Row(
            children: <Widget>[
              Expanded(child: _buildSearchField()),
              const SizedBox(width: 10),
              OutlinedButton.icon(
                onPressed: () => _openFiltersSheet(
                  context,
                  genres: genres,
                  showSourceFilter: showSourceFilter,
                ),
                icon: const Icon(Icons.tune_rounded, size: 18),
                label: Text(
                  activeCount == 0 ? 'Filters' : 'Filters ($activeCount)',
                ),
                style: OutlinedButton.styleFrom(
                  foregroundColor: MedeaColors.textPrimary,
                  side: const BorderSide(color: MedeaColors.border),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 14,
                  ),
                ),
              ),
            ],
          ),
        ),
        _buildCountHeader(context, items.length),
        Expanded(child: _buildGrid(context, items, showSourceFilter)),
      ],
    );
  }

  Widget _buildSearchField() {
    return TextField(
      controller: _searchController,
      onChanged: (value) => setState(() => _query = value),
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        hintText: 'Search titles, original titles, genres…',
        prefixIcon: const Icon(
          Icons.search_rounded,
          color: MedeaColors.textSecondary,
        ),
        suffixIcon: _query.isEmpty
            ? null
            : IconButton(
                tooltip: 'Clear',
                icon: const Icon(Icons.close_rounded, size: 18),
                onPressed: () {
                  _searchController.clear();
                  setState(() => _query = '');
                },
              ),
      ),
    );
  }

  Widget _buildCountHeader(BuildContext context, int count) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        MedeaTheme.pagePadding,
        4,
        MedeaTheme.pagePadding,
        10,
      ),
      child: Text(
        '$count title${count == 1 ? '' : 's'}',
        style: Theme.of(context).textTheme.bodySmall,
      ),
    );
  }

  Widget _buildGrid(
    BuildContext context,
    List<MediaItem> items,
    bool showSourceFilter,
  ) {
    if (items.isEmpty) {
      return _NoResults(query: _query);
    }
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(
        MedeaTheme.pagePadding,
        4,
        MedeaTheme.pagePadding,
        32,
      ),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 185,
        mainAxisSpacing: 16,
        crossAxisSpacing: 14,
        childAspectRatio: 2 / 3,
      ),
      itemCount: items.length,
      itemBuilder: (context, index) {
        final item = items[index];
        return _BrowsePosterCard(
          item: item,
          s3: widget.s3,
          showSourceBadge: showSourceFilter,
          onTap: () => widget.onOpenItem(item),
        );
      },
    );
  }

  int _activeFilterCount(bool showSourceFilter) {
    var count = 0;
    if (showSourceFilter && _sourceFilter != _SourceFilter.all) {
      count++;
    }
    if (_filter != BrowseLibraryFilter.all) {
      count++;
    }
    if (_genre != null) {
      count++;
    }
    if (_sort != BrowseSortOption.recentlyAdded) {
      count++;
    }
    return count;
  }

  Future<void> _openFiltersSheet(
    BuildContext context, {
    required List<String> genres,
    required bool showSourceFilter,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      backgroundColor: MedeaColors.surfaceHigh,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (sheetContext) {
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.7,
          minChildSize: 0.4,
          maxChildSize: 0.92,
          builder: (context, scrollController) {
            return SafeArea(
              top: false,
              child: Column(
                children: <Widget>[
                  const SizedBox(height: 10),
                  Container(
                    width: 42,
                    height: 4,
                    decoration: BoxDecoration(
                      color: MedeaColors.border,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 14, 12, 6),
                    child: Row(
                      children: <Widget>[
                        Text(
                          'Filters',
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                        const Spacer(),
                        TextButton(
                          onPressed: () {
                            setState(() {
                              _filter = BrowseLibraryFilter.all;
                              _genre = null;
                              _sort = BrowseSortOption.recentlyAdded;
                              _sourceFilter = _SourceFilter.all;
                            });
                          },
                          child: const Text('Reset'),
                        ),
                        IconButton(
                          tooltip: 'Close',
                          icon: const Icon(Icons.close_rounded),
                          onPressed: () => Navigator.of(sheetContext).pop(),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  Expanded(
                    child: SingleChildScrollView(
                      controller: scrollController,
                      padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                      child: _FilterPanel(
                        showSourceFilter: showSourceFilter,
                        source: _sourceFilter,
                        onSource: (value) =>
                            setState(() => _sourceFilter = value),
                        library: _filter,
                        onLibrary: (value) => setState(() => _filter = value),
                        genres: genres,
                        genre: _genre,
                        onGenre: (value) => setState(() => _genre = value),
                        sort: _sort,
                        onSort: (value) => setState(() => _sort = value),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Map<String, LibraryType> get _libraryTypes {
    return <String, LibraryType>{
      for (final library in widget.catalog.libraries) library.id: library.type,
    };
  }
}

/// Stacked filter groups shared by the desktop rail and the mobile sheet.
class _FilterPanel extends StatelessWidget {
  const _FilterPanel({
    required this.showSourceFilter,
    required this.source,
    required this.onSource,
    required this.library,
    required this.onLibrary,
    required this.genres,
    required this.genre,
    required this.onGenre,
    required this.sort,
    required this.onSort,
  });

  final bool showSourceFilter;
  final _SourceFilter source;
  final ValueChanged<_SourceFilter> onSource;
  final BrowseLibraryFilter library;
  final ValueChanged<BrowseLibraryFilter> onLibrary;
  final List<String> genres;
  final String? genre;
  final ValueChanged<String?> onGenre;
  final BrowseSortOption sort;
  final ValueChanged<BrowseSortOption> onSort;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (showSourceFilter) ...<Widget>[
          _groupLabel('Source'),
          _chipWrap<_SourceFilter>(
            values: _SourceFilter.values,
            selected: source,
            labelOf: (value) => value.label,
            onSelected: onSource,
          ),
          const SizedBox(height: 18),
        ],
        _groupLabel('Library'),
        _chipWrap<BrowseLibraryFilter>(
          values: BrowseLibraryFilter.values,
          selected: library,
          labelOf: (value) => value.label,
          onSelected: onLibrary,
        ),
        const SizedBox(height: 18),
        _groupLabel('Genre'),
        _genreChips(context),
        const SizedBox(height: 18),
        _groupLabel('Sort By'),
        _chipWrap<BrowseSortOption>(
          values: BrowseSortOption.values,
          selected: sort,
          labelOf: (value) => value.label,
          onSelected: onSort,
        ),
      ],
    );
  }

  Widget _genreChips(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: <Widget>[
        _FilterChip(
          label: 'All',
          selected: genre == null,
          onTap: () => onGenre(null),
        ),
        for (final value in genres)
          _FilterChip(
            label: value,
            selected: genre == value,
            onTap: () => onGenre(value),
          ),
      ],
    );
  }

  Widget _chipWrap<T>({
    required List<T> values,
    required T selected,
    required String Function(T) labelOf,
    required ValueChanged<T> onSelected,
  }) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: <Widget>[
        for (final value in values)
          _FilterChip(
            label: labelOf(value),
            selected: value == selected,
            onTap: () => onSelected(value),
          ),
      ],
    );
  }

  Widget _groupLabel(String label) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Text(
        label.toUpperCase(),
        style: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.8,
          color: MedeaColors.textSecondary,
        ),
      ),
    );
  }
}

/// Small selectable pill used inside the filter panel.
class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = MedeaTheme.accentOf(context);
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? accent : MedeaColors.surface,
          borderRadius: BorderRadius.circular(MedeaTheme.radiusSmall),
          border: Border.all(
            color: selected ? accent : MedeaColors.border,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: selected
                ? Theme.of(context).colorScheme.onPrimary
                : MedeaColors.textSecondary,
          ),
        ),
      ),
    );
  }
}

class _SortDropdown extends StatelessWidget {
  const _SortDropdown({required this.value, required this.onChanged});

  final BrowseSortOption value;
  final ValueChanged<BrowseSortOption> onChanged;

  @override
  Widget build(BuildContext context) {
    return _DropdownShell(
      child: DropdownButtonHideUnderline(
        child: DropdownButton<BrowseSortOption>(
          value: value,
          isDense: true,
          dropdownColor: MedeaColors.surfaceHigh,
          icon: const Icon(
            Icons.unfold_more_rounded,
            size: 18,
            color: MedeaColors.textSecondary,
          ),
          style: const TextStyle(
            fontSize: 13,
            color: MedeaColors.textPrimary,
            fontWeight: FontWeight.w500,
          ),
          items: <DropdownMenuItem<BrowseSortOption>>[
            for (final option in BrowseSortOption.values)
              DropdownMenuItem<BrowseSortOption>(
                value: option,
                child: Text(option.label),
              ),
          ],
          onChanged: (next) {
            if (next != null) {
              onChanged(next);
            }
          },
        ),
      ),
    );
  }
}

class _GenreDropdown extends StatelessWidget {
  const _GenreDropdown({
    required this.genres,
    required this.value,
    required this.onChanged,
  });

  final List<String> genres;
  final String? value;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    return _DropdownShell(
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: value ?? '',
          isDense: true,
          dropdownColor: MedeaColors.surfaceHigh,
          icon: const Icon(
            Icons.unfold_more_rounded,
            size: 18,
            color: MedeaColors.textSecondary,
          ),
          style: const TextStyle(
            fontSize: 13,
            color: MedeaColors.textPrimary,
            fontWeight: FontWeight.w500,
          ),
          items: <DropdownMenuItem<String>>[
            const DropdownMenuItem<String>(
              value: '',
              child: Text('All genres'),
            ),
            for (final genre in genres)
              DropdownMenuItem<String>(value: genre, child: Text(genre)),
          ],
          onChanged: (next) => onChanged(
            (next == null || next.isEmpty) ? null : next,
          ),
        ),
      ),
    );
  }
}

class _DropdownShell extends StatelessWidget {
  const _DropdownShell({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: MedeaColors.surface,
        borderRadius: BorderRadius.circular(MedeaTheme.radiusSmall),
        border: Border.all(color: MedeaColors.border),
      ),
      child: child,
    );
  }
}

class _BrowsePosterCard extends StatefulWidget {
  const _BrowsePosterCard({
    required this.item,
    required this.s3,
    required this.onTap,
    this.showSourceBadge = false,
  });

  final MediaItem item;
  final S3Client? s3;
  final VoidCallback onTap;

  /// When true a small local/cloud glyph is shown next to the meta line.
  final bool showSourceBadge;

  @override
  State<_BrowsePosterCard> createState() => _BrowsePosterCardState();
}

class _BrowsePosterCardState extends State<_BrowsePosterCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final textTheme = Theme.of(context).textTheme;
    final accent = MedeaTheme.accentOf(context);

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          decoration: BoxDecoration(
            color: MedeaColors.surface,
            borderRadius: BorderRadius.circular(MedeaTheme.radius),
            border: Border.all(
              color: _hovered ? accent : MedeaColors.border,
              width: _hovered ? 1.5 : 1,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              S3Image(
                s3: widget.s3,
                objectKey: item.posterKey,
                imageUrl: item.posterUrl,
                cacheWidth: 300,
                fallbackIcon: item.isMovie
                    ? Icons.movie_outlined
                    : Icons.tv_outlined,
              ),
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: <Color>[
                        Colors.transparent,
                        MedeaColors.background.withValues(alpha: 0.94),
                      ],
                      stops: const <double>[0.5, 1.0],
                    ),
                  ),
                ),
              ),
              Positioned(
                top: 10,
                left: 10,
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 140),
                  opacity: _hovered ? 1 : 0,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: accent,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      'Details',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: Theme.of(context).colorScheme.onPrimary,
                      ),
                    ),
                  ),
                ),
              ),
              if (item.rating != null)
                Positioned(
                  top: 10,
                  right: 10,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: MedeaColors.background.withValues(alpha: 0.75),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: MedeaColors.border),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        const Icon(
                          Icons.star_rounded,
                          size: 12,
                          color: Color(0xFFFFC24B),
                        ),
                        const SizedBox(width: 3),
                        Text(
                          item.rating!.toStringAsFixed(1),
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
                    const SizedBox(height: 3),
                    if (widget.showSourceBadge)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Icon(
                            item.isLocal
                                ? Icons.folder_outlined
                                : Icons.cloud_outlined,
                            size: 11,
                            color: MedeaColors.textSecondary,
                          ),
                          const SizedBox(width: 3),
                          Flexible(
                            child: Text(
                              _metaLine(item),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: textTheme.bodySmall?.copyWith(
                                fontSize: 11,
                              ),
                            ),
                          ),
                        ],
                      )
                    else
                      Text(
                        _metaLine(item),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.bodySmall?.copyWith(fontSize: 11),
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

  static String _metaLine(MediaItem item) {
    final parts = <String>[
      if (item.year != null) '${item.year}',
      if (!item.isMovie) '${item.episodes.length} ep',
    ];
    return parts.isEmpty ? item.libraryId : parts.join(' · ');
  }
}

class _NoResults extends StatelessWidget {
  const _NoResults({required this.query});

  final String query;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Icon(
              Icons.search_off_rounded,
              size: 44,
              color: MedeaColors.textSecondary,
            ),
            const SizedBox(height: 12),
            Text('No titles found', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(
              query.isEmpty
                  ? 'Try a different genre or library filter.'
                  : 'Nothing matches "$query".',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}
