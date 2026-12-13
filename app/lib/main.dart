import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';

import 'core/catalog/catalog_models.dart';
import 'core/catalog/catalog_dedup.dart';
import 'core/catalog/catalog_repository.dart';
import 'core/catalog/item_deletion_service.dart';
import 'core/catalog/profile_models.dart';
import 'core/catalog/progress_controller.dart';
import 'core/config/app_preferences_repository.dart';
import 'core/config/config_repository.dart';
import 'core/config/integrations_config.dart';
import 'core/metadata/metadata_service.dart';
import 'core/metadata/schedule_service.dart';
import 'core/player/playback_target.dart';
import 'core/s3/s3_client.dart';
import 'core/server/medea_server_client.dart';
import 'core/sources/catalog_aggregator.dart';
import 'core/sources/local_media_source.dart';
import 'core/sources/local_override_store.dart';
import 'core/sources/source_models.dart';
import 'core/sources/source_registry.dart';
import 'core/theme/medea_theme.dart';
import 'features/browse/browse_screen.dart';
import 'features/details/details_screen.dart';
import 'features/details/metadata_editor_sheet.dart';
import 'features/home/home_screen.dart';
import 'features/schedule/schedule_screen.dart';
import 'features/setup/setup_screen.dart';
import 'features/setup/server_admin_screen.dart';
import 'features/storage/storage_screen.dart';
import 'features/storage/transfer_sheet.dart';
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
    return const AppRoot();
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
  final SourceRegistryRepository _registryRepository = SourceRegistryRepository();
  final IntegrationsRepository _integrationsRepository = IntegrationsRepository();

  SourceRegistry _registry = SourceRegistry.empty();
  SourceRuntime? _runtime;
  IntegrationsConfig _integrations = IntegrationsConfig.empty;
  CatalogRepository? _catalogRepository;
  AppPreferences? _prefs;
  MedeaAccent _accent = MedeaAccent.crimson;

  bool _loading = true;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_reloadConfig());
  }

  @override
  void dispose() {
    _runtime?.dispose();
    super.dispose();
  }

  Future<void> _reloadConfig() async {
    AppPreferences prefs;
    try {
      prefs = await _prefsRepository.load();
    } catch (_) {
      prefs = const AppPreferences(deviceId: '');
    }

    SourceRegistry registry;
    try {
      registry = await _registryRepository.load();
    } catch (_) {
      registry = SourceRegistry.empty();
    }

    IntegrationsConfig integrations;
    try {
      integrations = await _integrationsRepository.load();
    } catch (_) {
      integrations = IntegrationsConfig.empty;
    }

    final runtime = SourceRuntime(registry: registry);

    // The catalog repository is ALWAYS built so local-only mode works with no
    // S3 client at all.
    final repository = CatalogRepository(
      s3: runtime.s3For(null),
      deviceId: prefs.deviceId,
      profileId: prefs.activeClientProfileId ?? prefs.activeProfileId,
    );

    if (!mounted) {
      runtime.dispose();
      return;
    }

    final previousRuntime = _runtime;
    setState(() {
      _registry = registry;
      _runtime = runtime;
      _integrations = integrations;
      _prefs = prefs;
      _accent = prefs.accent;
      _catalogRepository = repository;
      _loading = false;
      _generation++;
    });
    previousRuntime?.dispose();
  }

  /// Persists the chosen accent preset and retints the whole app.
  Future<void> _setAccent(MedeaAccent accent) async {
    if (accent == _accent) {
      return;
    }
    setState(() => _accent = accent);
    final prefs = _prefs;
    if (prefs == null) {
      return;
    }
    final updated = prefs.copyWith(accent: accent);
    try {
      await _prefsRepository.save(updated);
      if (mounted) {
        setState(() => _prefs = updated);
      }
    } catch (error) {
      debugPrint('AppRoot: failed to persist accent: $error');
    }
  }

  /// Persists the selected profile and reloads the repository binding.
  Future<void> _selectProfile(String? profileId) async {
    final prefs = _prefs;
    if (prefs == null) {
      return;
    }
    final updated = prefs.copyWith(activeProfileId: profileId);
    await _prefsRepository.save(updated);

    // Keep every raw-S3 source's active profile in sync.
    final rawS3Sources = _registry.rawS3Sources;
    if (rawS3Sources.isNotEmpty) {
      var next = _registry;
      for (final source in rawS3Sources) {
        next = next.withEntry(source.copyWith(activeProfileId: profileId));
      }
      await _registryRepository.save(next);
    }

    if (!mounted) {
      return;
    }
    await _reloadConfig();
  }

  /// Persists the selected client profile and reloads the repository binding so
  /// local progress, per-device sync and catalog filtering follow the profile.
  Future<void> _selectClientProfile(String? clientProfileId) async {
    final prefs = _prefs;
    if (prefs == null) {
      return;
    }
    final updated = prefs.copyWith(activeClientProfileId: clientProfileId);
    await _prefsRepository.save(updated);

    if (!mounted) {
      return;
    }
    await _reloadConfig();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Medea',
      debugShowCheckedModeBanner: false,
      theme: MedeaTheme.dark(accent: _accent),
      home: _buildHome(),
    );
  }

  Widget _buildHome() {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    final prefs = _prefs;
    final catalogRepository = _catalogRepository;
    final runtime = _runtime;
    if (prefs == null || catalogRepository == null || runtime == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    // Zero-setup first launch: no sources configured yet.
    if (_registry.isEmpty) {
      return SetupScreen(
        repository: _configRepository,
        prefsRepository: _prefsRepository,
        catalogRepository: catalogRepository,
        registry: _registry,
        registryRepository: _registryRepository,
        integrations: _integrations,
        integrationsRepository: _integrationsRepository,
        onboarding: true,
        onSaved: _reloadConfig,
      );
    }

    return MedeaShell(
      key: ValueKey<int>(_generation),
      registry: _registry,
      runtime: runtime,
      integrations: _integrations,
      integrationsRepository: _integrationsRepository,
      registryRepository: _registryRepository,
      repository: catalogRepository,
      configRepository: _configRepository,
      prefsRepository: _prefsRepository,
      prefs: prefs,
      onSettingsSaved: _reloadConfig,
      onProfileSelected: _selectProfile,
      onClientProfileSelected: _selectClientProfile,
      accent: _accent,
      onAccentChanged: _setAccent,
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
    required this.registry,
    required this.runtime,
    required this.integrations,
    required this.integrationsRepository,
    required this.registryRepository,
    required this.repository,
    required this.configRepository,
    required this.prefsRepository,
    required this.prefs,
    required this.onSettingsSaved,
    required this.onProfileSelected,
    required this.onClientProfileSelected,
    required this.accent,
    required this.onAccentChanged,
  });

  final SourceRegistry registry;
  final SourceRuntime runtime;
  final IntegrationsConfig integrations;
  final IntegrationsRepository integrationsRepository;
  final SourceRegistryRepository registryRepository;
  final CatalogRepository repository;
  final ConfigRepository configRepository;
  final AppPreferencesRepository prefsRepository;
  final AppPreferences prefs;
  final VoidCallback onSettingsSaved;
  final Future<void> Function(String? profileId) onProfileSelected;

  /// Invoked when the user switches the active [ClientProfile].
  final Future<void> Function(String? clientProfileId) onClientProfileSelected;

  /// The app-wide accent preset currently applied to the theme.
  final MedeaAccent accent;

  /// Invoked from Settings when the user changes the accent.
  final ValueChanged<MedeaAccent> onAccentChanged;

  @override
  State<MedeaShell> createState() => _MedeaShellState();
}

class _MedeaShellState extends State<MedeaShell> {
  int _index = 0;

  /// Sentinel value returned by the profile dialog when the user taps
  /// "Create Profile". Never a real profile id.
  static const String _createProfileSentinel = '__create_profile__';
  late final ProgressController _progressController;
  late final LocalOverrideStore _localOverrideStore;
  late final MetadataService _metadataService;
  late final ScheduleService _scheduleService;

  MediaCatalog? _catalog;
  bool _loadingCatalog = true;
  bool _refreshing = false;
  bool _offline = false;
  ClientProfileStore _clientProfiles = ClientProfileStore.empty();

  S3Client? get _primaryS3 => widget.runtime.s3For(null);
  MedeaServerClient? get _primaryServer => widget.runtime.serverFor(null);
  bool get _hasRawS3 => _primaryS3 != null;
  bool get _hasAdminServer =>
      widget.runtime.serverSources.any((source) => source.isAdmin);
  bool get _canUpload => _hasRawS3 || _hasAdminServer;

  @override
  void initState() {
    super.initState();
    _localOverrideStore = LocalOverrideStore();
    _metadataService = MetadataService(
      runtime: widget.runtime,
      integrations: widget.integrations,
      localOverrideStore: _localOverrideStore,
    );
    final server = _primaryServer;
    _scheduleService = ScheduleService();
    _progressController = ProgressController(
      repository: widget.repository,
      profileId:
          widget.prefs.activeClientProfileId ?? widget.prefs.activeProfileId,
      deviceId: widget.prefs.deviceId,
      fetchRemote: server == null ? null : () => server.fetchProgress(),
      pushRemote: server == null
          ? null
          : (progress) => server.upsertProgress(progress),
    );
    unawaited(_loadEverything());
  }

  @override
  void dispose() {
    _progressController.dispose();
    _scheduleService.dispose();
    super.dispose();
  }

  Future<void> _loadEverything() async {
    await _progressController.load();
    await _loadProfiles();
    await _loadCatalog();
  }

  Future<void> _loadProfiles() async {
    // Client profiles live on this device and are always available.
    try {
      final clientProfiles = await widget.repository.loadClientProfiles();
      if (mounted) {
        setState(() => _clientProfiles = clientProfiles);
      }
    } catch (error) {
      debugPrint('MedeaShell: failed to load client profiles: $error');
    }
  }

  /// Loads every enabled source's catalog concurrently, tolerating any single
  /// source being unreachable so one dead server or bucket never blocks the
  /// rest.
  Future<void> _loadCatalog() async {
    final overrides = await _localOverrideStore.load();
    var anyOffline = false;
    final result = await aggregateSourceCatalogs(
      sources: widget.registry.enabledEntries,
      load: (source) => _loadSource(source, overrides, () => anyOffline = true),
    );
    if (result.hasFailures) {
      anyOffline = true;
    }

    if (!mounted) {
      return;
    }

    final libraries = result.libraries.isEmpty
        ? MediaCatalog.initial().libraries
        : result.libraries;

    final sourceLabels = <String, String>{
      for (final entry in widget.registry.entries) entry.id: entry.label,
    };
    final deduped = mergeDuplicateCatalogItems(
      result.items,
      sourceLabels: sourceLabels,
    );
    final items = filterItemsForProfile(deduped, _allowedSourceIds);

    final merged = MediaCatalog(
      version: 1,
      updatedAt: DateTime.now().toUtc().toIso8601String(),
      libraries: libraries,
      items: items,
    );

    setState(() {
      _catalog = merged;
      _loadingCatalog = false;
      _offline = anyOffline;
    });
  }

  /// Loads one source's items, falling back to its per-source cache when the
  /// remote is unreachable.
  Future<List<MediaItem>> _loadSource(
    MediaSourceEntry source,
    Map<String, MediaItem> overrides,
    VoidCallback markOffline,
  ) async {
    if (source is MedeaServerSource) {
      final client = widget.runtime.serverFor(source.id);
      if (client == null) {
        return const <MediaItem>[];
      }
      try {
        final catalog = await client.fetchCatalog(sourceId: source.id);
        return catalog.items;
      } catch (error) {
        debugPrint('MedeaShell: server source "${source.id}" offline: $error');
        markOffline();
        final cache = CatalogRepository(
          s3: null,
          cacheDirectory: await _cacheDirFor(source.id),
        );
        final cached = await cache.loadCatalogFromCache();
        return <MediaItem>[
          for (final item in cached.items)
            item.copyWith(
              sourceType: MediaSourceType.medeaServer,
              sourceId: source.id,
            ),
        ];
      }
    }

    if (source is RawS3Source) {
      final repository = CatalogRepository(
        s3: widget.runtime.s3For(source.id),
        cacheDirectory: await _cacheDirFor(source.id),
        deviceId: widget.prefs.deviceId,
      );
      try {
        final catalog = await repository.loadCatalog(forceRefresh: true);
        return catalog.items;
      } catch (error) {
        debugPrint('MedeaShell: raw S3 source "${source.id}" offline: $error');
        markOffline();
        final cached = await repository.loadCatalogFromCache();
        return <MediaItem>[
          for (final item in cached.items)
            item.copyWith(
              sourceType: MediaSourceType.rawS3,
              sourceId: source.id,
            ),
        ];
      }
    }

    if (source is LocalFolderSource) {
      try {
        final local = LocalMediaSource(
          config: LocalSourceConfig(
            directories: <String>[source.directoryPath],
          ),
          sourceId: source.id,
        );
        return await local.scan(overrides: overrides);
      } catch (error) {
        debugPrint('MedeaShell: local source "${source.id}" failed: $error');
        return const <MediaItem>[];
      }
    }

    return const <MediaItem>[];
  }

  Future<Directory> _cacheDirFor(String sourceId) async {
    final support = await getApplicationSupportDirectory();
    return Directory('${support.path}/medea/sources/$sourceId');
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
          s3: widget.runtime.s3For(item.sourceId),
          progressController: _progressController,
          onPlayTarget: _openPlayTarget,
          onSearchMetadata: (provider, query, isTv) => _metadataService.search(
            sourceId: item.sourceId,
            query: query,
            isTv: isTv,
            anilist: provider == MetadataProvider.anilist,
          ),
          onSaveMetadata: _saveMetadata,
          onItemUpdated: _patchCatalogItem,
          onFetchEpisodeDetails: (item, season) =>
              _metadataService.fetchEpisodeDetails(
                item,
                seasonNumber: season,
              ),
          scheduleSource: _scheduleService,
          tmdbToken: widget.integrations.tmdbReadToken,
          onTransfer: _openTransferForItem,
          deletionService: ItemDeletionService(
            runtime: widget.runtime,
            refreshCatalog: _loadCatalog,
          ),
        ),
      ),
    );
  }

  /// Opens the Server Admin console for an admin [MedeaServerSource], owning a
  /// short-lived client so nothing leaks when the route closes.
  Future<void> _openServerAdminForSource(MedeaServerSource source) async {
    final client = MedeaServerClient(config: source.toServerConfig());
    try {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ServerAdminScreen(client: client, source: source),
        ),
      );
    } finally {
      client.dispose();
    }
  }

  /// Opens the cross-storage transfer flow for a single item.
  Future<void> _openTransferForItem(MediaItem item) async {
    await showTransferSheet(
      context,
      runtime: widget.runtime,
      catalog: _catalog ?? MediaCatalog.initial(),
      registryRepository: widget.registryRepository,
      preselectedItem: item,
      onCompleted: () {
        unawaited(_loadCatalog());
      },
    );
  }

  /// Pushes the Storage & Transfers screen.
  void _openStorageScreen() {
    final catalog = _catalog;
    if (catalog == null) {
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => StorageScreen(
          runtime: widget.runtime,
          catalog: catalog,
          registry: widget.registry,
          registryRepository: widget.registryRepository,
          onRegistryChanged: () => unawaited(_loadCatalog()),
        ),
      ),
    );
  }

  Future<MediaItem> _saveMetadata(MediaItem edited) async {
    final saved = await _metadataService.saveItem(
      sourceId: edited.sourceId,
      item: edited,
    );
    if (mounted) {
      // Patch immediately so Home/Browse show the new poster without waiting for
      // a full reload, then reconcile in the background.
      _patchCatalogItem(saved);
      unawaited(_loadCatalog());
    }
    return saved;
  }

  /// Replaces a single item in the in-memory catalog by id.
  void _patchCatalogItem(MediaItem updated) {
    final catalog = _catalog;
    if (catalog == null) {
      return;
    }
    final items = <MediaItem>[
      for (final item in catalog.items)
        item.id == updated.id ? updated : item,
    ];
    setState(() => _catalog = catalog.copyWith(items: items));
  }

  void _openPlayTarget(PlaybackTarget target) {
    final s3 = widget.runtime.s3For(target.sourceId);
    final serverClient = target.sourceType == MediaSourceType.medeaServer
        ? widget.runtime.serverFor(target.sourceId)
        : null;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => WatchScreen(
          target: target,
          s3: s3,
          serverClient: serverClient,
          runtime: widget.runtime,
          progressController: _progressController,
          openSubtitlesApiKey: widget.integrations.openSubtitlesApiKey,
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

  ClientProfile? get _activeClientProfile {
    final id = widget.prefs.activeClientProfileId;
    if (id == null) {
      return null;
    }
    return _clientProfiles.byId(id);
  }

  /// Source ids the active client profile may see, or `null` for all sources.
  List<String>? get _allowedSourceIds => _activeClientProfile?.sourceFilter;

  Future<void> _showProfileSwitcher() async {
    if (_clientProfiles.profiles.isEmpty) {
      await _loadProfiles();
    }
    if (!mounted) {
      return;
    }
    final profiles = _clientProfiles.profiles;

    final selectedId = widget.prefs.activeClientProfileId;
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        return SimpleDialog(
          title: const Text('Profiles'),
          children: <Widget>[
            if (profiles.isEmpty)
              const Padding(
                padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
                child: Text(
                  'No profiles yet. Create one to separate watch history and '
                  'choose which sources it can see.',
                  style: TextStyle(fontSize: 12),
                ),
              ),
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
            const Divider(height: 1),
            SimpleDialogOption(
              onPressed: () =>
                  Navigator.of(dialogContext).pop(_createProfileSentinel),
              child: Row(
                children: <Widget>[
                  const Icon(Icons.add_rounded, size: 18),
                  const SizedBox(width: 10),
                  const Text('Create Profile'),
                ],
              ),
            ),
          ],
        );
      },
    );

    if (!mounted || result == null) {
      return;
    }
    if (result == _createProfileSentinel) {
      await _createAndSelectClientProfile();
      return;
    }
    if (result == selectedId) {
      return;
    }

    final profile = _clientProfiles.byId(result);
    if (profile == null) {
      return;
    }

    if (profile.hasPin) {
      final pin = await _promptPin(profile.name);
      if (!mounted) {
        return;
      }
      if (pin == null) {
        return;
      }
      if (!verifyClientPin(profile, pin)) {
        _showError('Incorrect PIN.');
        return;
      }
    }

    await widget.onClientProfileSelected(profile.id);
  }

  Future<String?> _promptPin(String name) async {
    final controller = TextEditingController();
    try {
      return await showDialog<String>(
        context: context,
        builder: (dialogContext) {
          return AlertDialog(
            title: Text('Enter PIN for $name'),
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

  /// Prompts for a client profile name and optional 4-digit PIN, returning the
  /// prospective [ClientProfile] (not yet persisted) or `null` when cancelled.
  Future<ClientProfile?> _promptCreateClientProfile() async {
    final nameController = TextEditingController();
    final pinController = TextEditingController();
    String? error;
    try {
      return await showDialog<ClientProfile>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (dialogContext, setDialogState) => AlertDialog(
            title: const Text('New Profile'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                TextField(
                  controller: nameController,
                  autofocus: true,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(labelText: 'Profile name'),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: pinController,
                  obscureText: true,
                  keyboardType: TextInputType.number,
                  maxLength: 4,
                  decoration: const InputDecoration(
                    labelText: '4-digit PIN (optional)',
                  ),
                ),
                if (error != null)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      error!,
                      style: TextStyle(
                        color: Theme.of(dialogContext).colorScheme.error,
                        fontSize: 12,
                      ),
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
                  final name = nameController.text.trim();
                  final pin = pinController.text.trim();
                  if (name.isEmpty) {
                    setDialogState(() => error = 'Profile name is required.');
                    return;
                  }
                  if (pin.isNotEmpty && !RegExp(r'^\d{4}$').hasMatch(pin)) {
                    setDialogState(
                      () => error = 'PIN must be exactly 4 digits.',
                    );
                    return;
                  }
                  Navigator.of(dialogContext).pop(
                    ClientProfile(
                      id: generateUuidV4(),
                      name: name,
                      pinHash: pin.isEmpty ? null : hashPin(pin),
                      allowedSourceIds: const <String>[],
                      createdAt: DateTime.now().toUtc().toIso8601String(),
                    ),
                  );
                },
                child: const Text('Create'),
              ),
            ],
          ),
        ),
      );
    } finally {
      nameController.dispose();
      pinController.dispose();
    }
  }

  /// Creates a client profile (prompting for name + optional PIN), persists it
  /// locally, and switches to it immediately.
  Future<void> _createAndSelectClientProfile() async {
    final draft = await _promptCreateClientProfile();
    if (!mounted || draft == null) {
      return;
    }
    try {
      final store = await widget.repository.loadClientProfiles();
      final duplicate = store.profiles.any(
        (existing) =>
            existing.name.toLowerCase() == draft.name.toLowerCase(),
      );
      if (duplicate) {
        _showError('A profile named "${draft.name}" already exists.');
        return;
      }
      final next = store.withProfile(draft).copyWith(
        updatedAt: DateTime.now().toUtc().toIso8601String(),
      );
      await widget.repository.saveClientProfiles(next);
      if (!mounted) {
        return;
      }
      await _loadProfiles();
      await widget.onClientProfileSelected(draft.id);
    } catch (error) {
      _showError('Could not create profile: $error');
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
    return _ProfileBadge(
      label: _activeClientProfile?.name ?? 'Profile',
      compact: compact,
      onTap: _showProfileSwitcher,
    );
  }

  /// Compact profile/server badge for the desktop top header bar.
  Widget _headerStatusBadge() {
    if (_hasRawS3) {
      return _profileBadge(compact: false);
    }
    final hasServer = _primaryServer != null;
    return _HeaderChip(
      icon: hasServer ? Icons.dns_rounded : Icons.folder_outlined,
      label: hasServer ? 'Server' : 'Local',
    );
  }

  Widget _bodyWithBanner(Widget body) {
    if (!_offline) {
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
          s3: _primaryS3,
          progressController: _progressController,
          onOpenItem: _openItem,
          onPlayTarget: _openPlayTarget,
          onRefresh: _refresh,
          scheduleSource: _scheduleService,
          onOpenSchedule: () => setState(() => _index = 2),
          tmdbToken: widget.integrations.tmdbReadToken,
        ),
      ),
      _ShellPage(
        label: 'Browse',
        icon: Icons.search_outlined,
        selectedIcon: Icons.search_rounded,
        body: BrowseScreen(
          catalog: catalog,
          s3: _primaryS3,
          onOpenItem: _openItem,
        ),
      ),
      _ShellPage(
        label: 'Schedule',
        icon: Icons.calendar_month_outlined,
        selectedIcon: Icons.calendar_month_rounded,
        body: ScheduleScreen(
          scheduleSource: _scheduleService,
          catalog: catalog,
          s3: _primaryS3,
          onOpenItem: _openItem,
          onPlayTarget: _openPlayTarget,
          tmdbToken: widget.integrations.tmdbReadToken,
        ),
      ),
      if (_canUpload)
        _ShellPage(
          label: 'Upload',
          icon: Icons.cloud_upload_outlined,
          selectedIcon: Icons.cloud_upload_rounded,
          body: UploaderScreen(
            s3: _primaryS3,
            repository: widget.repository,
            tmdbReadToken: widget.integrations.tmdbReadToken,
            maxStorageBytes: widget.runtime.rawS3Sources.isEmpty
                ? null
                : widget.runtime.rawS3Sources.first.maxStorageBytes,
            runtime: widget.runtime,
            onOpenServerAdmin: _openServerAdminForSource,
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
          registry: widget.registry,
          registryRepository: widget.registryRepository,
          integrations: widget.integrations,
          integrationsRepository: widget.integrationsRepository,
          onSaved: widget.onSettingsSaved,
          accent: widget.accent,
          onAccentChanged: widget.onAccentChanged,
          onOpenStorage: _openStorageScreen,
          onClientProfileSelected: widget.onClientProfileSelected,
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
                _SlimRail(
                  pages: pages,
                  selectedIndex: safeIndex,
                  onSelect: (value) => setState(() => _index = value),
                ),
                Expanded(
                  child: Column(
                    children: <Widget>[
                      _TopHeaderBar(
                        onSearch: () => setState(() => _index = 1),
                        onRefresh: _refresh,
                        refreshing: _refreshing,
                        statusBadge: _headerStatusBadge(),
                      ),
                      Expanded(
                        child: _bodyWithBanner(
                          IndexedStack(
                            index: safeIndex,
                            children: <Widget>[
                              for (final page in pages) page.body,
                            ],
                          ),
                        ),
                      ),
                    ],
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
              if (_hasRawS3) _profileBadge(compact: true),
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

/// Slim, icon-only desktop rail with a glowing accent pill on the active
/// destination.
class _SlimRail extends StatelessWidget {
  const _SlimRail({
    required this.pages,
    required this.selectedIndex,
    required this.onSelect,
  });

  final List<_ShellPage> pages;
  final int selectedIndex;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final accent = MedeaTheme.accentOf(context);
    final onAccent = Theme.of(context).colorScheme.onPrimary;
    return Container(
      width: 60,
      decoration: const BoxDecoration(
        color: MedeaColors.background,
        border: Border(right: BorderSide(color: MedeaColors.border)),
      ),
      child: SafeArea(
        child: Column(
          children: <Widget>[
            const SizedBox(height: 16),
            Container(
              width: 34,
              height: 34,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: accent,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                'M',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: onAccent,
                ),
              ),
            ),
            const SizedBox(height: 22),
            for (var i = 0; i < pages.length; i++)
              _RailIcon(
                icon: i == selectedIndex
                    ? pages[i].selectedIcon
                    : pages[i].icon,
                label: pages[i].label,
                active: i == selectedIndex,
                onTap: () => onSelect(i),
              ),
          ],
        ),
      ),
    );
  }
}

class _RailIcon extends StatelessWidget {
  const _RailIcon({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = MedeaTheme.accentOf(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Tooltip(
        message: label,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: active
                  ? accent.withValues(alpha: 0.16)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: active
                    ? accent.withValues(alpha: 0.5)
                    : Colors.transparent,
              ),
              boxShadow: active
                  ? <BoxShadow>[
                      BoxShadow(
                        color: accent.withValues(alpha: 0.35),
                        blurRadius: 12,
                      ),
                    ]
                  : null,
            ),
            child: Icon(
              icon,
              size: 20,
              color: active ? accent : MedeaColors.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

/// Compact desktop top header: wordmark, quick search, status badge, refresh.
class _TopHeaderBar extends StatelessWidget {
  const _TopHeaderBar({
    required this.onSearch,
    required this.onRefresh,
    required this.refreshing,
    required this.statusBadge,
  });

  final VoidCallback onSearch;
  final Future<void> Function() onRefresh;
  final bool refreshing;
  final Widget statusBadge;

  @override
  Widget build(BuildContext context) {
    final accent = MedeaTheme.accentOf(context);
    return Container(
      height: 58,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      decoration: const BoxDecoration(
        color: MedeaColors.background,
        border: Border(bottom: BorderSide(color: MedeaColors.border)),
      ),
      child: Row(
        children: <Widget>[
          const Text(
            'Medea',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.3,
              color: MedeaColors.textPrimary,
            ),
          ),
          const SizedBox(width: 6),
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
          ),
          const Spacer(),
          _HeaderSearchTrigger(onTap: onSearch),
          const SizedBox(width: 12),
          statusBadge,
          const SizedBox(width: 4),
          _AppBarRefreshButton(spinning: refreshing, onPressed: onRefresh),
        ],
      ),
    );
  }
}

class _HeaderSearchTrigger extends StatelessWidget {
  const _HeaderSearchTrigger({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Container(
        height: 34,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: MedeaColors.surface,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: MedeaColors.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Icon(
              Icons.search_rounded,
              size: 16,
              color: MedeaColors.textSecondary,
            ),
            const SizedBox(width: 8),
            const Text(
              'Search',
              style: TextStyle(
                fontSize: 12,
                color: MedeaColors.textSecondary,
              ),
            ),
            const SizedBox(width: 14),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(
                color: MedeaColors.surfaceHigh,
                borderRadius: BorderRadius.circular(4),
              ),
              child: const Text(
                '/',
                style: TextStyle(
                  fontSize: 10,
                  color: MedeaColors.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HeaderChip extends StatelessWidget {
  const _HeaderChip({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: MedeaColors.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: MedeaColors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 14, color: MedeaColors.textSecondary),
          const SizedBox(width: 6),
          Text(
            label,
            style: const TextStyle(
              fontSize: 12,
              color: MedeaColors.textPrimary,
            ),
          ),
        ],
      ),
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
