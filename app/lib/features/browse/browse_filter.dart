import '../../core/catalog/catalog_models.dart';
import '../../core/player/playback_helpers.dart';

/// Library filter applied by [BrowseScreen].
enum BrowseLibraryFilter {
  all('All'),
  movies('Movies'),
  series('Series'),
  anime('Anime');

  const BrowseLibraryFilter(this.label);

  /// Human readable chip label.
  final String label;
}

/// Sort order applied by [BrowseScreen].
enum BrowseSortOption {
  recentlyAdded('Recently Added'),
  titleAZ('Title A–Z'),
  highestRated('Highest Rated'),
  yearNewest('Year Newest');

  const BrowseSortOption(this.label);

  /// Human readable selector label.
  final String label;
}

/// Every genre present across [items], alphabetically sorted.
List<String> collectGenres(Iterable<MediaItem> items) {
  final genres = <String>{};
  for (final item in items) {
    genres.addAll(item.genres);
  }
  return genres.toList()..sort();
}

/// Applies the browse search, library, and genre filters, then sorts the result.
///
/// Extracted from the widget so that filter and sort behaviour can be unit
/// tested without pumping a widget tree. [libraryTypes] maps a library id (e.g.
/// `'anime'`) to its [LibraryType]; anything missing falls back to inference
/// from the item itself.
List<MediaItem> filterAndSortItems({
  required List<MediaItem> items,
  required Map<String, LibraryType> libraryTypes,
  String query = '',
  BrowseLibraryFilter filter = BrowseLibraryFilter.all,
  String? genre,
  BrowseSortOption sort = BrowseSortOption.recentlyAdded,
}) {
  final normalizedQuery = query.trim().toLowerCase();

  final filtered = items.where((item) {
    if (filter != BrowseLibraryFilter.all) {
      final type = libraryTypes[item.libraryId] ?? _inferType(item);
      if (type != _filterToType(filter)) {
        return false;
      }
    }
    if (genre != null && !item.genres.contains(genre)) {
      return false;
    }
    if (normalizedQuery.isNotEmpty) {
      final haystack = <String>[
        item.title,
        if (item.originalTitle != null) item.originalTitle!,
        ...item.genres,
      ].join(' ').toLowerCase();
      if (!haystack.contains(normalizedQuery)) {
        return false;
      }
    }
    return true;
  }).toList();

  filtered.sort(_comparator(sort));
  return filtered;
}

int Function(MediaItem, MediaItem) _comparator(BrowseSortOption sort) {
  switch (sort) {
    case BrowseSortOption.titleAZ:
      return (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase());
    case BrowseSortOption.highestRated:
      return (a, b) => (b.rating ?? -1).compareTo(a.rating ?? -1);
    case BrowseSortOption.yearNewest:
      return (a, b) => (b.year ?? -1).compareTo(a.year ?? -1);
    case BrowseSortOption.recentlyAdded:
      return (a, b) =>
          parseAddedAt(b.addedAt).compareTo(parseAddedAt(a.addedAt));
  }
}

LibraryType _inferType(MediaItem item) {
  if (item.libraryId == 'anime') {
    return LibraryType.anime;
  }
  if (item.libraryId == 'series' || !item.isMovie) {
    return LibraryType.series;
  }
  return LibraryType.movie;
}

LibraryType? _filterToType(BrowseLibraryFilter filter) {
  return switch (filter) {
    BrowseLibraryFilter.all => null,
    BrowseLibraryFilter.movies => LibraryType.movie,
    BrowseLibraryFilter.series => LibraryType.series,
    BrowseLibraryFilter.anime => LibraryType.anime,
  };
}
