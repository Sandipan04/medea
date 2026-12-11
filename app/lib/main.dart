import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';

import 'core/catalog/catalog_models.dart';
import 'core/catalog/catalog_repository.dart';
import 'core/catalog/profile_models.dart';
import 'core/catalog/progress_controller.dart';
import 'core/config/app_preferences_repository.dart';
import 'core/config/config_repository.dart';
import 'core/config/s3_config.dart';
import 'core/player/playback_target.dart';
import 'core/s3/s3_client.dart';
import 'core/sources/local_media_source.dart';
import 'core/sources/source_models.dart';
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

/// Loads the saved configuration and preferences, then routes to onboarding,
/// the navigation shell, or the local-only offline mode.
class AppRoot extends StatefulWidget {
  const AppRoot({super.key});

  @override
  State<AppRoot> createState() => _AppRootState();
}

class _AppRootState extends State<AppRoot> {
  final ConfigRepository _configRepository = ConfigRepository();
  final AppPreferencesRepository _prefsRepository = AppPreferencesRepository();

  S3Config? _config;
  S3Client? _s3;
  CatalogRepository? _catalogRepository;
  AppPreferences? _prefs;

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

    AppPreferences prefs;
    try {
      prefs = await _prefsRepository.load();
    } catch (_) {
      prefs = const AppPreferences(deviceId: '');
    }

    S3Client? nextS3;
    if (config != null && config.isValid) {
      nextS3 = S3Client(config: config);
    }

    // The catalog repository is ALWAYS built so local-only mode works with no
    // S3 client at all.
    final repository = CatalogRepository(
      s3: nextS3,
      deviceId: prefs.deviceId,
      profileId: prefs.activeProfileId,
    );

    if (!mounted) {
      nextS3?.dispose();
      return;
    }

    final previousS3 = _s3;
    setState(() {
      _config = config;
      _s3 = nextS3;
      _prefs = prefs;
      _catalogRepository = repository;
      _loading = false;
      _generation++;
    });
    previousS3?.dispose();
  }

  /// Persists the selected profile and reloads the repository binding.
  Future<void> _selectProfile(String? profileId) async {
    final prefs = _prefs;
    if (prefs == null) {
      return;
    }
    final updated = prefs.copyWith(activeProfileId: profileId);
    await _prefsRepository.save(updated);
    if (!mounted) {
      return;
    }
    await _reloadConfig();
  }

  bool get _hasS3 => _config?.isValid == true && _s3 != null;

  bool get _hasLocal => _prefs?.hasLocalDirectories == true;

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    final prefs = _prefs;
    final catalogRepository = _catalogRepository;
    if (prefs == null || catalogRepository == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    // Zero-setup first launch: neither local folders nor S3 configured yet.
    if (!_hasS3 && !_hasLocal) {
      return SetupScreen(
        repository: _configRepository,
        prefsRepository: _prefsRepository,
        catalogRepository: catalogRepository,
        onboarding: true,
        onSaved: _reloadConfig,
      );
    }

    return MedeaShell(
      key: ValueKey<int>(_generation),
      config: _config,
      s3: _s3,
      repository: catalogRepository,
      configRepository: _configRepository,
      prefsRepository: _prefsRepository,
      prefs: prefs,
      onSettingsSaved: _reloadConfig,
      onProfileSelected: _selectProfile,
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
    required this.prefsRepository,
    required this.prefs,
    required this.onSettingsSaved,
    required this.onProfileSelected,
  });

  final S3Config? config;
  final S3Client? s3;
  final CatalogRepository repository;
  final ConfigRepository configRepository;
  final AppPreferencesRepository prefsRepository;
  final AppPreferences prefs;
  final VoidCallback onSettingsSaved;
  final Future<void> Function(String? profileId) onProfileSelected;

  @override
  State<MedeaShell> createState() => _MedeaShellState();
}

class _MedeaShellState extends State<MedeaShell> {
  int _index = 0;
  late final ProgressController _progressController;

  MediaCatalog? _catalog;
  bool _loadingCatalog = true;
  bool _refreshing = false;
  bool _offline = false;
  ProfileStore _profiles = ProfileStore.empty();

  @override
  void initState() {
    super.initState();
    _progressController = ProgressController(
      repository: widget.repository,
      profileId: widget.prefs.activeProfileId,
      deviceId: widget.prefs.deviceId,
    );
    unawaited(_loadEverything());
  }

  @override
  void dispose() {
    _progressController.dispose();
    super.dispose();
  }

  Future<void> _loadEverything() async {
    await _progressController.load();
    await _loadProfiles();
    await _loadCatalog();
  }

  Future<void> _loadProfiles() async {
    if (widget.s3 == null) {
      return;
    }
    try {
      final profiles = await widget.repository.loadProfiles();
      if (!mounted) {
        return;
      }
      setState(() => _profiles = profiles);
    } catch (error) {
      debugPrint('MedeaShell: failed to load profiles: $error');
    }
  }

  /// Scans every configured local folder for playable media.
  Future<List<MediaItem>> _scanLocal() async {
    final directories = widget.prefs.localDirectories;
    if (directories.isEmpty) {
      return const <MediaItem>[];
    }
    try {
      final source = LocalMediaSource(
        config: LocalSourceConfig(directories: directories),
      );
      return await source.scan();
    } catch (error) {
      debugPrint('MedeaShell: local scan failed: $error');
      return const <MediaItem>[];
    }
  }

  /// Loads remote items (when S3 is connected) and merges them with local scans.
  Future<void> _loadCatalog() async {
    final localItems = await _scanLocal();

    MediaCatalog remote;
    var offline = false;
    if (widget.s3 == null) {
      remote = await widget.repository.loadCatalogFromCache();
    } else {
      try {
        remote = await widget.repository.loadCatalog(forceRefresh: true);
      } catch (_) {
        offline = true;
        remote = await widget.repository.loadCatalogFromCache();
      }
    }

    if (!mounted) {
      return;
    }

    final libraries = remote.libraries.isEmpty
        ? MediaCatalog.initial().libraries
        : remote.libraries;

    final merged = MediaCatalog(
      version: remote.version,
      updatedAt: DateTime.now().toUtc().toIso8601String(),
      libraries: libraries,
      items: <MediaItem>[...remote.items, ...localItems],
    );

    setState(() {
      _catalog = merged;
      _loadingCatalog = false;
      _offline = offline;
    });
  }

  /// Reloads progress, profiles, and the unified catalog.
  Future<void> _refresh() async {
    if (_refreshing) {
      return;
    }
    setState(() => _refreshing = true);
    try {
      await _progressController.load();
      await _loadProfiles();
      await _loadCatalog();
      if (!mounted) {
        return;
      }
      if (_offline) {
        _showError('Cloud storage is unreachable. Showing local library.');
      }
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
          openSubtitlesApiKey: widget.config?.openSubtitlesApiKey,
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

  UserProfile? get _activeProfile {
    final id = widget.prefs.activeProfileId;
    if (id == null) {
      return null;
    }
    return _profiles.byId(id);
  }

  Future<void> _showProfileSwitcher() async {
    if (widget.s3 == null) {
      return;
    }
    if (_profiles.profiles.isEmpty) {
      await _loadProfiles();
    }
    if (!mounted) {
      return;
    }
    final profiles = _profiles.profiles;
    if (profiles.isEmpty) {
      _showError('No profiles found. Create one in Settings.');
      return;
    }

    final selectedId = widget.prefs.activeProfileId;
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        return SimpleDialog(
          title: const Text('Switch Profile'),
          children: <Widget>[
            for (final profile in profiles)
              SimpleDialogOption(
                onPressed: () => Navigator.of(dialogContext).pop(profile.id),
                child: Row(
                  children: <Widget>[
                    Icon(
                      profile.id == selectedId
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                      size: 18,
                    ),
                    const SizedBox(width: 10),
                    Expanded(child: Text(profile.name)),
                    if (profile.hasPin)
                      const Icon(Icons.lock_outline, size: 16),
                  ],
                ),
              ),
          ],
        );
      },
    );

    if (!mounted || result == null || result == selectedId) {
      return;
    }

    final profile = _profiles.byId(result);
    if (profile == null) {
      return;
    }

    if (profile.hasPin) {
      final pin = await _promptPin(profile);
      if (!mounted) {
        return;
      }
      if (pin == null) {
        return;
      }
      if (!verifyPin(profile, pin)) {
        _showError('Incorrect PIN.');
        return;
      }
    }

    await widget.onProfileSelected(profile.id);
  }

  Future<String?> _promptPin(UserProfile profile) async {
    final controller = TextEditingController();
    try {
      return await showDialog<String>(
        context: context,
        builder: (dialogContext) {
          return AlertDialog(
            title: Text('Enter PIN for ${profile.name}'),
            content: TextField(
              controller: controller,
              autofocus: true,
              obscureText: true,
              keyboardType: TextInputType.number,
              maxLength: 4,
              decoration: const InputDecoration(labelText: '4-digit PIN'),
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () =>
                    Navigator.of(dialogContext).pop(controller.text.trim()),
                child: const Text('Unlock'),
              ),
            ],
          );
        },
      );
    } finally {
      controller.dispose();
    }
  }

  Widget _offlineBanner() {
    return Material(
      color: Colors.orange.withValues(alpha: 0.16),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: <Widget>[
            const Icon(Icons.cloud_off_rounded, size: 18),
            const SizedBox(width: 10),
            const Expanded(
              child: Text(
                'Offline — showing local library. Cloud items may be '
                'unavailable until you reconnect.',
                style: TextStyle(fontSize: 12),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _profileBadge({required bool compact}) {
    if (widget.s3 == null) {
      return const SizedBox.shrink();
    }
    return _ProfileBadge(
      label: _activeProfile?.name ?? 'Profile',
      compact: compact,
      onTap: _showProfileSwitcher,
    );
  }

  Widget _bodyWithBanner(Widget body) {
    if (widget.s3 == null || !_offline) {
      return body;
    }
    return Column(
      children: <Widget>[
        _offlineBanner(),
        Expanded(child: body),
      ],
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
      if (widget.s3 != null)
        _ShellPage(
          label: 'Upload',
          icon: Icons.cloud_upload_outlined,
          selectedIcon: Icons.cloud_upload_rounded,
          body: UploaderScreen(
            s3: widget.s3!,
            repository: widget.repository,
            tmdbReadToken: widget.config?.tmdbReadToken,
          ),
        ),
      _ShellPage(
        label: 'Settings',
        icon: Icons.settings_outlined,
        selectedIcon: Icons.settings_rounded,
        body: SetupScreen(
          repository: widget.configRepository,
          prefsRepository: widget.prefsRepository,
          catalogRepository: widget.repository,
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
                    child: Column(
                      children: <Widget>[
                        _RailRefreshButton(
                          spinning: _refreshing,
                          onPressed: _refresh,
                        ),
                        if (widget.s3 != null) ...[
                          const SizedBox(height: 8),
                          _profileBadge(compact: true),
                        ],
                      ],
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
                  child: _bodyWithBanner(
                    IndexedStack(
                      index: safeIndex,
                      children: <Widget>[for (final page in pages) page.body],
                    ),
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
              if (widget.s3 != null) _profileBadge(compact: true),
              _AppBarRefreshButton(spinning: _refreshing, onPressed: _refresh),
              const SizedBox(width: 4),
            ],
          ),
          body: _bodyWithBanner(
            IndexedStack(
              index: safeIndex,
              children: <Widget>[for (final page in pages) page.body],
            ),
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

/// Compact avatar that opens the profile switcher.
class _ProfileBadge extends StatelessWidget {
  const _ProfileBadge({
    required this.label,
    required this.onTap,
    this.compact = true,
  });

  final String label;
  final VoidCallback onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final initial = _initial(label);
    return Tooltip(
      message: 'Switch profile ($label)',
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: compact
            ? Padding(
                padding: const EdgeInsets.all(6),
                child: CircleAvatar(
                  radius: 14,
                  backgroundColor: colors.primary.withValues(alpha: 0.2),
                  child: Text(
                    initial,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: colors.primary,
                    ),
                  ),
                ),
              )
            : Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    CircleAvatar(
                      radius: 12,
                      backgroundColor: colors.primary.withValues(alpha: 0.2),
                      child: Text(
                        initial,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: colors.primary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(label),
                  ],
                ),
              ),
      ),
    );
  }

  static String _initial(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      return '?';
    }
    return trimmed.substring(0, 1).toUpperCase();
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
