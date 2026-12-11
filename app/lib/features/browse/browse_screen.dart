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

/// Filterable catalog with instant search, library/genre filters and sort.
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

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final allItems = widget.catalog.items;
    final genres = collectGenres(allItems);
    final hasLocal = allItems.any(
      (item) => item.sourceType == MediaSourceType.local,
    );
    final hasCloud = allItems.any(
      (item) => item.sourceType == MediaSourceType.rawS3,
    );
    final showSourceFilter = hasLocal && hasCloud;
    final sourceItems = allItems.where((item) {
      return switch (_sourceFilter) {
        _SourceFilter.all => true,
        _SourceFilter.local => item.sourceType == MediaSourceType.local,
        _SourceFilter.cloud => item.sourceType == MediaSourceType.rawS3,
      };
    }).toList(growable: false);
    final items = filterAndSortItems(
      items: sourceItems,
      libraryTypes: _libraryTypes,
      query: _query,
      filter: _filter,
      genre: _genre,
      sort: _sort,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(
            MedeaTheme.pagePadding,
            16,
            MedeaTheme.pagePadding,
            8,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: TextField(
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
                    ),
                  ),
                  const SizedBox(width: 12),
                  _SortDropdown(
                    value: _sort,
                    onChanged: (value) => setState(() => _sort = value),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  for (final filter in BrowseLibraryFilter.values)
                    ChoiceChip(
                      label: Text(filter.label),
                      selected: _filter == filter,
                      showCheckmark: false,
                      onSelected: (_) => setState(() => _filter = filter),
                    ),
                  const SizedBox(width: 4),
                  _GenreDropdown(
                    genres: genres,
                    value: _genre,
                    onChanged: (value) => setState(() => _genre = value),
                  ),
                ],
              ),
              if (showSourceFilter) ...<Widget>[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    for (final source in _SourceFilter.values)
                      ChoiceChip(
                        label: Text(source.label),
                        selected: _sourceFilter == source,
                        showCheckmark: false,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) =>
                            setState(() => _sourceFilter = source),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
        Expanded(
          child: items.isEmpty
              ? _NoResults(query: _query)
              : GridView.builder(
                  padding: const EdgeInsets.fromLTRB(
                    MedeaTheme.pagePadding,
                    8,
                    MedeaTheme.pagePadding,
                    32,
                  ),
                  gridDelegate:
                      const SliverGridDelegateWithMaxCrossAxisExtent(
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
                ),
        ),
      ],
    );
  }

  Map<String, LibraryType> get _libraryTypes {
    return <String, LibraryType>{
      for (final library in widget.catalog.libraries) library.id: library.type,
    };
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
              color: _hovered ? MedeaColors.accent : MedeaColors.border,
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
                      color: MedeaColors.accent,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: const Text(
                      'Details',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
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
