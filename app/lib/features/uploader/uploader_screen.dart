import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../core/catalog/catalog_models.dart';
import '../../core/catalog/catalog_repository.dart';
import '../../core/metadata/anilist_client.dart';
import '../../core/metadata/metadata_models.dart';
import '../../core/metadata/tmdb_client.dart';
import '../../core/s3/s3_client.dart';
import '../../core/sources/storage_usage.dart';
import 'upload_paths.dart';

/// How a new upload relates to the library.
enum _UploadMode { newItem, addEpisode }

/// A subtitle pending upload.
class _PendingSubtitle {
  _PendingSubtitle({
    required this.path,
    required this.fileName,
    required this.format,
    required this.lang,
    required this.label,
  });

  final String path;
  final String fileName;
  final String format;
  final String lang;
  final String label;
}

/// Desktop-focused upload workflow: pick metadata, pick files, upload.
class UploaderScreen extends StatefulWidget {
  const UploaderScreen({
    super.key,
    required this.s3,
    required this.repository,
    this.tmdbReadToken,
    this.httpClient,
    this.maxStorageBytes,
  });

  /// S3 client used for object uploads.
  final S3Client s3;

  /// Catalog repository used to persist metadata.
  final CatalogRepository repository;

  /// Optional TMDB read token; search is disabled when absent.
  final String? tmdbReadToken;

  /// Optional HTTP client for artwork downloads (injectable for tests).
  final http.Client? httpClient;

  /// Optional per-endpoint quota in bytes. When set, an upload that would
  /// exceed it is blocked with a clear error before any bytes are sent.
  final int? maxStorageBytes;

  @override
  State<UploaderScreen> createState() => _UploaderScreenState();
}

class _UploaderScreenState extends State<UploaderScreen> {
  static const List<String> _videoExtensions = <String>[
    'mkv',
    'mp4',
    'webm',
    'mov',
  ];
  static const List<String> _subtitleExtensions = <String>['ass', 'srt', 'vtt'];

  final _searchController = TextEditingController();
  final _titleController = TextEditingController();
  final _originalTitleController = TextEditingController();
  final _yearController = TextEditingController();
  final _ratingController = TextEditingController();
  final _genresController = TextEditingController();
  final _overviewController = TextEditingController();
  final _posterUrlController = TextEditingController();
  final _backdropUrlController = TextEditingController();
  final _videoPathController = TextEditingController();
  final _seasonController = TextEditingController(text: '1');
  final _episodeController = TextEditingController(text: '1');

  late final TmdbClient _tmdb;
  late final AniListClient _anilist;
  late final http.Client _imageClient;

  LibraryType _library = LibraryType.movie;
  _UploadMode _mode = _UploadMode.newItem;
  String? _selectedSeriesId;

  bool _searching = false;
  List<MetadataSearchResult> _results = const <MetadataSearchResult>[];
  String? _searchError;

  int? _pickedTmdbId;
  int? _pickedAnilistId;

  final List<_PendingSubtitle> _subtitles = <_PendingSubtitle>[];

  MediaCatalog? _catalog;
  bool _loadingCatalog = false;

  bool _uploading = false;
  int _sentBytes = 0;
  int _totalBytes = 0;
  String _stage = '';
  String? _error;
  String? _success;

  @override
  void initState() {
    super.initState();
    _tmdb = TmdbClient(readToken: widget.tmdbReadToken ?? '');
    _anilist = AniListClient();
    _imageClient = widget.httpClient ?? http.Client();
    unawaited(_loadCatalog());
  }

  @override
  void dispose() {
    _searchController.dispose();
    _titleController.dispose();
    _originalTitleController.dispose();
    _yearController.dispose();
    _ratingController.dispose();
    _genresController.dispose();
    _overviewController.dispose();
    _posterUrlController.dispose();
    _backdropUrlController.dispose();
    _videoPathController.dispose();
    _seasonController.dispose();
    _episodeController.dispose();
    _tmdb.dispose();
    _anilist.dispose();
    _imageClient.close();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Derived state
  // ---------------------------------------------------------------------------

  String get _libraryId => switch (_library) {
    LibraryType.movie => 'movies',
    LibraryType.series => 'series',
    LibraryType.anime => 'anime',
  };

  bool get _isMovie => _library == LibraryType.movie;

  bool get _isAddEpisode => !_isMovie && _mode == _UploadMode.addEpisode;

  void _selectMode(_UploadMode mode) {
    setState(() {
      _mode = mode;
      if (_isAddEpisode && _existingSeries.isNotEmpty) {
        _selectedSeriesId ??= _existingSeries.first.id;
      }
      _syncSelectedSeries();
    });
  }

  List<MediaItem> get _existingSeries {
    final catalog = _catalog;
    if (catalog == null) {
      return const <MediaItem>[];
    }
    return catalog
        .itemsForLibrary(_libraryId)
        .where((item) => item.type == 'series')
        .toList(growable: false);
  }

  // ---------------------------------------------------------------------------
  // Catalog loading
  // ---------------------------------------------------------------------------

  Future<void> _loadCatalog() async {
    setState(() => _loadingCatalog = true);
    try {
      final catalog = await widget.repository.loadCatalog();
      if (!mounted) {
        return;
      }
      setState(() {
        _catalog = catalog;
        _loadingCatalog = false;
        _syncSelectedSeries();
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loadingCatalog = false;
        _error = 'Could not load the catalog.\n${_describe(error)}';
      });
    }
  }

  void _syncSelectedSeries() {
    final series = _existingSeries;
    if (_selectedSeriesId != null &&
        !series.any((item) => item.id == _selectedSeriesId)) {
      _selectedSeriesId = null;
    }
    if (_selectedSeriesId != null) {
      _suggestNextEpisode(_selectedSeriesId!);
    }
  }

  void _suggestNextEpisode(String seriesId) {
    final series = _existingSeries.where((item) => item.id == seriesId);
    if (series.isEmpty) {
      return;
    }
    final episodes = series.first.episodes;
    if (episodes.isEmpty) {
      _seasonController.text = '1';
      _episodeController.text = '1';
      return;
    }
    var maxSeason = episodes.first.seasonNumber;
    for (final episode in episodes) {
      if (episode.seasonNumber > maxSeason) {
        maxSeason = episode.seasonNumber;
      }
    }
    var maxEpisode = 0;
    for (final episode in episodes) {
      if (episode.seasonNumber == maxSeason &&
          episode.episodeNumber > maxEpisode) {
        maxEpisode = episode.episodeNumber;
      }
    }
    _seasonController.text = '$maxSeason';
    _episodeController.text = '${maxEpisode + 1}';
  }

  // ---------------------------------------------------------------------------
  // Search
  // ---------------------------------------------------------------------------

  Future<void> _search() async {
    final query = _searchController.text.trim();
    if (query.isEmpty) {
      setState(() => _searchError = 'Enter a title to search for.');
      return;
    }

    setState(() {
      _searching = true;
      _searchError = null;
      _results = const <MetadataSearchResult>[];
    });

    try {
      final List<MetadataSearchResult> results;
      if (_library == LibraryType.anime) {
        results = await _anilist.searchAnime(query);
      } else if (!_tmdb.hasToken) {
        setState(() {
          _searching = false;
          _searchError =
              'TMDB search needs a read token. Add one in Settings to search '
              'movies and series. You can still fill in metadata manually.';
        });
        return;
      } else {
        results = await _tmdb.search(query, isTv: !_isMovie);
      }

      if (!mounted) {
        return;
      }
      setState(() {
        _searching = false;
        _results = results;
        if (results.isEmpty) {
          _searchError = 'No matches found for "$query".';
        }
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _searching = false;
        _searchError = 'Search failed.\n${_describe(error)}';
      });
    }
  }

  void _applyResult(MetadataSearchResult result) {
    setState(() {
      _titleController.text = result.title;
      _originalTitleController.text = result.originalTitle ?? '';
      _yearController.text = result.year?.toString() ?? '';
      _ratingController.text = result.rating == null
          ? ''
          : result.rating!.toStringAsFixed(1);
      _genresController.text = result.genres.join(', ');
      _overviewController.text = result.overview;
      _posterUrlController.text = result.posterUrl ?? '';
      _backdropUrlController.text = result.backdropUrl ?? '';
      _pickedTmdbId = result.source == 'tmdb' ? result.externalId : null;
      _pickedAnilistId = result.source == 'anilist' ? result.externalId : null;
    });
  }

  // ---------------------------------------------------------------------------
  // File pickers
  // ---------------------------------------------------------------------------

  Future<void> _pickVideo() async {
    try {
      final file = await FilePicker.pickFile(
        dialogTitle: 'Select a video file',
        type: FileType.custom,
        allowedExtensions: _videoExtensions,
      );
      final path = file?.path;
      if (path == null) {
        return;
      }
      setState(() {
        _videoPathController.text = path;
        _error = null;
      });
    } catch (error) {
      setState(
        () => _error = 'Could not open the file picker.\n${_describe(error)}',
      );
    }
  }

  Future<void> _pickSubtitle() async {
    try {
      final file = await FilePicker.pickFile(
        dialogTitle: 'Select a subtitle file',
        type: FileType.custom,
        allowedExtensions: _subtitleExtensions,
      );
      final path = file?.path;
      if (path == null) {
        return;
      }
      final name = file!.name;
      final format = fileExtension(name);
      if (!_subtitleExtensions.contains(format)) {
        setState(() => _error = 'Unsupported subtitle format: .$format');
        return;
      }
      final guess = _guessLang();
      final meta = await _askSubtitleMeta(guess.$1, guess.$2);
      if (meta == null) {
        return;
      }
      setState(() {
        _subtitles.add(
          _PendingSubtitle(
            path: path,
            fileName: name,
            format: format,
            lang: meta.$1,
            label: meta.$2,
          ),
        );
        _error = null;
      });
    } catch (error) {
      setState(
        () => _error = 'Could not open the file picker.\n${_describe(error)}',
      );
    }
  }

  (String, String) _guessLang() {
    return ('en', 'English');
  }

  Future<(String, String)?> _askSubtitleMeta(
    String initialLang,
    String initialLabel,
  ) async {
    final langController = TextEditingController(text: initialLang);
    final labelController = TextEditingController(text: initialLabel);
    final result = await showDialog<(String, String)>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Subtitle details'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              TextField(
                controller: langController,
                decoration: const InputDecoration(
                  labelText: 'Language code',
                  hintText: 'en',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: labelController,
                decoration: const InputDecoration(
                  labelText: 'Label',
                  hintText: 'English',
                ),
              ),
            ],
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final lang = langController.text.trim();
                final label = labelController.text.trim();
                Navigator.of(dialogContext).pop((
                  lang.isEmpty ? 'und' : lang,
                  label.isEmpty ? (lang.isEmpty ? 'Subtitle' : lang) : label,
                ));
              },
              child: const Text('Add'),
            ),
          ],
        );
      },
    );
    langController.dispose();
    labelController.dispose();
    return result;
  }

  // ---------------------------------------------------------------------------
  // Upload
  // ---------------------------------------------------------------------------

  Future<void> _upload() async {
    final title = _titleController.text.trim();
    if (title.isEmpty) {
      setState(() => _error = 'A title is required.');
      return;
    }

    final videoPath = _videoPathController.text.trim();
    if (videoPath.isEmpty) {
      setState(() => _error = 'Select a video file (or enter its path).');
      return;
    }
    final videoFile = File(videoPath);
    if (!await videoFile.exists()) {
      setState(() => _error = 'The video file does not exist:\n$videoPath');
      return;
    }
    if (_isAddEpisode && _selectedSeriesId == null) {
      setState(() => _error = 'Choose the series to add this episode to.');
      return;
    }

    final season = _parseInt(_seasonController.text, fallback: 1);
    final episodeNumber = _parseInt(_episodeController.text, fallback: 1);
    final videoLength = await videoFile.length();

    final maxBytes = widget.maxStorageBytes;
    if (maxBytes != null && maxBytes > 0) {
      try {
        final used = await widget.s3.totalObjectBytes('');
        ensureStorageCapacity(
          label: 'this bucket',
          usedBytes: used,
          incomingBytes: videoLength,
          maxStorageBytes: maxBytes,
        );
      } on StorageQuotaExceededException catch (error) {
        if (mounted) {
          setState(() => _error = error.message);
        }
        return;
      } catch (_) {
        // A transient listing failure must not block an otherwise valid upload.
      }
    }

    setState(() {
      _uploading = true;
      _error = null;
      _success = null;
      _sentBytes = 0;
      _totalBytes = videoLength;
      _stage = 'Preparing…';
    });

    try {
      // Keep the device awake so Android does not suspend mid-upload.
      await WakelockPlus.enable();
    } catch (_) {
      // No platform channel (desktop / widget tests): uploads still work.
    }

    try {
      var catalog = _catalog ?? await widget.repository.loadCatalog();
      catalog = _ensureLibrary(catalog);

      final now = DateTime.now().toUtc().toIso8601String();
      final videoName = _fileNameOf(videoFile.path);
      final videoContentType = _videoContentType(videoName);
      final genres = _parseGenres(_genresController.text);
      final year = _parseNullableInt(_yearController.text);
      final rating = _parseNullableDouble(_ratingController.text);

      final subtitles = <SubtitleTrack>[];
      MediaItem updatedItem;

      if (_isAddEpisode) {
        final index = catalog.items.indexWhere(
          (item) => item.id == _selectedSeriesId,
        );
        if (index == -1) {
          throw StateError('The selected series no longer exists.');
        }
        final series = catalog.items[index];
        final seriesId = series.id;
        _setStage('Uploading video…');
        final videoKey = episodeVideoKey(
          series.libraryId,
          seriesId,
          season,
          videoName,
        );
        await widget.s3.uploadFileMultipart(
          videoKey,
          videoFile,
          contentType: videoContentType,
          onProgress: _onProgress,
        );

        _setStage('Uploading subtitles…');
        subtitles.addAll(
          await _uploadSubtitles(
            builder: (pending) => episodeSubtitleKey(
              series.libraryId,
              seriesId,
              season,
              episodeNumber,
              pending.lang,
              pending.fileName,
            ),
          ),
        );

        final episode = EpisodeItem(
          id: '$seriesId-${seasonFolder(season)}${episodePrefix(episodeNumber)}',
          seasonNumber: season,
          episodeNumber: episodeNumber,
          title: title,
          overview: _overviewController.text.trim(),
          storageKey: videoKey,
          fileName: videoName,
          sizeBytes: videoLength,
          durationSec: null,
          subtitles: subtitles,
          addedAt: now,
        );

        final episodes = <EpisodeItem>[...series.episodes, episode]
          ..sort((a, b) {
            final bySeason = a.seasonNumber.compareTo(b.seasonNumber);
            return bySeason != 0
                ? bySeason
                : a.episodeNumber.compareTo(b.episodeNumber);
          });

        updatedItem = series.copyWith(episodes: episodes);
      } else {
        final id = generateItemId(title);
        final folder =
            _isMovie ? itemFolder('movies', id) : itemFolder(_libraryId, id);
        String? poster;
        String? backdrop;
        if (_posterUrlController.text.trim().isNotEmpty) {
          _setStage('Uploading artwork…');
          poster = await _uploadImage(
            _posterUrlController.text.trim(),
            folder,
            true,
          );
        }
        if (_backdropUrlController.text.trim().isNotEmpty) {
          _setStage('Uploading artwork…');
          backdrop = await _uploadImage(
            _backdropUrlController.text.trim(),
            folder,
            false,
          );
        }

        _setStage('Uploading video…');
        final effectiveVideoKey = _isMovie
            ? movieVideoKey(id, videoName)
            : episodeVideoKey(_libraryId, id, season, videoName);
        await widget.s3.uploadFileMultipart(
          effectiveVideoKey,
          videoFile,
          contentType: videoContentType,
          onProgress: _onProgress,
        );

        _setStage('Uploading subtitles…');
        subtitles.addAll(
          await _uploadSubtitles(
            builder: (pending) => _isMovie
                ? movieSubtitleKey(id, pending.lang, pending.fileName)
                : episodeSubtitleKey(
                    _libraryId,
                    id,
                    season,
                    episodeNumber,
                    pending.lang,
                    pending.fileName,
                  ),
          ),
        );

        final episodes = <EpisodeItem>[];
        if (!_isMovie) {
          episodes.add(
            EpisodeItem(
              id: '$id-${seasonFolder(season)}${episodePrefix(episodeNumber)}',
              seasonNumber: season,
              episodeNumber: episodeNumber,
              title: title,
              overview: _overviewController.text.trim(),
              storageKey: effectiveVideoKey,
              fileName: videoName,
              sizeBytes: videoLength,
              durationSec: null,
              subtitles: subtitles,
              addedAt: now,
            ),
          );
        }

        updatedItem = MediaItem(
          id: id,
          libraryId: _libraryId,
          type: _isMovie ? 'movie' : 'series',
          title: title,
          originalTitle: _nullIfEmpty(_originalTitleController.text),
          overview: _overviewController.text.trim(),
          year: year,
          rating: rating,
          genres: genres,
          tmdbId: _pickedTmdbId,
          anilistId: _pickedAnilistId,
          posterKey: poster,
          backdropKey: backdrop,
          storageKey: _isMovie ? effectiveVideoKey : null,
          fileName: _isMovie ? videoName : null,
          sizeBytes: _isMovie ? videoLength : null,
          subtitles: _isMovie ? subtitles : const <SubtitleTrack>[],
          episodes: episodes,
          addedAt: now,
        );
      }

      final items = List<MediaItem>.of(catalog.items);
      final existingIndex = items.indexWhere(
        (item) => item.id == updatedItem.id,
      );
      if (existingIndex == -1) {
        items.add(updatedItem);
      } else {
        items[existingIndex] = updatedItem;
      }

      _setStage('Updating catalog…');
      final nextCatalog = catalog.copyWith(items: items);
      await widget.repository.saveCatalog(nextCatalog);

      if (!mounted) {
        return;
      }
      setState(() {
        _catalog = nextCatalog;
        _uploading = false;
        _stage = 'Done';
        _success = _isAddEpisode
            ? 'Episode added to "${updatedItem.title}".'
            : 'Upload complete: "${updatedItem.title}".';
        _resetForm();
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _uploading = false;
        _stage = 'Failed';
        _error = 'Upload failed.\n${_describe(error)}';
      });
    } finally {
      try {
        await WakelockPlus.disable();
      } catch (_) {
        // Platform channel unavailable; ignore.
      }
    }
  }

  void _onProgress(int sent, int total) {
    if (!mounted) {
      return;
    }
    setState(() {
      _sentBytes = sent;
      _totalBytes = total;
    });
  }

  void _setStage(String stage) {
    if (!mounted) {
      return;
    }
    setState(() => _stage = stage);
  }

  Future<String?> _uploadImage(String url, String folder, bool isPoster) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme) {
      throw FormatException('Invalid image URL: $url');
    }
    final response = await _imageClient.get(uri);
    if (response.statusCode != 200) {
      throw StateError(
        'Could not download artwork (HTTP ${response.statusCode}) from $url',
      );
    }
    final bytes = response.bodyBytes;
    final ext = inferImageExtension(uri, bytes);
    final name = isPoster ? 'poster' : 'backdrop';
    final key = '$folder/$name.$ext';
    await widget.s3.putObject(key, bytes, contentType: imageContentType(ext));
    return key;
  }

  Future<List<SubtitleTrack>> _uploadSubtitles({
    required String Function(_PendingSubtitle pending) builder,
  }) async {
    final tracks = <SubtitleTrack>[];
    for (final pending in _subtitles) {
      final key = builder(pending);
      final bytes = await File(pending.path).readAsBytes();
      await widget.s3.putObject(
        key,
        bytes,
        contentType: 'text/plain; charset=utf-8',
      );
      tracks.add(
        SubtitleTrack(
          id: key,
          lang: pending.lang,
          label: pending.label,
          format: pending.format,
          storageKey: key,
        ),
      );
    }
    return tracks;
  }

  MediaCatalog _ensureLibrary(MediaCatalog catalog) {
    if (catalog.libraries.any((library) => library.id == _libraryId)) {
      return catalog;
    }
    final library = MediaLibrary(
      id: _libraryId,
      name: switch (_library) {
        LibraryType.movie => 'Movies',
        LibraryType.series => 'Series',
        LibraryType.anime => 'Anime',
      },
      type: _library,
      sortOrder: catalog.libraries.length,
    );
    return catalog.copyWith(
      libraries: <MediaLibrary>[...catalog.libraries, library],
    );
  }

  void _resetForm() {
    _subtitles.clear();
    _videoPathController.clear();
    _seasonController.text = '1';
    _episodeController.text = '1';
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final busy = _uploading;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Upload'),
        actions: <Widget>[
          IconButton(
            tooltip: 'Reload catalog',
            onPressed: busy ? null : _loadCatalog,
            icon: _loadingCatalog
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 900),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                if (_success != null) _banner(colors, _success!, success: true),
                if (_error != null) ...<Widget>[
                  _banner(colors, _error!, success: false),
                  const SizedBox(height: 12),
                ],
                _buildLibraryCard(colors, busy),
                const SizedBox(height: 16),
                _buildSearchCard(colors, busy),
                const SizedBox(height: 16),
                _buildMetadataCard(busy),
                const SizedBox(height: 16),
                _buildFilesCard(colors, busy),
                const SizedBox(height: 20),
                _buildUploadSection(colors, busy),
                const SizedBox(height: 32),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _banner(ColorScheme colors, String message, {required bool success}) {
    final background = success
        ? colors.primaryContainer.withValues(alpha: 0.35)
        : colors.errorContainer.withValues(alpha: 0.35);
    final border = success
        ? colors.primary.withValues(alpha: 0.5)
        : colors.error.withValues(alpha: 0.5);
    final icon = success ? Icons.check_circle : Icons.error;
    final iconColor = success ? colors.primary : colors.error;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(icon, color: iconColor, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: SelectableText(
              message,
              style: TextStyle(
                fontSize: 12,
                height: 1.4,
                fontFamily: 'monospace',
                color: colors.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _card({required String title, required List<Widget> children}) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              title,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 12),
            ...children,
          ],
        ),
      ),
    );
  }

  Widget _buildLibraryCard(ColorScheme colors, bool busy) {
    return _card(
      title: '1. Library & mode',
      children: <Widget>[
        Wrap(
          spacing: 8,
          children: <Widget>[
            for (final type in LibraryType.values)
              ChoiceChip(
                label: Text(switch (type) {
                  LibraryType.movie => 'Movies',
                  LibraryType.series => 'Series',
                  LibraryType.anime => 'Anime',
                }),
                selected: _library == type,
                onSelected: busy
                    ? null
                    : (selected) {
                        if (!selected) {
                          return;
                        }
                        setState(() {
                          _library = type;
                          _mode = _UploadMode.newItem;
                          _selectedSeriesId = null;
                          _results = const <MetadataSearchResult>[];
                          _searchError = null;
                        });
                        _syncSelectedSeries();
                      },
              ),
          ],
        ),
        if (!_isMovie) ...<Widget>[
          const SizedBox(height: 16),
          LayoutBuilder(
            builder: (context, constraints) {
              // Segmented labels are wide; stack them on narrow phones.
              if (constraints.maxWidth < 420) {
                return Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: <Widget>[
                    ChoiceChip(
                      avatar: const Icon(Icons.add, size: 18),
                      label: const Text('New series'),
                      selected: _mode == _UploadMode.newItem,
                      onSelected: busy
                          ? null
                          : (selected) {
                              if (selected) {
                                _selectMode(_UploadMode.newItem);
                              }
                            },
                    ),
                    ChoiceChip(
                      avatar: const Icon(Icons.playlist_add, size: 18),
                      label: const Text('Add episode'),
                      selected: _mode == _UploadMode.addEpisode,
                      onSelected: busy
                          ? null
                          : (selected) {
                              if (selected) {
                                _selectMode(_UploadMode.addEpisode);
                              }
                            },
                    ),
                  ],
                );
              }
              return SegmentedButton<_UploadMode>(
                segments: const <ButtonSegment<_UploadMode>>[
                  ButtonSegment<_UploadMode>(
                    value: _UploadMode.newItem,
                    label: Text('New series'),
                    icon: Icon(Icons.add),
                  ),
                  ButtonSegment<_UploadMode>(
                    value: _UploadMode.addEpisode,
                    label: Text('Add episode'),
                    icon: Icon(Icons.playlist_add),
                  ),
                ],
                selected: <_UploadMode>{_mode},
                onSelectionChanged: busy
                    ? null
                    : (selection) => _selectMode(selection.first),
              );
            },
          ),
          if (_isAddEpisode) ...<Widget>[
            const SizedBox(height: 16),
            if (_loadingCatalog)
              const LinearProgressIndicator()
            else if (_existingSeries.isEmpty)
              Text(
                'No existing series in this library yet. Add a new series '
                'first.',
                style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
              )
            else
              DropdownButtonFormField<String>(
                initialValue: _selectedSeriesId,
                decoration: const InputDecoration(labelText: 'Series'),
                items: <DropdownMenuItem<String>>[
                  for (final series in _existingSeries)
                    DropdownMenuItem<String>(
                      value: series.id,
                      child: Text(series.title),
                    ),
                ],
                onChanged: busy
                    ? null
                    : (value) {
                        setState(() {
                          _selectedSeriesId = value;
                          if (value != null) {
                            _suggestNextEpisode(value);
                          }
                        });
                      },
              ),
            const SizedBox(height: 12),
            Row(
              children: <Widget>[
                Expanded(
                  child: TextField(
                    controller: _seasonController,
                    enabled: !busy,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Season'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _episodeController,
                    enabled: !busy,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Episode'),
                  ),
                ),
              ],
            ),
          ],
        ],
      ],
    );
  }

  Widget _buildSearchCard(ColorScheme colors, bool busy) {
    final isAnime = _library == LibraryType.anime;
    final missingToken = !isAnime && !_tmdb.hasToken;
    return _card(
      title: '2. Metadata search',
      children: <Widget>[
        if (missingToken)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              'TMDB read token missing. Add one in Settings to enable search. '
              'All fields can still be filled in manually.',
              style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
            ),
          ),
        Row(
          children: <Widget>[
            Expanded(
              child: TextField(
                controller: _searchController,
                enabled: !busy,
                decoration: const InputDecoration(
                  labelText: 'Search',
                  hintText: 'Title to look up',
                ),
                onSubmitted: (_) => _search(),
              ),
            ),
            const SizedBox(width: 12),
            FilledButton.icon(
              onPressed: busy || _searching ? null : _search,
              icon: _searching
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.search),
              label: Text(isAnime ? 'AniList' : 'TMDB'),
            ),
          ],
        ),
        if (_searchError != null) ...<Widget>[
          const SizedBox(height: 10),
          Text(
            _searchError!,
            style: TextStyle(color: colors.error, fontSize: 12),
          ),
        ],
        if (_results.isNotEmpty) ...<Widget>[
          const SizedBox(height: 8),
          for (final result in _results)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                result.source == 'anilist' ? Icons.animation : Icons.movie,
                color: colors.primary,
              ),
              title: Text(
                result.year == null
                    ? result.title
                    : '${result.title} (${result.year})',
              ),
              subtitle: Text(
                '${result.source.toUpperCase()} · '
                '${result.rating?.toStringAsFixed(1) ?? '—'}'
                '${result.genres.isEmpty ? '' : ' · ${result.genres.join(', ')}'}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: busy ? null : () => _applyResult(result),
            ),
        ],
      ],
    );
  }

  Widget _buildMetadataCard(bool busy) {
    return _card(
      title: '3. Metadata (editable)',
      children: <Widget>[
        TextField(
          controller: _titleController,
          enabled: !busy,
          decoration: const InputDecoration(labelText: 'Title'),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _originalTitleController,
          enabled: !busy,
          decoration: const InputDecoration(labelText: 'Original title'),
        ),
        const SizedBox(height: 12),
        Row(
          children: <Widget>[
            Expanded(
              child: TextField(
                controller: _yearController,
                enabled: !busy,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Year'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                controller: _ratingController,
                enabled: !busy,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(labelText: 'Rating (0–10)'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _genresController,
          enabled: !busy,
          decoration: const InputDecoration(
            labelText: 'Genres',
            hintText: 'Action, Drama',
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _overviewController,
          enabled: !busy,
          maxLines: 3,
          decoration: const InputDecoration(labelText: 'Overview'),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _posterUrlController,
          enabled: !busy,
          decoration: const InputDecoration(
            labelText: 'Poster URL',
            hintText: 'https://image.tmdb.org/t/p/w500/…',
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _backdropUrlController,
          enabled: !busy,
          decoration: const InputDecoration(
            labelText: 'Backdrop URL',
            hintText: 'https://image.tmdb.org/t/p/w1280/…',
          ),
        ),
      ],
    );
  }

  Widget _buildFilesCard(ColorScheme colors, bool busy) {
    return _card(
      title: '4. Files',
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: TextField(
                controller: _videoPathController,
                enabled: !busy,
                decoration: const InputDecoration(
                  labelText: 'Video file path',
                  hintText: '/home/user/movie.mkv',
                ),
              ),
            ),
            const SizedBox(width: 12),
            OutlinedButton.icon(
              onPressed: busy ? null : _pickVideo,
              icon: const Icon(Icons.folder_open),
              label: const Text('Browse'),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          runSpacing: 8,
          children: <Widget>[
            Text(
              'Subtitles (${_subtitles.length})',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            OutlinedButton.icon(
              onPressed: busy ? null : _pickSubtitle,
              icon: const Icon(Icons.subtitles),
              label: const Text('Add subtitle'),
            ),
          ],
        ),
        if (_subtitles.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              'No external subtitles added.',
              style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
            ),
          )
        else
          for (var index = 0; index < _subtitles.length; index++)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.closed_caption, size: 20),
              title: Text(_subtitles[index].label),
              subtitle: Text(
                '${_subtitles[index].lang.toUpperCase()} · '
                '.${_subtitles[index].format} · ${_subtitles[index].fileName}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: IconButton(
                tooltip: 'Remove subtitle',
                onPressed: busy
                    ? null
                    : () => setState(() => _subtitles.removeAt(index)),
                icon: const Icon(Icons.close),
              ),
            ),
      ],
    );
  }

  Widget _buildUploadSection(ColorScheme colors, bool busy) {
    final fraction = _totalBytes > 0
        ? (_sentBytes / _totalBytes).clamp(0.0, 1.0)
        : null;
    // Long labels overflow narrow phones in the button's intrinsic row.
    final narrow = MediaQuery.sizeOf(context).width < 430;
    final label = narrow
        ? 'Upload'
        : (_isAddEpisode ? 'Upload episode' : 'Upload to library');
    return _card(
      title: '5. Upload',
      children: <Widget>[
        if (_uploading) ...<Widget>[
          Text(_stage, style: TextStyle(color: colors.onSurfaceVariant)),
          const SizedBox(height: 8),
          LinearProgressIndicator(value: fraction),
          const SizedBox(height: 6),
          Text(
            '${_formatMb(_sentBytes)} / ${_formatMb(_totalBytes)} MB'
            '${fraction == null ? '' : ' · ${(fraction * 100).toStringAsFixed(0)}%'}',
            style: const TextStyle(fontSize: 12),
          ),
          const SizedBox(height: 12),
        ],
        FilledButton.icon(
          onPressed: busy ? null : _upload,
          icon: busy
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.cloud_upload),
          label: Text(label),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Small helpers
  // ---------------------------------------------------------------------------

  static String _formatMb(int bytes) =>
      (bytes / (1024 * 1024)).toStringAsFixed(1);

  static String _fileNameOf(String path) {
    final normalized = path.replaceAll('\\', '/');
    return normalized.split('/').last;
  }

  static String _videoContentType(String fileName) {
    return switch (fileExtension(fileName)) {
      'mkv' => 'video/x-matroska',
      'mp4' => 'video/mp4',
      'webm' => 'video/webm',
      'mov' => 'video/quicktime',
      _ => 'application/octet-stream',
    };
  }

  static List<String> _parseGenres(String raw) {
    return raw
        .split(',')
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toList(growable: false);
  }

  static String? _nullIfEmpty(String value) {
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static int _parseInt(String value, {required int fallback}) {
    return int.tryParse(value.trim()) ?? fallback;
  }

  static int? _parseNullableInt(String value) {
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : int.tryParse(trimmed);
  }

  static double? _parseNullableDouble(String value) {
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : double.tryParse(trimmed);
  }

  static String _describe(Object error) {
    if (error is S3Exception) {
      final body = error.body.trim();
      return 'HTTP ${error.statusCode}: ${error.message}'
          '${body.isEmpty ? '' : '\n\n$body'}';
    }
    if (error is TmdbException) {
      return error.message;
    }
    if (error is AniListException) {
      return error.message;
    }
    if (error is StateError) {
      return error.message;
    }
    if (error is FormatException) {
      return error.message;
    }
    if (error is FileSystemException) {
      return error.message;
    }
    return error.toString();
  }
}
