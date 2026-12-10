import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';

import 'core/catalog/catalog_models.dart';
import 'core/catalog/catalog_repository.dart';
import 'core/catalog/progress_controller.dart';
import 'core/config/config_repository.dart';
import 'core/config/s3_config.dart';
import 'core/s3/s3_client.dart';
import 'features/setup/setup_screen.dart';
import 'features/uploader/uploader_screen.dart';
import 'features/watch/playback_target.dart';
import 'features/watch/watch_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();

  // Keep image memory predictable on low-RAM devices (global 50 MB budget).
  PaintingBinding.instance.imageCache.maximumSizeBytes = 50 << 20;

  runApp(const MedeaApp());
}

class MedeaApp extends StatelessWidget {
  const MedeaApp({super.key});

  @override
  Widget build(BuildContext context) {
    final colorScheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFFE50914),
      brightness: Brightness.dark,
    );

    return MaterialApp(
      title: 'Medea',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        colorScheme: colorScheme,
        scaffoldBackgroundColor: const Color(0xFF0B0B0F),
        inputDecorationTheme: const InputDecorationTheme(
          filled: true,
          fillColor: Color(0xFF15151C),
          border: OutlineInputBorder(),
        ),
      ),
      home: const AppRoot(),
    );
  }
}

/// Loads the saved configuration and routes to setup or the navigation shell.
class AppRoot extends StatefulWidget {
  const AppRoot({super.key});

  @override
  State<AppRoot> createState() => _AppRootState();
}

class _AppRootState extends State<AppRoot> {
  final ConfigRepository _configRepository = ConfigRepository();

  S3Config? _config;
  S3Client? _s3;
  CatalogRepository? _catalogRepository;

  bool _loading = true;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_reloadConfig());
  }

  @override
  void dispose() {
    _s3?.dispose();
    super.dispose();
  }

  Future<void> _reloadConfig() async {
    S3Config? config;
    try {
      config = await _configRepository.load();
    } on ConfigStorageException {
      config = null;
    }

    S3Client? nextS3;
    if (config != null && config.isValid) {
      nextS3 = S3Client(config: config);
    }

    if (!mounted) {
      nextS3?.dispose();
      return;
    }

    final previousS3 = _s3;
    setState(() {
      _config = config;
      _s3 = nextS3;
      _catalogRepository = nextS3 == null
          ? null
          : CatalogRepository(s3: nextS3);
      _loading = false;
      _generation++;
    });
    previousS3?.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    final config = _config;
    final s3 = _s3;
    final catalogRepository = _catalogRepository;

    if (config == null ||
        !config.isValid ||
        s3 == null ||
        catalogRepository == null) {
      return SetupScreen(repository: _configRepository, onSaved: _reloadConfig);
    }

    return MedeaShell(
      key: ValueKey<int>(_generation),
      config: config,
      s3: s3,
      repository: catalogRepository,
      configRepository: _configRepository,
      onSettingsSaved: _reloadConfig,
    );
  }
}

/// Minimal dark navigation shell with Library, Upload and Settings.
class MedeaShell extends StatefulWidget {
  const MedeaShell({
    super.key,
    required this.config,
    required this.s3,
    required this.repository,
    required this.configRepository,
    required this.onSettingsSaved,
  });

  final S3Config config;
  final S3Client s3;
  final CatalogRepository repository;
  final ConfigRepository configRepository;
  final VoidCallback onSettingsSaved;

  @override
  State<MedeaShell> createState() => _MedeaShellState();
}

class _MedeaShellState extends State<MedeaShell> {
  int _index = 0;
  late final ProgressController _progressController;

  @override
  void initState() {
    super.initState();
    _progressController = ProgressController(repository: widget.repository);
    unawaited(_progressController.load());
  }

  @override
  void dispose() {
    _progressController.dispose();
    super.dispose();
  }

  bool get _showUpload {
    return switch (defaultTargetPlatform) {
      TargetPlatform.linux ||
      TargetPlatform.macOS ||
      TargetPlatform.windows => true,
      _ => false,
    };
  }

  @override
  Widget build(BuildContext context) {
    final pages = <Widget>[
      _LibraryPreview(
        repository: widget.repository,
        s3: widget.s3,
        progressController: _progressController,
      ),
      if (_showUpload)
        UploaderScreen(
          s3: widget.s3,
          repository: widget.repository,
          tmdbReadToken: widget.config.tmdbReadToken,
        ),
      SetupScreen(
        repository: widget.configRepository,
        onSaved: widget.onSettingsSaved,
      ),
    ];

    final destinations = <NavigationDestination>[
      const NavigationDestination(
        icon: Icon(Icons.video_library_outlined),
        selectedIcon: Icon(Icons.video_library),
        label: 'Library',
      ),
      if (_showUpload)
        const NavigationDestination(
          icon: Icon(Icons.cloud_upload_outlined),
          selectedIcon: Icon(Icons.cloud_upload),
          label: 'Upload',
        ),
      const NavigationDestination(
        icon: Icon(Icons.settings_outlined),
        selectedIcon: Icon(Icons.settings),
        label: 'Settings',
      ),
    ];

    final safeIndex = _index.clamp(0, pages.length - 1);

    return Scaffold(
      body: IndexedStack(index: safeIndex, children: pages),
      bottomNavigationBar: NavigationBar(
        selectedIndex: safeIndex,
        onDestinationSelected: (value) => setState(() => _index = value),
        destinations: destinations,
      ),
    );
  }
}

/// Minimal catalog preview. The full browsing UI arrives in Phase 4.
class _LibraryPreview extends StatefulWidget {
  const _LibraryPreview({
    required this.repository,
    required this.s3,
    required this.progressController,
  });

  final CatalogRepository repository;
  final S3Client s3;
  final ProgressController progressController;

  @override
  State<_LibraryPreview> createState() => _LibraryPreviewState();
}

class _LibraryPreviewState extends State<_LibraryPreview> {
  MediaCatalog? _catalog;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load(forceRefresh: false));
  }

  Future<void> _load({required bool forceRefresh}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final catalog = await widget.repository.loadCatalog(
        forceRefresh: forceRefresh,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _catalog = catalog;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = 'Could not load the catalog: $error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final catalog = _catalog;
    final items = catalog?.items ?? const <MediaItem>[];

    return Scaffold(
      appBar: AppBar(
        title: const Text('Library'),
        actions: <Widget>[
          IconButton(
            tooltip: 'Refresh',
            onPressed: _loading ? null : () => _load(forceRefresh: true),
            icon: _loading
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Builder(
        builder: (context) {
          if (_loading && catalog == null) {
            return const Center(child: CircularProgressIndicator());
          }
          if (_error != null && items.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: SelectableText(
                  _error!,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: colors.error),
                ),
              ),
            );
          }
          if (items.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  'Your library is empty.\n'
                  'Use the Upload tab to add your first title.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: colors.onSurfaceVariant),
                ),
              ),
            );
          }
          return ListView.builder(
            padding: const EdgeInsets.symmetric(vertical: 8),
            itemCount: items.length,
            itemBuilder: (context, index) {
              final item = items[index];
              return _LibraryItemTile(
                item: item,
                s3: widget.s3,
                libraryName: _libraryName(catalog, item.libraryId),
                progressController: widget.progressController,
                onTap: () => _openItem(item),
              );
            },
          );
        },
      ),
    );
  }

  static String _libraryName(MediaCatalog? catalog, String libraryId) {
    if (catalog != null) {
      for (final library in catalog.libraries) {
        if (library.id == libraryId) {
          return library.name;
        }
      }
    }
    return libraryId;
  }

  void _openItem(MediaItem item) {
    if (item.isMovie) {
      _openMovie(item);
    } else {
      unawaited(_showEpisodes(item));
    }
  }

  void _openMovie(MediaItem item) {
    final storageKey = item.storageKey;
    if (storageKey == null || storageKey.isEmpty) {
      _showMessage('This title has no video file yet.');
      return;
    }
    _pushPlayback(
      PlaybackTarget(
        itemId: item.id,
        title: item.title,
        storageKey: storageKey,
        externalSubtitles: item.subtitles,
      ),
    );
  }

  Future<void> _showEpisodes(MediaItem item) async {
    final episodes = <EpisodeItem>[...item.episodes]
      ..sort((a, b) {
        final season = a.seasonNumber.compareTo(b.seasonNumber);
        return season != 0
            ? season
            : a.episodeNumber.compareTo(b.episodeNumber);
      });
    if (episodes.isEmpty) {
      _showMessage('This title has no episodes yet.');
      return;
    }

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF15151C),
      isScrollControlled: true,
      builder: (sheetContext) {
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(sheetContext).size.height * 0.7,
            ),
            child: AnimatedBuilder(
              animation: widget.progressController,
              builder: (context, _) {
                return ListView.builder(
                  shrinkWrap: true,
                  itemCount: episodes.length + 1,
                  itemBuilder: (context, index) {
                    if (index == 0) {
                      return ListTile(
                        dense: true,
                        title: Text(
                          item.title,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text('${episodes.length} episodes'),
                      );
                    }
                    final episode = episodes[index - 1];
                    return _EpisodeTile(
                      episode: episode,
                      progress: widget.progressController.progressFor(
                        episode.id,
                      ),
                      onTap: () {
                        Navigator.of(sheetContext).pop();
                        _openEpisode(item, episode);
                      },
                    );
                  },
                );
              },
            ),
          ),
        );
      },
    );
  }

  void _openEpisode(MediaItem item, EpisodeItem episode) {
    if (episode.storageKey.isEmpty) {
      _showMessage('This episode has no video file yet.');
      return;
    }
    final subtitleLabel =
        'S${episode.seasonNumber.toString().padLeft(2, '0')} '
        'E${episode.episodeNumber.toString().padLeft(2, '0')} — '
        '${episode.title}';
    _pushPlayback(
      PlaybackTarget(
        itemId: episode.id,
        title: item.title,
        subtitle: subtitleLabel,
        storageKey: episode.storageKey,
        externalSubtitles: episode.subtitles,
      ),
    );
  }

  void _pushPlayback(PlaybackTarget target) {
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => WatchScreen(
            target: target,
            s3: widget.s3,
            progressController: widget.progressController,
          ),
        ),
      ),
    );
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }
}

class _LibraryItemTile extends StatelessWidget {
  const _LibraryItemTile({
    required this.item,
    required this.s3,
    required this.libraryName,
    required this.progressController,
    required this.onTap,
  });

  final MediaItem item;
  final S3Client s3;
  final String libraryName;
  final ProgressController progressController;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final posterKey = item.posterKey;
    final subtitleParts = <String>[
      libraryName,
      if (item.year != null) '${item.year}',
      if (!item.isMovie) '${item.episodes.length} episodes',
    ];

    return AnimatedBuilder(
      animation: progressController,
      builder: (context, _) {
        final movieProgress = item.isMovie
            ? progressController.progressFor(item.id)
            : null;
        final watchedEpisodes = item.isMovie
            ? 0
            : item.episodes
                  .where(
                    (episode) =>
                        progressController.progressFor(episode.id)?.completed ??
                        false,
                  )
                  .length;

        return ListTile(
          onTap: onTap,
          leading: SizedBox(
            width: 44,
            height: 64,
            child: posterKey == null
                ? _placeholder(colors)
                : ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: Image.network(
                      s3.presignGetUrl(posterKey).toString(),
                      fit: BoxFit.cover,
                      cacheWidth: 88,
                      errorBuilder: (_, _, _) => _placeholder(colors),
                    ),
                  ),
          ),
          title: Text(item.title),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(subtitleParts.join(' · ')),
              if (movieProgress != null &&
                  !movieProgress.completed &&
                  movieProgress.fraction > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: LinearProgressIndicator(value: movieProgress.fraction),
                ),
            ],
          ),
          trailing: _trailing(colors, movieProgress, watchedEpisodes),
        );
      },
    );
  }

  Widget? _trailing(
    ColorScheme colors,
    WatchProgress? movieProgress,
    int watchedEpisodes,
  ) {
    if (!item.isMovie) {
      if (item.episodes.isNotEmpty && watchedEpisodes == item.episodes.length) {
        return const _Badge(label: 'Watched');
      }
      if (watchedEpisodes > 0) {
        return Text(
          '$watchedEpisodes/${item.episodes.length}',
          style: TextStyle(color: colors.onSurfaceVariant),
        );
      }
      return null;
    }

    if (movieProgress?.completed ?? false) {
      return const _Badge(label: 'Watched');
    }
    if (item.rating != null) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          const Icon(Icons.star, size: 16, color: Colors.amber),
          const SizedBox(width: 4),
          Text(item.rating!.toStringAsFixed(1)),
        ],
      );
    }
    return null;
  }

  Widget _placeholder(ColorScheme colors) {
    return Container(
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Icon(
        item.isMovie ? Icons.movie : Icons.tv,
        size: 22,
        color: colors.onSurfaceVariant,
      ),
    );
  }
}

/// A single episode row inside the temporary episode-list sheet.
class _EpisodeTile extends StatelessWidget {
  const _EpisodeTile({
    required this.episode,
    required this.progress,
    required this.onTap,
  });

  final EpisodeItem episode;
  final WatchProgress? progress;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final watched = progress?.completed ?? false;
    final fraction = progress?.fraction ?? 0;
    final label =
        'S${episode.seasonNumber.toString().padLeft(2, '0')} '
        'E${episode.episodeNumber.toString().padLeft(2, '0')} — '
        '${episode.title}';

    return ListTile(
      onTap: onTap,
      leading: Icon(
        watched ? Icons.check_circle : Icons.play_circle_outline,
        color: watched ? Colors.green : null,
      ),
      title: Text(label),
      subtitle: !watched && progress != null && fraction > 0
          ? Padding(
              padding: const EdgeInsets.only(top: 4),
              child: LinearProgressIndicator(value: fraction),
            )
          : null,
    );
  }
}

/// Small rounded status chip (e.g. `Watched`).
class _Badge extends StatelessWidget {
  const _Badge({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: colors.primaryContainer,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        label,
        style: TextStyle(fontSize: 11, color: colors.onPrimaryContainer),
      ),
    );
  }
}
