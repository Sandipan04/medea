import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';

import 'core/catalog/catalog_models.dart';
import 'core/catalog/catalog_repository.dart';
import 'core/catalog/progress_controller.dart';
import 'core/config/config_repository.dart';
import 'core/config/s3_config.dart';
import 'core/player/playback_target.dart';
import 'core/s3/s3_client.dart';
import 'core/theme/medea_theme.dart';
import 'features/browse/browse_screen.dart';
import 'features/details/details_screen.dart';
import 'features/home/home_screen.dart';
import 'features/setup/setup_screen.dart';
import 'features/uploader/uploader_screen.dart';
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
    return MaterialApp(
      title: 'Medea',
      debugShowCheckedModeBanner: false,
      theme: MedeaTheme.dark(),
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

/// A single destination in the app shell.
class _ShellPage {
  const _ShellPage({
    required this.label,
    required this.icon,
    required this.selectedIcon,
    required this.body,
  });

  final String label;
  final IconData icon;
  final IconData selectedIcon;
  final Widget body;
}

/// Dark navigation shell: compact left rail on wide screens, bottom bar on
/// narrow screens. Details and Watch screens are pushed here so that no feature
/// imports another feature's internals.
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

  MediaCatalog? _catalog;
  bool _loadingCatalog = true;
  bool _refreshing = false;

  @override
  void initState() {
    super.initState();
    _progressController = ProgressController(repository: widget.repository);
    unawaited(_loadInitial());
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

  Future<void> _loadInitial() async {
    await _progressController.load();
    await _loadCatalog(forceRefresh: false);
  }

  Future<void> _loadCatalog({required bool forceRefresh}) async {
    try {
      final catalog = await widget.repository.loadCatalog(
        forceRefresh: forceRefresh,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _catalog = catalog;
        _loadingCatalog = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _catalog ??= MediaCatalog.initial();
        _loadingCatalog = false;
      });
      _showError('Failed to load catalog: $error');
    }
  }

  /// Reloads `catalog.json` and `progress.json` from Garage.
  Future<void> _refresh() async {
    if (_refreshing) {
      return;
    }
    setState(() => _refreshing = true);
    try {
      await _progressController.load();
      final catalog = await widget.repository.loadCatalog(forceRefresh: true);
      if (!mounted) {
        return;
      }
      setState(() => _catalog = catalog);
    } catch (error) {
      _showError('Refresh failed: $error');
    } finally {
      if (mounted) {
        setState(() => _refreshing = false);
      }
    }
  }

  void _openItem(MediaItem item) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DetailsScreen(
          item: item,
          s3: widget.s3,
          progressController: _progressController,
          onPlayTarget: _openPlayTarget,
        ),
      ),
    );
  }

  void _openPlayTarget(PlaybackTarget target) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => WatchScreen(
          target: target,
          s3: widget.s3,
          progressController: _progressController,
        ),
      ),
    );
  }

  void _showError(String message) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        backgroundColor: MedeaColors.surfaceHigh,
        content: Text(message),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final catalog = _catalog;
    if (_loadingCatalog || catalog == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    final pages = <_ShellPage>[
      _ShellPage(
        label: 'Home',
        icon: Icons.home_outlined,
        selectedIcon: Icons.home_rounded,
        body: HomeScreen(
          catalog: catalog,
          s3: widget.s3,
          progressController: _progressController,
          onOpenItem: _openItem,
          onPlayTarget: _openPlayTarget,
          onRefresh: _refresh,
        ),
      ),
      _ShellPage(
        label: 'Browse',
        icon: Icons.search_outlined,
        selectedIcon: Icons.search_rounded,
        body: BrowseScreen(
          catalog: catalog,
          s3: widget.s3,
          onOpenItem: _openItem,
        ),
      ),
      if (_showUpload)
        _ShellPage(
          label: 'Upload',
          icon: Icons.cloud_upload_outlined,
          selectedIcon: Icons.cloud_upload_rounded,
          body: UploaderScreen(
            s3: widget.s3,
            repository: widget.repository,
            tmdbReadToken: widget.config.tmdbReadToken,
          ),
        ),
      _ShellPage(
        label: 'Settings',
        icon: Icons.settings_outlined,
        selectedIcon: Icons.settings_rounded,
        body: SetupScreen(
          repository: widget.configRepository,
          onSaved: widget.onSettingsSaved,
        ),
      ),
    ];

    final safeIndex = _index.clamp(0, pages.length - 1);

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 800;
        if (wide) {
          return Scaffold(
            body: Row(
              children: <Widget>[
                NavigationRail(
                  selectedIndex: safeIndex,
                  onDestinationSelected: (value) =>
                      setState(() => _index = value),
                  labelType: NavigationRailLabelType.all,
                  leading: Padding(
                    padding: const EdgeInsets.only(top: 12, bottom: 8),
                    child: _RailRefreshButton(
                      spinning: _refreshing,
                      onPressed: _refresh,
                    ),
                  ),
                  trailing: const Padding(
                    padding: EdgeInsets.only(top: 12),
                    child: _RailBrand(),
                  ),
                  destinations: <NavigationRailDestination>[
                    for (final page in pages)
                      NavigationRailDestination(
                        icon: Icon(page.icon),
                        selectedIcon: Icon(page.selectedIcon),
                        label: Text(page.label),
                      ),
                  ],
                ),
                const VerticalDivider(width: 1),
                Expanded(
                  child: IndexedStack(
                    index: safeIndex,
                    children: <Widget>[for (final page in pages) page.body],
                  ),
                ),
              ],
            ),
          );
        }

        return Scaffold(
          appBar: AppBar(
            title: Text(pages[safeIndex].label),
            actions: <Widget>[
              _AppBarRefreshButton(spinning: _refreshing, onPressed: _refresh),
              const SizedBox(width: 4),
            ],
          ),
          body: IndexedStack(
            index: safeIndex,
            children: <Widget>[for (final page in pages) page.body],
          ),
          bottomNavigationBar: NavigationBar(
            selectedIndex: safeIndex,
            onDestinationSelected: (value) => setState(() => _index = value),
            destinations: <NavigationDestination>[
              for (final page in pages)
                NavigationDestination(
                  icon: Icon(page.icon),
                  selectedIcon: Icon(page.selectedIcon),
                  label: page.label,
                ),
            ],
          ),
        );
      },
    );
  }
}

/// Refresh control shown at the top of the desktop [NavigationRail].
class _RailRefreshButton extends StatelessWidget {
  const _RailRefreshButton({required this.spinning, required this.onPressed});

  final bool spinning;
  final Future<void> Function() onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: 'Refresh library',
      onPressed: spinning ? null : () => onPressed(),
      icon: spinning
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.refresh_rounded),
    );
  }
}

/// Refresh control used in the narrow-layout [AppBar].
class _AppBarRefreshButton extends StatelessWidget {
  const _AppBarRefreshButton({required this.spinning, required this.onPressed});

  final bool spinning;
  final Future<void> Function() onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: 'Refresh library',
      onPressed: spinning ? null : () => onPressed(),
      icon: spinning
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.refresh_rounded),
    );
  }
}

/// Wordmark shown at the bottom of the desktop rail.
class _RailBrand extends StatelessWidget {
  const _RailBrand();

  @override
  Widget build(BuildContext context) {
    return RotatedBox(
      quarterTurns: 3,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Text(
          'MEDEA',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            letterSpacing: 4,
            color: MedeaColors.textSecondary.withValues(alpha: 0.7),
          ),
        ),
      ),
    );
  }
}
