import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/catalog/catalog_models.dart';
import '../../core/metadata/metadata_models.dart';
import '../../core/theme/medea_theme.dart';
import '../../core/theme/s3_image.dart';

/// The external metadata provider used by the in-editor "Fetch Metadata" bar.
enum MetadataProvider { tmdb, anilist }

/// Opens the post-upload metadata editor for [item] as a dark modal sheet.
///
/// [onSearch] resolves metadata matches for a query against the selected
/// [MetadataProvider]; [onSave] persists the edited item and returns the stored
/// copy. The future resolves to the saved [MediaItem], or `null` when cancelled.
Future<MediaItem?> showMetadataEditorSheet({
  required BuildContext context,
  required MediaItem item,
  required Future<List<MetadataSearchResult>> Function(
    MetadataProvider provider,
    String query,
    bool isTv,
  )
  onSearch,
  required Future<MediaItem> Function(MediaItem edited) onSave,
}) {
  return showModalBottomSheet<MediaItem>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => MetadataEditorSheet(
      item: item,
      onSearch: onSearch,
      onSave: onSave,
    ),
  );
}

/// Editable metadata form with an inline TMDB / AniList re-fetch bar.
class MetadataEditorSheet extends StatefulWidget {
  const MetadataEditorSheet({
    super.key,
    required this.item,
    required this.onSearch,
    required this.onSave,
  });

  final MediaItem item;
  final Future<List<MetadataSearchResult>> Function(
    MetadataProvider provider,
    String query,
    bool isTv,
  )
  onSearch;
  final Future<MediaItem> Function(MediaItem edited) onSave;

  @override
  State<MetadataEditorSheet> createState() => _MetadataEditorSheetState();
}

class _MetadataEditorSheetState extends State<MetadataEditorSheet> {
  static const List<String> _libraryTypes = <String>['movies', 'series', 'anime'];

  late final TextEditingController _titleController;
  late final TextEditingController _originalTitleController;
  late final TextEditingController _yearController;
  late final TextEditingController _genresController;
  late final TextEditingController _ratingController;
  late final TextEditingController _overviewController;
  late final TextEditingController _posterController;
  late final TextEditingController _backdropController;

  final TextEditingController _searchController = TextEditingController();

  late String _libraryType;
  MetadataProvider _provider = MetadataProvider.tmdb;
  bool _searching = false;
  bool _saving = false;
  String? _searchError;
  List<MetadataSearchResult> _results = const <MetadataSearchResult>[];

  @override
  void initState() {
    super.initState();
    final item = widget.item;
    _titleController = TextEditingController(text: item.title);
    _originalTitleController = TextEditingController(
      text: item.originalTitle ?? '',
    );
    _yearController = TextEditingController(
      text: item.year == null ? '' : '${item.year}',
    );
    _genresController = TextEditingController(text: item.genres.join(', '));
    _ratingController = TextEditingController(
      text: item.rating == null ? '' : item.rating!.toStringAsFixed(1),
    );
    _overviewController = TextEditingController(text: item.overview);
    _posterController = TextEditingController(
      text: _imageValue(item.posterUrl, item.posterKey),
    );
    _backdropController = TextEditingController(
      text: _imageValue(item.backdropUrl, item.backdropKey),
    );
    _libraryType = _libraryTypes.contains(item.libraryId)
        ? item.libraryId
        : 'movies';
    _searchController.text = item.title;
  }

  @override
  void dispose() {
    _titleController.dispose();
    _originalTitleController.dispose();
    _yearController.dispose();
    _genresController.dispose();
    _ratingController.dispose();
    _overviewController.dispose();
    _posterController.dispose();
    _backdropController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  bool get _isTv => _libraryType != 'movies';

  static String _imageValue(String? url, String? key) {
    if (url != null && url.isNotEmpty) {
      return url;
    }
    return key ?? '';
  }

  static bool _isHttp(String value) {
    return value.startsWith('http://') || value.startsWith('https://');
  }

  Future<void> _runSearch() async {
    final query = _searchController.text.trim();
    if (query.isEmpty || _searching) {
      return;
    }
    setState(() {
      _searching = true;
      _searchError = null;
    });
    try {
      final results = await widget.onSearch(_provider, query, _isTv);
      if (!mounted) {
        return;
      }
      setState(() {
        _results = results;
        _searching = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _searchError = 'Metadata search failed: $error';
        _searching = false;
      });
    }
  }

  void _applyResult(MetadataSearchResult result) {
    setState(() {
      _titleController.text = result.title;
      _originalTitleController.text = result.originalTitle ?? '';
      _yearController.text = result.year == null ? '' : '${result.year}';
      _genresController.text = result.genres.join(', ');
      _ratingController.text = result.rating == null
          ? ''
          : result.rating!.toStringAsFixed(1);
      _overviewController.text = result.overview;
      _posterController.text = result.posterUrl ?? '';
      _backdropController.text = result.backdropUrl ?? '';
      _libraryType = result.source == 'anilist'
          ? 'anime'
          : (_isTv ? 'series' : 'movies');
    });
    unawaited(_prefetch(result.posterUrl));
    unawaited(_prefetch(result.backdropUrl));
  }

  Future<void> _prefetch(String? url) async {
    if (url == null || url.isEmpty) {
      return;
    }
    try {
      await S3ImageCache.instance.resolveUrl(url, Uri.parse(url).path);
    } catch (_) {
      // Best-effort warm-up; a failure simply re-downloads on first render.
    }
  }

  MediaItem _buildEdited() {
    final title = _titleController.text.trim();
    final originalTitle = _originalTitleController.text.trim();
    final yearText = _yearController.text.trim();
    final ratingText = _ratingController.text.trim();
    final genres = _genresController.text
        .split(',')
        .map((entry) => entry.trim())
        .where((entry) => entry.isNotEmpty)
        .toList(growable: false);
    final poster = _posterController.text.trim();
    final backdrop = _backdropController.text.trim();
    final libraryId = _libraryType;
    final type = libraryId == 'movies' ? 'movie' : 'series';

    return widget.item.copyWith(
      title: title.isEmpty ? widget.item.title : title,
      originalTitle: originalTitle.isEmpty ? null : originalTitle,
      year: int.tryParse(yearText),
      rating: double.tryParse(ratingText),
      libraryId: libraryId,
      type: type,
      genres: genres,
      overview: _overviewController.text,
      posterKey: (poster.isEmpty || _isHttp(poster)) ? null : poster,
      posterUrl: _isHttp(poster) ? poster : null,
      backdropKey: (backdrop.isEmpty || _isHttp(backdrop)) ? null : backdrop,
      backdropUrl: _isHttp(backdrop) ? backdrop : null,
    );
  }

  Future<void> _save() async {
    if (_saving) {
      return;
    }
    setState(() => _saving = true);
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      final saved = await widget.onSave(_buildEdited());
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop(saved);
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _saving = false);
      messenger?.showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          backgroundColor: MedeaColors.surfaceHigh,
          content: Text('Could not save metadata: $error'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: Container(
        height: MediaQuery.sizeOf(context).height * 0.92,
        decoration: const BoxDecoration(
          color: MedeaColors.surface,
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
          border: Border(
            top: BorderSide(color: MedeaColors.border),
            left: BorderSide(color: MedeaColors.border),
            right: BorderSide(color: MedeaColors.border),
          ),
        ),
        child: Column(
          children: <Widget>[
            _buildDragHandle(),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 12, 8),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text('Edit Metadata', style: textTheme.titleLarge),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: _saving
                        ? null
                        : () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
            const Divider(),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                children: <Widget>[
                  _buildFetchBar(),
                  const SizedBox(height: 20),
                  _buildField('Title', _titleController),
                  const SizedBox(height: 14),
                  _buildField('Original Title', _originalTitleController),
                  const SizedBox(height: 14),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Expanded(child: _buildField('Year', _yearController,
                          keyboardType: TextInputType.number)),
                      const SizedBox(width: 14),
                      Expanded(child: _buildField('Rating', _ratingController,
                          keyboardType:
                              const TextInputType.numberWithOptions(decimal: true))),
                    ],
                  ),
                  const SizedBox(height: 14),
                  _buildLibraryTypeField(),
                  const SizedBox(height: 14),
                  _buildField('Genres (comma-separated)', _genresController,
                      hint: 'Action, Drama, Sci-Fi'),
                  const SizedBox(height: 14),
                  _buildField('Overview', _overviewController, maxLines: 4),
                  const SizedBox(height: 14),
                  _buildField('Poster URL/key', _posterController),
                  const SizedBox(height: 14),
                  _buildField('Backdrop URL/key', _backdropController),
                ],
              ),
            ),
            _buildActionBar(),
          ],
        ),
      ),
    );
  }

  Widget _buildDragHandle() {
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 4),
      child: Container(
        width: 40,
        height: 4,
        decoration: BoxDecoration(
          color: MedeaColors.border,
          borderRadius: BorderRadius.circular(999),
        ),
      ),
    );
  }

  Widget _buildFetchBar() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: MedeaColors.surfaceHigh,
        borderRadius: BorderRadius.circular(MedeaTheme.radius),
        border: Border.all(color: MedeaColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            'Fetch Metadata',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 10),
          Row(
            children: <Widget>[
              Expanded(
                child: TextField(
                  controller: _searchController,
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => _runSearch(),
                  decoration: const InputDecoration(
                    labelText: 'Search title',
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              FilledButton.icon(
                onPressed: _searching ? null : _runSearch,
                icon: _searching
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.search_rounded, size: 18),
                label: const Text('Search'),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            children: <Widget>[
              for (final provider in MetadataProvider.values)
                ChoiceChip(
                  label: Text(provider == MetadataProvider.tmdb ? 'TMDB' : 'AniList'),
                  selected: _provider == provider,
                  showCheckmark: false,
                  onSelected: _searching
                      ? null
                      : (_) => setState(() => _provider = provider),
                ),
            ],
          ),
          if (_searchError != null) ...<Widget>[
            const SizedBox(height: 10),
            Text(
              _searchError!,
              style: const TextStyle(color: MedeaColors.accent, fontSize: 12),
            ),
          ],
          if (_results.isNotEmpty) ...<Widget>[
            const SizedBox(height: 12),
            SizedBox(
              height: 132,
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                itemCount: _results.length,
                itemBuilder: (context, index) {
                  final result = _results[index];
                  return Padding(
                    padding: const EdgeInsets.only(right: 10),
                    child: _ResultTile(
                      result: result,
                      onTap: () => _applyResult(result),
                    ),
                  );
                },
              ),
            ),
          ] else if (_searching)
            const SizedBox.shrink(),
        ],
      ),
    );
  }

  Widget _buildField(
    String label,
    TextEditingController controller, {
    String? hint,
    TextInputType? keyboardType,
    int maxLines = 1,
  }) {
    return TextField(
      controller: controller,
      keyboardType: keyboardType,
      maxLines: maxLines,
      decoration: InputDecoration(labelText: label, hintText: hint),
    );
  }

  Widget _buildLibraryTypeField() {
    return DropdownButtonFormField<String>(
      initialValue: _libraryType,
      decoration: const InputDecoration(labelText: 'Library Type'),
      items: <DropdownMenuItem<String>>[
        for (final type in _libraryTypes)
          DropdownMenuItem<String>(
            value: type,
            child: Text(_libraryTypeLabel(type)),
          ),
      ],
      onChanged: (value) {
        if (value != null) {
          setState(() => _libraryType = value);
        }
      },
    );
  }

  static String _libraryTypeLabel(String id) {
    return switch (id) {
      'series' => 'Series',
      'anime' => 'Anime',
      _ => 'Movies',
    };
  }

  Widget _buildActionBar() {
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: MedeaColors.border)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: <Widget>[
          TextButton(
            onPressed: _saving ? null : () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          const SizedBox(width: 10),
          FilledButton.icon(
            onPressed: _saving ? null : _save,
            icon: _saving
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.save_rounded, size: 18),
            label: const Text('Save'),
          ),
        ],
      ),
    );
  }
}

/// A compact selectable match with a poster thumbnail.
class _ResultTile extends StatelessWidget {
  const _ResultTile({required this.result, required this.onTap});

  final MetadataSearchResult result;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final poster = result.posterUrl;
    return SizedBox(
      width: 200,
      child: Material(
        color: MedeaColors.surface,
        borderRadius: BorderRadius.circular(MedeaTheme.radiusSmall),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: SizedBox(
                    width: 46,
                    height: 69,
                    child: poster == null || poster.isEmpty
                        ? const _PosterFallback()
                        : Image.network(
                            poster,
                            fit: BoxFit.cover,
                            cacheWidth: 92,
                            errorBuilder: (_, _, _) => const _PosterFallback(),
                          ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        result.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: MedeaColors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        <String>[
                          if (result.year != null) '${result.year}',
                          if (result.rating != null)
                            '★ ${result.rating!.toStringAsFixed(1)}',
                          result.source == 'anilist' ? 'AniList' : 'TMDB',
                        ].join(' · '),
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

class _PosterFallback extends StatelessWidget {
  const _PosterFallback();

  @override
  Widget build(BuildContext context) {
    return const ColoredBox(
      color: MedeaColors.surfaceHigh,
      child: Center(
        child: Icon(
          Icons.image_outlined,
          size: 18,
          color: MedeaColors.textSecondary,
        ),
      ),
    );
  }
}
