import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import '../../core/catalog/catalog_repository.dart';
import '../../core/catalog/profile_models.dart';
import '../../core/config/app_preferences_repository.dart';
import '../../core/config/config_repository.dart';
import '../../core/config/integrations_config.dart';
import '../../core/config/s3_config.dart';
import '../../core/s3/s3_client.dart';
import '../../core/server/medea_server_client.dart';
import '../../core/server/medea_server_config.dart';
import '../../core/sources/source_models.dart';
import '../../core/sources/source_registry.dart';
import '../../core/theme/medea_theme.dart';
import 'server_admin_screen.dart';

/// Entry point for connecting to Garage S3 (settings) and for the zero-setup
/// onboarding flow, where the user can start fully offline with local folders.
class SetupScreen extends StatefulWidget {
  const SetupScreen({
    super.key,
    this.repository,
    this.onSaved,
    this.onboarding = false,
    this.prefsRepository,
    this.catalogRepository,
    this.serverClient,
    this.serverConfig,
    this.registry,
    this.registryRepository,
    this.integrations,
    this.integrationsRepository,
    this.onRegistryChanged,
    this.accent,
    this.onAccentChanged,
    this.onOpenStorage,
    this.onClientProfileSelected,
  });

  /// Injectable repository, primarily for widget tests.
  final ConfigRepository? repository;

  /// Invoked after the configuration is saved successfully.
  final VoidCallback? onSaved;

  /// When true, renders the first-run choice between offline and remote S3.
  final bool onboarding;

  /// Provides local-folder + profile preferences. `null` hides those sections
  /// (used by the credential-only widget tests).
  final AppPreferencesRepository? prefsRepository;

  /// Repository used to create the first profile during remote onboarding.
  final CatalogRepository? catalogRepository;

  /// Client for the currently connected Medea Hub Server, used to sign out and
  /// to drive the server onboarding flow. `null` until a server is connected.
  final MedeaServerClient? serverClient;

  /// The active server connection, when one is saved. `null` for local-only or
  /// Raw S3 setups.
  final MedeaServerConfig? serverConfig;

  /// Current multi-source registry. When [registryRepository] is provided the
  /// screen renders the redesigned settings layout instead of the legacy form.
  final SourceRegistry? registry;

  /// Persists the multi-source registry.
  final SourceRegistryRepository? registryRepository;

  /// App-wide TMDB / OpenSubtitles credentials.
  final IntegrationsConfig? integrations;

  /// Persists the app-wide integrations credentials.
  final IntegrationsRepository? integrationsRepository;

  /// Invoked after the registry changes so the host can refresh live clients.
  final VoidCallback? onRegistryChanged;

  /// Currently selected accent preset (reflects the live theme).
  final MedeaAccent? accent;

  /// Invoked when the user picks a different accent swatch.
  final ValueChanged<MedeaAccent>? onAccentChanged;

  /// Opens the Storage & Transfers screen. When `null` the entry is hidden.
  final VoidCallback? onOpenStorage;

  /// Invoked when the user switches or clears the active client profile from
  /// the settings section. Passes the new profile id, or `null` for none.
  final Future<void> Function(String? clientProfileId)? onClientProfileSelected;

  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> {
  final _formKey = GlobalKey<FormState>();
  final _endpointController = TextEditingController();
  final _bucketController = TextEditingController();
  final _regionController = TextEditingController(text: S3Config.defaultRegion);
  final _accessKeyController = TextEditingController();
  final _secretController = TextEditingController();
  final _tmdbController = TextEditingController();
  final _openSubtitlesController = TextEditingController();
  final _serverUrlController = TextEditingController();
  final _serverUsernameController = TextEditingController();
  final _serverPasswordController = TextEditingController();

  late final ConfigRepository _repository;

  bool _obscureSecret = true;
  bool _allowDelete = false;
  bool _saving = false;
  bool _testing = false;
  String? _loadError;
  String? _actionError;
  List<_TestStep> _steps = <_TestStep>[];

  final _profileNameController = TextEditingController();
  final _profilePinController = TextEditingController();

  AppPreferences? _prefs;
  List<String> _localDirectories = <String>[];
  _OnboardingMode _mode = _OnboardingMode.choice;
  bool _pickingDirectory = false;
  bool _savingLocal = false;
  String? _localError;
  bool _connecting = false;
  String? _profileError;

  bool _serverBusy = false;
  String? _serverError;
  String? _serverStatus;
  bool? _serverNeedsSetup;
  bool _signingOut = false;

  // Redesigned settings state.
  SourceRegistry _registry = SourceRegistry.empty();
  IntegrationsConfig _integrations = IntegrationsConfig.empty;
  _AddSourceMode _addMode = _AddSourceMode.none;
  String? _editingId;
  bool _savingIntegrations = false;
  bool _obscureTmdb = true;
  bool _obscureOpenSubtitles = true;

  /// Profiles loaded per Raw S3 bucket id, shown in the Profiles & Account
  /// section with Switch / Delete actions.
  final Map<String, List<UserProfile>> _bucketProfiles =
      <String, List<UserProfile>>{};

  /// Client-side workspaces stored on this device (source visibility + local
  /// watch history isolation). Distinct from server accounts and bucket
  /// [UserProfile]s.
  ClientProfileStore _clientProfiles = ClientProfileStore.empty();

  @override
  void initState() {
    super.initState();
    _repository = widget.repository ?? ConfigRepository();
    if (widget.registryRepository == null) {
      unawaited(_loadSavedConfig());
    } else {
      _registry = widget.registry ?? SourceRegistry.empty();
      _integrations = widget.integrations ?? IntegrationsConfig.empty;
      _tmdbController.text = _integrations.tmdbReadToken ?? '';
      _openSubtitlesController.text = _integrations.openSubtitlesApiKey ?? '';
    }
    unawaited(_loadPrefs());
    unawaited(_loadBucketProfiles());
    unawaited(_loadClientProfiles());
  }

  @override
  void dispose() {
    _endpointController.dispose();
    _bucketController.dispose();
    _regionController.dispose();
    _accessKeyController.dispose();
    _secretController.dispose();
    _tmdbController.dispose();
    _openSubtitlesController.dispose();
    _profileNameController.dispose();
    _profilePinController.dispose();
    _serverUrlController.dispose();
    _serverUsernameController.dispose();
    _serverPasswordController.dispose();
    super.dispose();
  }

  Future<void> _loadSavedConfig() async {
    try {
      final config = await _repository.load();
      if (!mounted || config == null) {
        return;
      }
      setState(() {
        _endpointController.text = config.endpoint;
        _bucketController.text = config.bucket;
        _regionController.text = config.region;
        _accessKeyController.text = config.accessKeyId;
        _secretController.text = config.secretAccessKey;
      });
    } on ConfigStorageException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _loadError = error.message);
    }
  }

  S3Config _configFromForm() {
    return S3Config(
      endpoint: _endpointController.text,
      bucket: _bucketController.text.trim(),
      region: _regionController.text.trim(),
      accessKeyId: _accessKeyController.text.trim(),
      secretAccessKey: _secretController.text,
    );
  }

  bool _validateForm() => _formKey.currentState?.validate() ?? false;

  Future<void> _save() async {
    if (!_validateForm()) {
      return;
    }
    setState(() {
      _saving = true;
      _actionError = null;
    });
    try {
      await _repository.save(_configFromForm());
      if (!mounted) {
        return;
      }
      _showSnack('Configuration saved securely.');
      widget.onSaved?.call();
    } on ConfigStorageException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _actionError = error.message);
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  Future<void> _testConnection() async {
    if (!_validateForm()) {
      return;
    }

    final config = _configFromForm();
    final client = S3Client(config: config);
    final payloadBytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode(<String, String>{
          'app': 'medea',
          'ping': DateTime.now().toUtc().toIso8601String(),
        }),
      ),
    );
    const key = 'meta/.medea_ping.json';

    final steps = <_TestStep>[
      _TestStep('Upload test object (PUT)'),
      _TestStep('Download and verify object (GET)'),
      _TestStep('Fetch a presigned URL without credentials'),
      _TestStep('Delete test object (DELETE)'),
    ];

    setState(() {
      _testing = true;
      _actionError = null;
      _steps = steps;
    });

    Future<void> run(int index, Future<void> Function() action) async {
      if (!mounted) {
        return;
      }
      setState(() => steps[index].status = _StepStatus.running);
      try {
        await action();
        if (!mounted) {
          return;
        }
        setState(() => steps[index].status = _StepStatus.success);
      } catch (error) {
        if (!mounted) {
          return;
        }
        setState(() {
          steps[index]
            ..status = _StepStatus.failure
            ..detail = _describeError(error);
        });
        rethrow;
      }
    }

    try {
      await run(
        0,
        () => client.putObject(
          key,
          payloadBytes,
          contentType: 'application/json',
        ),
      );
      await run(1, () async {
        final downloaded = await client.getObject(key);
        if (downloaded == null) {
          throw StateError('Object was not found (HTTP 404) after upload.');
        }
        if (!_bytesEqual(downloaded, payloadBytes)) {
          throw StateError(
            'Downloaded payload does not match the uploaded bytes '
            '(${downloaded.length} vs ${payloadBytes.length} bytes).',
          );
        }
      });
      await run(2, () async {
        final uri = client.presignGetUrl(key);
        final response = await http.get(uri);
        if (response.statusCode != 200) {
          throw StateError(
            'Presigned GET returned HTTP ${response.statusCode}.',
          );
        }
        if (!_bytesEqual(response.bodyBytes, payloadBytes)) {
          throw StateError(
            'Presigned download does not match the uploaded payload.',
          );
        }
      });
      await run(3, () => client.deleteObject(key));
      if (!mounted) {
        return;
      }
      _showSnack('Connection test passed — all 4 checks succeeded.');
    } catch (_) {
      if (!mounted) {
        return;
      }
      setState(() {
        _actionError =
            'Connection test failed. Expand the failing check for details.';
      });
    } finally {
      client.dispose();
      if (mounted) {
        setState(() => _testing = false);
      }
    }
  }

  static bool _bytesEqual(List<int> a, List<int> b) {
    if (a.length != b.length) {
      return false;
    }
    for (var index = 0; index < a.length; index++) {
      if (a[index] != b[index]) {
        return false;
      }
    }
    return true;
  }

  static String _describeError(Object error) {
    if (error is S3Exception) {
      final body = error.body.trim();
      return 'HTTP ${error.statusCode}: ${error.message}'
          '${body.isEmpty ? '' : '\n\n$body'}';
    }
    if (error is ConfigStorageException) {
      return error.message;
    }
    if (error is StateError) {
      return error.message;
    }
    return error.toString();
  }

  void _showSnack(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    if (widget.onboarding) {
      return _buildOnboarding(context);
    }
    if (widget.registryRepository != null) {
      return _buildSettings(context);
    }
    return _buildLegacyForm(context);
  }

  Widget _buildLegacyForm(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final busy = _saving || _testing;

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildHeader(colors),
                    const SizedBox(height: 24),
                    if (widget.serverConfig != null) ...<Widget>[
                      _buildServerStatusCard(colors, widget.serverConfig!),
                      const SizedBox(height: 20),
                      const Divider(),
                      const SizedBox(height: 20),
                    ],
                    ..._s3FieldChildren(busy),
                    const SizedBox(height: 20),
                    _buildActions(busy),
                    if (widget.prefsRepository != null) ...[
                      const SizedBox(height: 20),
                      const Divider(),
                      const SizedBox(height: 12),
                      _buildFolderList(colors),
                      const SizedBox(height: 12),
                      _buildSaveLocalFolders(),
                    ],
                    if (_loadError != null) ...[
                      const SizedBox(height: 16),
                      _errorBox(
                        'Saved configuration could not be loaded.\n$_loadError',
                      ),
                    ],
                    if (_actionError != null) ...[
                      const SizedBox(height: 16),
                      _errorBox(_actionError!),
                    ],
                    if (_steps.isNotEmpty) ...[
                      const SizedBox(height: 20),
                      _buildSteps(colors),
                    ],
                    const SizedBox(height: 16),
                    Text(
                      'Credentials are stored in your operating system keyring '
                      'and never leave this device.',
                      style: TextStyle(
                        fontSize: 11,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(ColorScheme colors) {
    final textTheme = Theme.of(context).textTheme;
    return Row(
      children: [
        Icon(Icons.play_circle_fill, size: 36, color: colors.primary),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Medea Setup',
                style: textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                'Connect to your Garage S3 bucket',
                style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildServerStatusCard(ColorScheme colors, MedeaServerConfig config) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.primary.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.primary.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.dns_rounded, size: 22, color: colors.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Medea Server',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: colors.onSurface,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: colors.primary.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  config.role.toUpperCase(),
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.6,
                    color: colors.primary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _serverInfoRow(colors, Icons.link_rounded, config.serverUrl),
          const SizedBox(height: 6),
          _serverInfoRow(
            colors,
            Icons.person_outline_rounded,
            config.username,
          ),
          const SizedBox(height: 14),
          Align(
            alignment: Alignment.centerRight,
            child: OutlinedButton.icon(
              onPressed: _signingOut ? null : _signOutServer,
              icon: _signingOut
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.logout_rounded),
              label: const Text('Sign out'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _serverInfoRow(ColorScheme colors, IconData icon, String value) {
    return Row(
      children: <Widget>[
        Icon(icon, size: 16, color: colors.onSurfaceVariant),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: colors.onSurface),
          ),
        ),
      ],
    );
  }

  Future<void> _signOutServer() async {
    setState(() {
      _signingOut = true;
      _actionError = null;
    });
    try {
      await _repository.clearServerConfig();
      widget.serverClient?.clearConfig();
      widget.onSaved?.call();
    } on ConfigStorageException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _actionError = error.message);
    } finally {
      if (mounted) {
        setState(() => _signingOut = false);
      }
    }
  }

  Widget _buildTextField({
    required TextEditingController controller,
    required String label,
    String? hint,
    String? helperText,
    TextInputType? keyboardType,
    bool obscure = false,
    Widget? suffixIcon,
    bool enabled = true,
    String? Function(String?)? validator,
  }) {
    return TextFormField(
      controller: controller,
      keyboardType: keyboardType,
      obscureText: obscure,
      enableSuggestions: !obscure,
      autocorrect: false,
      enabled: enabled,
      validator: validator,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        helperText: helperText,
        helperMaxLines: 2,
        suffixIcon: suffixIcon,
        border: const OutlineInputBorder(),
      ),
    );
  }

  Widget _buildActions(bool busy) {
    return Wrap(
      spacing: 12,
      runSpacing: 12,
      alignment: WrapAlignment.end,
      children: <Widget>[
        OutlinedButton.icon(
          onPressed: busy ? null : _testConnection,
          icon: const Icon(Icons.network_check),
          label: const Text('Test Connection'),
        ),
        FilledButton.icon(
          onPressed: busy ? null : _save,
          icon: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.save_outlined),
          label: const Text('Save'),
        ),
      ],
    );
  }

  Widget _buildSteps(ColorScheme colors) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          'Connection checks',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: colors.onSurface,
          ),
        ),
        const SizedBox(height: 6),
        for (var index = 0; index < _steps.length; index++)
          _buildStepRow(index, _steps[index], colors),
      ],
    );
  }

  Widget _buildStepRow(int index, _TestStep step, ColorScheme colors) {
    final (IconData icon, Color color) = switch (step.status) {
      _StepStatus.pending => (
        Icons.radio_button_unchecked,
        colors.onSurfaceVariant,
      ),
      _StepStatus.running => (Icons.autorenew, colors.primary),
      _StepStatus.success => (Icons.check_circle, Colors.greenAccent),
      _StepStatus.failure => (Icons.error, colors.error),
    };

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(icon, size: 20, color: color),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '${index + 1}. ${step.label}',
                  style: TextStyle(fontSize: 13, color: colors.onSurface),
                ),
              ),
              if (step.status == _StepStatus.running)
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
            ],
          ),
          if (step.detail != null) ...[
            const SizedBox(height: 6),
            _errorBox(step.detail!),
          ],
        ],
      ),
    );
  }

  Widget _errorBox(String message) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.errorContainer.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.error.withValues(alpha: 0.5)),
      ),
      child: SelectableText(
        message,
        style: TextStyle(
          fontSize: 12,
          height: 1.4,
          fontFamily: 'monospace',
          color: colors.onErrorContainer,
        ),
      ),
    );
  }

  String? _validateEndpoint(String? value) {
    final text = value?.trim() ?? '';
    if (text.isEmpty) {
      return 'Endpoint URL is required';
    }
    if (!text.startsWith('http://') && !text.startsWith('https://')) {
      return 'Use an http:// or https:// URL';
    }
    return null;
  }

  static String? _required(String? value, String message) {
    if (value == null || value.trim().isEmpty) {
      return message;
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // S3 form fields (shared by settings and remote onboarding)
  // ---------------------------------------------------------------------------

  List<Widget> _s3FieldChildren(bool busy) {
    return <Widget>[
      _buildTextField(
        controller: _endpointController,
        label: 'Endpoint URL',
        hint: 'https://s3.example.com',
        keyboardType: TextInputType.url,
        enabled: !busy,
        validator: _validateEndpoint,
      ),
      const SizedBox(height: 14),
      _buildTextField(
        controller: _bucketController,
        label: 'Bucket Name',
        hint: 'my-site-bucket',
        enabled: !busy,
        validator: (value) => _required(value, 'Bucket name is required'),
      ),
      const SizedBox(height: 14),
      _buildTextField(
        controller: _regionController,
        label: 'Region',
        hint: S3Config.defaultRegion,
        enabled: !busy,
        validator: (value) => _required(value, 'Region is required'),
      ),
      const SizedBox(height: 14),
      _buildTextField(
        controller: _accessKeyController,
        label: 'Access Key ID',
        enabled: !busy,
        validator: (value) => _required(value, 'Access key id is required'),
      ),
      const SizedBox(height: 14),
      _buildTextField(
        controller: _secretController,
        label: 'Secret Access Key',
        enabled: !busy,
        obscure: _obscureSecret,
        suffixIcon: IconButton(
          tooltip: _obscureSecret
              ? 'Show secret access key'
              : 'Hide secret access key',
          onPressed: () {
            setState(() => _obscureSecret = !_obscureSecret);
          },
          icon: Icon(
            _obscureSecret ? Icons.visibility : Icons.visibility_off,
          ),
        ),
        validator: (value) {
          if (value == null || value.trim().isEmpty) {
            return 'Secret access key is required';
          }
          return null;
        },
      ),
    ];
  }

  // ---------------------------------------------------------------------------
  // Preferences & local folders
  // ---------------------------------------------------------------------------

  Future<void> _loadPrefs() async {
    final repository = widget.prefsRepository;
    if (repository == null) {
      return;
    }
    try {
      final prefs = await repository.load();
      if (!mounted) {
        return;
      }
      setState(() {
        _prefs = prefs;
        _localDirectories = List<String>.of(prefs.localDirectories);
      });
    } catch (_) {
      // Preferences are best-effort; the S3 form still works without them.
    }
  }

  Future<void> _pickLocalDirectory() async {
    if (_pickingDirectory) {
      return;
    }
    setState(() {
      _pickingDirectory = true;
      _localError = null;
    });
    try {
      final uri = await FilePicker.pickDirectory(
        dialogTitle: 'Choose a folder with videos',
      );
      if (!mounted || uri == null) {
        return;
      }
      final path = _uriToPath(uri);
      if (path.isEmpty || path == '/' || _localDirectories.contains(path)) {
        return;
      }
      setState(() => _localDirectories = <String>[..._localDirectories, path]);
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _localError = 'Could not open the folder picker: $error');
    } finally {
      if (mounted) {
        setState(() => _pickingDirectory = false);
      }
    }
  }

  String _uriToPath(Uri uri) {
    if (uri.scheme.isEmpty || uri.scheme == 'file') {
      try {
        return uri.toFilePath();
      } catch (_) {
        return uri.path;
      }
    }
    // Android document providers return content:// URIs; best-effort path.
    return uri.path;
  }

  Future<void> _startOffline() async {
    final repository = widget.prefsRepository;
    if (repository == null) {
      return;
    }
    if (_localDirectories.isEmpty) {
      setState(() => _localError = 'Add at least one folder to start offline.');
      return;
    }
    setState(() {
      _savingLocal = true;
      _localError = null;
    });
    try {
      final prefs = _prefs ?? await repository.load();
      final updated = prefs.copyWith(
        localDirectories: List<String>.of(_localDirectories),
      );
      await repository.save(updated);
      if (!mounted) {
        return;
      }
      _prefs = updated;
      await _syncLocalRegistry();
      if (!mounted) {
        return;
      }
      widget.onSaved?.call();
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _localError = 'Could not save folders: $error');
    } finally {
      if (mounted) {
        setState(() => _savingLocal = false);
      }
    }
  }

  /// Mirrors the current [_localDirectories] into the registry as local sources,
  /// preserving any entries already present for the same folder.
  Future<void> _syncLocalRegistry() async {
    final repository = widget.registryRepository;
    if (repository == null) {
      return;
    }
    var next = _registry;
    var changed = false;
    for (final path in _localDirectories) {
      final alreadyPresent = next.localSources.any(
        (source) => source.directoryPath == path,
      );
      if (alreadyPresent) {
        continue;
      }
      next = next.withEntry(
        LocalFolderSource(
          id: 'local-${generateUuidV4()}',
          label: _folderLabel(path),
          directoryPath: path,
        ),
      );
      changed = true;
    }
    if (!changed) {
      return;
    }
    await repository.save(next);
    _registry = next;
  }

  Future<void> _saveLocalFolders() async {
    final repository = widget.prefsRepository;
    if (repository == null) {
      return;
    }
    setState(() {
      _savingLocal = true;
      _localError = null;
    });
    try {
      final prefs = _prefs ?? await repository.load();
      final updated = prefs.copyWith(
        localDirectories: List<String>.of(_localDirectories),
      );
      await repository.save(updated);
      if (!mounted) {
        return;
      }
      _prefs = updated;
      _showSnack('Local folders saved.');
      widget.onSaved?.call();
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _localError = 'Could not save folders: $error');
    } finally {
      if (mounted) {
        setState(() => _savingLocal = false);
      }
    }
  }

  String? _validatePin(String? value) {
    final text = value?.trim() ?? '';
    if (text.isEmpty) {
      return null;
    }
    if (!RegExp(r'^\d{4}$').hasMatch(text)) {
      return 'PIN must be exactly 4 digits';
    }
    return null;
  }

  Future<void> _saveOnboardingRemote() async {
    final prefsRepository = widget.prefsRepository;
    if (prefsRepository == null) {
      return;
    }

    final name = _profileNameController.text.trim();
    final pin = _profilePinController.text.trim();

    final formOk = _validateForm();
    String? validationMessage;
    if (name.isEmpty) {
      validationMessage = 'Profile name is required.';
    } else if (pin.isNotEmpty && !RegExp(r'^\d{4}$').hasMatch(pin)) {
      validationMessage = 'PIN must be exactly 4 digits.';
    }
    if (!formOk || validationMessage != null) {
      setState(() => _profileError = validationMessage);
      return;
    }

    setState(() {
      _connecting = true;
      _profileError = null;
      _actionError = null;
    });

    S3Client? client;
    try {
      final config = _configFromForm();
      client = S3Client(config: config);
      final prefs = _prefs ?? await prefsRepository.load();
      final repo = CatalogRepository(s3: client, deviceId: prefs.deviceId);

      // Connectivity check so broken credentials are never persisted.
      final store = await repo.loadProfiles();

      final profile = UserProfile(
        id: generateUuidV4(),
        name: name,
        pinHash: pin.isEmpty ? null : hashPin(pin),
        createdAt: DateTime.now().toUtc().toIso8601String(),
      );
      final nextStore = store.withProfile(profile).copyWith(
        updatedAt: DateTime.now().toUtc().toIso8601String(),
      );
      await repo.saveProfiles(nextStore);

      await _repository.save(config);
      await _saveRegistryEntry(
        RawS3Source(
          id: 'raws3-${generateUuidV4()}',
          label: config.bucket.trim().isEmpty
              ? 'S3 Bucket'
              : config.bucket.trim(),
          s3Config: config,
        ),
      );

      final updated = prefs.copyWith(activeProfileId: profile.id);
      await prefsRepository.save(updated);

      if (!mounted) {
        return;
      }
      _prefs = updated;
      _showSnack('Connected. Welcome, ${profile.name}.');
      widget.onSaved?.call();
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _actionError = _describeError(error));
    } finally {
      client?.dispose();
      if (mounted) {
        setState(() => _connecting = false);
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Local folder widgets
  // ---------------------------------------------------------------------------

  Widget _buildFolderList(ColorScheme colors) {
    if (_localDirectories.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: colors.onSurface.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: colors.outlineVariant),
        ),
        child: Row(
          children: <Widget>[
            Icon(Icons.folder_off_outlined, color: colors.onSurfaceVariant),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'No folders yet. Add at least one folder to scan.',
                style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
              ),
            ),
          ],
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (final directory in _localDirectories)
          _buildDirectoryRow(directory, colors),
      ],
    );
  }

  Widget _buildDirectoryRow(String directory, ColorScheme colors) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: <Widget>[
          Icon(Icons.folder_rounded, size: 18, color: colors.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              directory,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: colors.onSurface),
            ),
          ),
          IconButton(
            tooltip: 'Remove folder',
            onPressed: () {
              setState(() {
                _localDirectories = <String>[
                  for (final entry in _localDirectories)
                    if (entry != directory) entry,
                ];
              });
            },
            icon: const Icon(Icons.close_rounded, size: 18),
          ),
        ],
      ),
    );
  }

  Widget _buildSaveLocalFolders() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Wrap(
          spacing: 12,
          runSpacing: 12,
          alignment: WrapAlignment.end,
          children: <Widget>[
            OutlinedButton.icon(
              onPressed: _pickingDirectory ? null : _pickLocalDirectory,
              icon: _pickingDirectory
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.add_rounded),
              label: const Text('Add Folder'),
            ),
            FilledButton.icon(
              onPressed: _savingLocal ? null : _saveLocalFolders,
              icon: _savingLocal
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.save_outlined),
              label: const Text('Save Local Folders'),
            ),
          ],
        ),
        if (_localError != null) ...[
          const SizedBox(height: 16),
          _errorBox(_localError!),
        ],
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Redesigned settings (multi-source)
  // ---------------------------------------------------------------------------

  Widget _buildSettings(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  _buildSettingsHeader(colors),
                  const SizedBox(height: 24),
                  _buildAppearanceCard(colors),
                  const SizedBox(height: 28),
                  if (widget.onOpenStorage != null) ...<Widget>[
                    _buildStorageCard(colors),
                    const SizedBox(height: 28),
                  ],
                  if (_addMode != _AddSourceMode.none)
                    _buildAddForm(colors)
                  else ...<Widget>[
                    _buildSourcesSection(colors),
                    const SizedBox(height: 28),
                    _buildIntegrationsCard(colors),
                    if (widget.catalogRepository != null) ...<Widget>[
                      const SizedBox(height: 28),
                      _buildClientProfilesSection(colors),
                    ],
                    if (_registry.serverSources.isNotEmpty ||
                        _registry.rawS3Sources.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 28),
                      _buildAccountSection(colors),
                    ],
                  ],
                  if (_actionError != null) ...<Widget>[
                    const SizedBox(height: 16),
                    _errorBox(_actionError!),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSettingsHeader(ColorScheme colors) {
    final textTheme = Theme.of(context).textTheme;
    return Row(
      children: <Widget>[
        Icon(Icons.settings_rounded, size: 32, color: colors.primary),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                'Settings',
                style: textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                'Manage sources, integrations, and accounts',
                style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildAppearanceCard(ColorScheme colors) {
    final selected = widget.accent ?? _prefs?.accent ?? MedeaAccent.crimson;
    final onChanged = widget.onAccentChanged;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: MedeaColors.surface,
        borderRadius: BorderRadius.circular(MedeaTheme.radius),
        border: Border.all(color: MedeaColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              const Icon(
                Icons.palette_outlined,
                size: 18,
                color: MedeaColors.textSecondary,
              ),
              const SizedBox(width: 8),
              Text(
                'Appearance',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Accent color',
            style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: <Widget>[
              for (final accent in MedeaAccent.values)
                _AccentSwatch(
                  accent: accent,
                  selected: accent == selected,
                  onTap: onChanged == null
                      ? null
                      : () => onChanged(accent),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildStorageCard(ColorScheme colors) {
    return Container(
      decoration: BoxDecoration(
        color: MedeaColors.surface,
        borderRadius: BorderRadius.circular(MedeaTheme.radius),
        border: Border.all(color: MedeaColors.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        onTap: widget.onOpenStorage,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        leading: const Icon(
          Icons.sd_storage_outlined,
          color: MedeaColors.textSecondary,
        ),
        title: Text(
          'Storage & Transfers',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        subtitle: Text(
          'Per-endpoint quotas, usage, and cross-storage moves',
          style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
        ),
        trailing: const Icon(
          Icons.chevron_right_rounded,
          color: MedeaColors.textSecondary,
        ),
      ),
    );
  }

  Widget _buildSectionHeader(ColorScheme colors, String title) {
    return Text(
      title,
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.6,
        color: colors.onSurfaceVariant,
      ),
    );
  }

  Widget _buildSourcesSection(ColorScheme colors) {
    final entries = _registry.entries;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _buildSectionHeader(colors, 'SOURCES'),
        const SizedBox(height: 12),
        if (entries.isEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              'No sources connected yet. Add one to start building your '
              'library.',
              style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
            ),
          )
        else
          for (final entry in entries) _buildSourceCard(colors, entry),
        FilledButton.icon(
          onPressed: _showAddSourceSheet,
          icon: const Icon(Icons.add_rounded),
          label: const Text('+ Add Source'),
          style: FilledButton.styleFrom(
            padding: const EdgeInsets.symmetric(vertical: 14),
          ),
        ),
      ],
    );
  }

  Widget _buildSourceCard(ColorScheme colors, MediaSourceEntry entry) {
    final badge = _sourceBadgeLabel(entry);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.onSurface.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Row(
        children: <Widget>[
          Icon(_sourceIcon(entry), size: 26, color: colors.primary),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Flexible(
                      child: Text(
                        entry.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (badge != null) ...<Widget>[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: colors.primary.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          badge,
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.6,
                            color: colors.primary,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  entry.subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          PopupMenuButton<String>(
            tooltip: 'Source actions',
            onSelected: (value) {
              if (value == 'edit') {
                _beginEdit(entry);
              } else if (value == 'admin') {
                unawaited(_openServerAdmin(entry));
              } else if (value == 'remove') {
                unawaited(_removeSource(entry));
              }
            },
            itemBuilder: (context) => <PopupMenuEntry<String>>[
              const PopupMenuItem<String>(value: 'edit', child: Text('Edit')),
              if (entry is MedeaServerSource && entry.isAdmin)
                const PopupMenuItem<String>(
                  value: 'admin',
                  child: Text('Server Admin'),
                ),
              const PopupMenuItem<String>(value: 'remove', child: Text('Remove')),
            ],
          ),
        ],
      ),
    );
  }

  IconData _sourceIcon(MediaSourceEntry entry) => switch (entry.kind) {
    SourceKind.medeaServer => Icons.dns_rounded,
    SourceKind.rawS3 => Icons.cloud_rounded,
    SourceKind.local => Icons.folder_rounded,
  };

  String? _sourceBadgeLabel(MediaSourceEntry entry) => switch (entry.kind) {
    SourceKind.medeaServer => entry is MedeaServerSource
        ? entry.role.toUpperCase()
        : null,
    SourceKind.rawS3 => 'S3',
    SourceKind.local => 'LOCAL',
  };

  /// Opens the admin console for an admin [MedeaServerSource], owning a
  /// short-lived client so nothing leaks when the route closes.
  Future<void> _openServerAdmin(MediaSourceEntry entry) async {
    if (entry is! MedeaServerSource || !entry.isAdmin) {
      return;
    }
    final client = MedeaServerClient(config: entry.toServerConfig());
    try {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) =>
              ServerAdminScreen(client: client, source: entry),
        ),
      );
    } finally {
      client.dispose();
    }
  }

  Future<void> _showAddSourceSheet() async {
    final mode = await showModalBottomSheet<_AddSourceMode>(
      context: context,
      backgroundColor: Theme.of(context).colorScheme.surface,
      builder: (sheetContext) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 20, 20, 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Add Source',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.dns_rounded),
                title: const Text('Medea Server'),
                subtitle: const Text('Sign in to a Medea Hub Server'),
                onTap: () =>
                    Navigator.of(sheetContext).pop(_AddSourceMode.server),
              ),
              ListTile(
                leading: const Icon(Icons.cloud_rounded),
                title: const Text('Raw S3 Bucket'),
                subtitle: const Text('Connect your own Garage S3 bucket'),
                onTap: () =>
                    Navigator.of(sheetContext).pop(_AddSourceMode.rawS3),
              ),
              ListTile(
                leading: const Icon(Icons.folder_rounded),
                title: const Text('Local Folder'),
                subtitle: const Text('Scan videos already on this device'),
                onTap: () =>
                    Navigator.of(sheetContext).pop(_AddSourceMode.local),
              ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
    if (mode != null) {
      _beginAdd(mode);
    }
  }

  void _beginAdd(_AddSourceMode mode) {
    setState(() {
      _addMode = mode;
      _editingId = null;
      _actionError = null;
      _localError = null;
      _serverError = null;
      _serverStatus = null;
      _serverNeedsSetup = null;
    });
    if (mode == _AddSourceMode.server) {
      _serverUrlController.clear();
      _serverUsernameController.clear();
      _serverPasswordController.clear();
    } else if (mode == _AddSourceMode.rawS3) {
      _endpointController.clear();
      _bucketController.clear();
      _regionController.text = S3Config.defaultRegion;
      _accessKeyController.clear();
      _secretController.clear();
      _allowDelete = false;
    } else if (mode == _AddSourceMode.local) {
      _localDirectories = <String>[];
    }
  }

  void _beginEdit(MediaSourceEntry entry) {
    _editingId = entry.id;
    _actionError = null;
    _localError = null;
    _serverError = null;
    _serverStatus = null;
    _serverNeedsSetup = null;
    if (entry is MedeaServerSource) {
      _serverUrlController.text = entry.serverUrl;
      _serverUsernameController.text = entry.username;
      _serverPasswordController.clear();
      setState(() => _addMode = _AddSourceMode.server);
    } else if (entry is RawS3Source) {
      _endpointController.text = entry.s3Config.endpoint;
      _bucketController.text = entry.s3Config.bucket;
      _regionController.text = entry.s3Config.region;
      _accessKeyController.text = entry.s3Config.accessKeyId;
      _secretController.text = entry.s3Config.secretAccessKey;
      _allowDelete = entry.allowDelete;
      setState(() => _addMode = _AddSourceMode.rawS3);
    } else if (entry is LocalFolderSource) {
      _localDirectories = <String>[entry.directoryPath];
      setState(() => _addMode = _AddSourceMode.local);
    }
  }

  Widget _buildAddForm(ColorScheme colors) {
    return switch (_addMode) {
      _AddSourceMode.server => _buildAddServerForm(colors),
      _AddSourceMode.rawS3 => _buildAddS3Form(colors),
      _AddSourceMode.local => _buildAddLocalForm(colors),
      _AddSourceMode.none => const SizedBox.shrink(),
    };
  }

  Widget _buildSettingsBackRow() {
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        onPressed: () => setState(() {
          _addMode = _AddSourceMode.none;
          _editingId = null;
          _actionError = null;
          _serverError = null;
          _localError = null;
        }),
        icon: const Icon(Icons.arrow_back_rounded),
        label: const Text('Back'),
      ),
    );
  }

  Widget _buildAddServerForm(ColorScheme colors) {
    final busy = _serverBusy;
    final needsSetup = _serverNeedsSetup == true;
    final editing = _editingId != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _buildSettingsBackRow(),
        const SizedBox(height: 8),
        _buildSectionHeader(
          colors,
          editing ? 'EDIT MEDEA SERVER' : 'ADD MEDEA SERVER',
        ),
        const SizedBox(height: 16),
        _buildTextField(
          controller: _serverUrlController,
          label: 'Server URL',
          hint: 'https://media.example.com',
          keyboardType: TextInputType.url,
          enabled: !busy,
        ),
        const SizedBox(height: 14),
        _buildTextField(
          controller: _serverUsernameController,
          label: 'Username',
          hint: 'e.g. admin',
          enabled: !busy,
        ),
        const SizedBox(height: 14),
        _buildTextField(
          controller: _serverPasswordController,
          label: editing ? 'Password (leave blank to keep)' : 'Password',
          obscure: true,
          enabled: !busy,
        ),
        const SizedBox(height: 18),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          alignment: WrapAlignment.end,
          children: <Widget>[
            OutlinedButton.icon(
              onPressed: busy ? null : _checkServer,
              icon: const Icon(Icons.network_check),
              label: const Text('Check Server'),
            ),
            FilledButton.icon(
              onPressed: busy ? null : _saveServerSource,
              icon: busy
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Icon(
                      needsSetup
                          ? Icons.person_add_alt_1_rounded
                          : Icons.login_rounded,
                    ),
              label: Text(
                editing
                    ? 'Save'
                    : (needsSetup
                          ? 'Create Admin Account'
                          : 'Sign In'),
              ),
            ),
          ],
        ),
        if (_serverStatus != null) ...<Widget>[
          const SizedBox(height: 16),
          Text(
            _serverStatus!,
            style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
          ),
        ],
        if (_serverError != null) ...<Widget>[
          const SizedBox(height: 16),
          _errorBox(_serverError!),
        ],
      ],
    );
  }

  Widget _buildAddS3Form(ColorScheme colors) {
    final editing = _editingId != null;
    return Form(
      key: _formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _buildSettingsBackRow(),
          const SizedBox(height: 8),
          _buildSectionHeader(
            colors,
            editing ? 'EDIT RAW S3 BUCKET' : 'ADD RAW S3 BUCKET',
          ),
          const SizedBox(height: 16),
          ..._s3FieldChildren(false),
          const SizedBox(height: 8),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _allowDelete,
            onChanged: (value) => setState(() => _allowDelete = value),
            title: const Text('Allow deletion'),
            subtitle: const Text(
              'Allow deleting items and their S3 objects from this bucket '
              'inside the app. Off by default so read-only buckets stay safe.',
            ),
          ),
          const SizedBox(height: 18),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            alignment: WrapAlignment.end,
            children: <Widget>[
              FilledButton.icon(
                onPressed: _saveAddS3Form,
                icon: const Icon(Icons.save_outlined),
                label: Text(editing ? 'Save Bucket' : 'Add Bucket'),
              ),
            ],
          ),
          if (_actionError != null) ...<Widget>[
            const SizedBox(height: 16),
            _errorBox(_actionError!),
          ],
        ],
      ),
    );
  }

  Widget _buildAddLocalForm(ColorScheme colors) {
    final editing = _editingId != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _buildSettingsBackRow(),
        const SizedBox(height: 8),
        _buildSectionHeader(
          colors,
          editing ? 'EDIT LOCAL FOLDER' : 'ADD LOCAL FOLDERS',
        ),
        const SizedBox(height: 16),
        _buildFolderList(colors),
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          alignment: WrapAlignment.end,
          children: <Widget>[
            OutlinedButton.icon(
              onPressed: _pickingDirectory ? null : _pickLocalDirectory,
              icon: const Icon(Icons.add_rounded),
              label: const Text('Add Folder'),
            ),
            FilledButton.icon(
              onPressed: _saveAddLocalForm,
              icon: const Icon(Icons.save_outlined),
              label: Text(editing ? 'Save Folder' : 'Add Folders'),
            ),
          ],
        ),
        if (_localError != null) ...<Widget>[
          const SizedBox(height: 16),
          _errorBox(_localError!),
        ],
      ],
    );
  }

  Future<void> _saveServerSource() async {
    final url = _serverUrlController.text.trim();
    final username = _serverUsernameController.text.trim();
    final password = _serverPasswordController.text;
    if (url.isEmpty || username.isEmpty) {
      setState(() => _serverError = 'Server URL and username are required.');
      return;
    }
    final editingId = _editingId;
    final existing = editingId == null ? null : _registry.byId(editingId);
    if (password.isEmpty && existing is MedeaServerSource) {
      // Keep the existing token; only the label changes.
      await _persistRegistryEntry(existing.copyWith(label: username));
      return;
    }
    if (password.isEmpty) {
      setState(() => _serverError = 'Password is required.');
      return;
    }
    setState(() {
      _serverBusy = true;
      _serverError = null;
      _serverStatus = null;
    });
    final client = MedeaServerClient();
    try {
      final health = await client.checkHealth(url);
      final config = health.needsSetup
          ? await client.setupAdmin(url, username, password)
          : await client.login(url, username, password);
      final entry = MedeaServerSource(
        id: editingId ?? 'server-${generateUuidV4()}',
        label: username.isEmpty ? config.serverUrl : username,
        serverUrl: config.serverUrl,
        username: config.username,
        role: config.role,
        token: config.token,
        userId: config.userId,
      );
      await _persistRegistryEntry(entry);
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _serverError = _describeServerError(error));
    } finally {
      client.dispose();
      if (mounted) {
        setState(() => _serverBusy = false);
      }
    }
  }

  Future<void> _saveAddS3Form() async {
    if (!_validateForm()) {
      return;
    }
    final s3 = _configFromForm();
    final editingId = _editingId;
    final existing = editingId == null ? null : _registry.byId(editingId);
    final entry = RawS3Source(
      id: editingId ?? 'raws3-${generateUuidV4()}',
      label: s3.bucket.trim().isEmpty ? 'S3 Bucket' : s3.bucket.trim(),
      s3Config: s3,
      activeProfileId: existing is RawS3Source ? existing.activeProfileId : null,
      allowDelete: _allowDelete,
    );
    await _persistRegistryEntry(entry);
  }

  Future<void> _saveAddLocalForm() async {
    if (_localDirectories.isEmpty) {
      setState(() => _localError = 'Add at least one folder.');
      return;
    }
    final repository = widget.registryRepository;
    if (repository == null) {
      return;
    }
    final editingId = _editingId;
    var next = _registry;
    if (editingId != null) {
      final existing = _registry.byId(editingId);
      if (existing is LocalFolderSource) {
        final path = _localDirectories.first;
        next = next.withEntry(
          existing.copyWith(directoryPath: path, label: _folderLabel(path)),
        );
      }
    } else {
      for (final path in _localDirectories) {
        next = next.withEntry(
          LocalFolderSource(
            id: 'local-${generateUuidV4()}',
            label: _folderLabel(path),
            directoryPath: path,
          ),
        );
      }
    }
    await repository.save(next);
    if (!mounted) {
      return;
    }
    setState(() {
      _registry = next;
      _addMode = _AddSourceMode.none;
      _editingId = null;
    });
    widget.onSaved?.call();
    widget.onRegistryChanged?.call();
  }

  Future<void> _persistRegistryEntry(MediaSourceEntry entry) async {
    final repository = widget.registryRepository;
    if (repository == null) {
      return;
    }
    final next = _registry.withEntry(entry);
    await repository.save(next);
    if (!mounted) {
      return;
    }
    setState(() {
      _registry = next;
      _addMode = _AddSourceMode.none;
      _editingId = null;
    });
    widget.onSaved?.call();
    widget.onRegistryChanged?.call();
  }

  Future<void> _removeSource(MediaSourceEntry entry) async {
    final repository = widget.registryRepository;
    if (repository == null) {
      return;
    }
    final next = _registry.without(entry.id);
    await repository.save(next);
    if (!mounted) {
      return;
    }
    setState(() => _registry = next);
    widget.onSaved?.call();
    widget.onRegistryChanged?.call();
  }

  Widget _buildIntegrationsCard(ColorScheme colors) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.onSurface.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _buildSectionHeader(colors, 'INTEGRATIONS'),
          const SizedBox(height: 6),
          Text(
            'Shared across every source. Medea servers can proxy metadata; '
            'raw S3 and local folders use these tokens directly.',
            style: TextStyle(
              fontSize: 12,
              height: 1.35,
              color: colors.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 16),
          _buildTextField(
            controller: _tmdbController,
            label: 'TMDB Read Token',
            obscure: _obscureTmdb,
            suffixIcon: IconButton(
              tooltip: _obscureTmdb ? 'Show TMDB token' : 'Hide TMDB token',
              onPressed: () => setState(() => _obscureTmdb = !_obscureTmdb),
              icon: Icon(
                _obscureTmdb ? Icons.visibility : Icons.visibility_off,
              ),
            ),
          ),
          const SizedBox(height: 14),
          _buildTextField(
            controller: _openSubtitlesController,
            label: 'OpenSubtitles API Key',
            obscure: _obscureOpenSubtitles,
            suffixIcon: IconButton(
              tooltip: _obscureOpenSubtitles
                  ? 'Show OpenSubtitles key'
                  : 'Hide OpenSubtitles key',
              onPressed: () => setState(
                () => _obscureOpenSubtitles = !_obscureOpenSubtitles,
              ),
              icon: Icon(
                _obscureOpenSubtitles
                    ? Icons.visibility
                    : Icons.visibility_off,
              ),
            ),
            helperText:
                'Free key from opensubtitles.com/consumers for in-app '
                'subtitle downloads',
          ),
          const SizedBox(height: 16),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton.icon(
              onPressed: _savingIntegrations ? null : _saveIntegrations,
              icon: _savingIntegrations
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.save_outlined),
              label: const Text('Save Integrations'),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _saveIntegrations() async {
    final repository = widget.integrationsRepository;
    if (repository == null) {
      return;
    }
    setState(() {
      _savingIntegrations = true;
      _actionError = null;
    });
    try {
      final config = IntegrationsConfig(
        tmdbReadToken: _tmdbController.text,
        openSubtitlesApiKey: _openSubtitlesController.text,
      );
      await repository.save(config);
      if (!mounted) {
        return;
      }
      setState(() => _integrations = config);
      _showSnack('Integrations saved.');
      widget.onSaved?.call();
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _actionError = 'Could not save integrations: $error');
    } finally {
      if (mounted) {
        setState(() => _savingIntegrations = false);
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Client profiles (client-side workspaces)
  // ---------------------------------------------------------------------------

  Future<void> _loadClientProfiles() async {
    final repository = widget.catalogRepository;
    if (repository == null) {
      return;
    }
    try {
      final store = await repository.loadClientProfiles();
      if (!mounted) {
        return;
      }
      setState(() => _clientProfiles = store);
    } catch (error) {
      debugPrint('SetupScreen: load client profiles failed: $error');
    }
  }

  Future<void> _persistClientProfiles(ClientProfileStore next) async {
    final repository = widget.catalogRepository;
    if (repository == null) {
      return;
    }
    await repository.saveClientProfiles(next);
    if (!mounted) {
      return;
    }
    setState(() => _clientProfiles = next);
  }

  String _clientSourceSummary(ClientProfile profile) {
    if (profile.allowsAllSources) {
      return 'All sources';
    }
    final labels = <String>[
      for (final id in profile.allowedSourceIds)
        for (final entry in _registry.entries)
          if (entry.id == id) entry.label,
    ];
    if (labels.isEmpty) {
      return 'No sources assigned';
    }
    return labels.join(', ');
  }

  Widget _buildClientProfilesSection(ColorScheme colors) {
    final activeId = _prefs?.activeClientProfileId;
    final profiles = _clientProfiles.profiles;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _buildSectionHeader(colors, 'CLIENT PROFILES'),
        const SizedBox(height: 4),
        Text(
          'Local workspaces that decide which sources are visible and which '
          'watch history is active on this device.',
          style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
        ),
        const SizedBox(height: 12),
        if (profiles.isEmpty)
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: colors.onSurface.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: colors.outlineVariant),
            ),
            child: Text(
              'No client profiles yet. Create one to scope sources and '
              'separate watch history.',
              style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
            ),
          )
        else
          for (final profile in profiles)
            _buildClientProfileRow(colors, profile, activeId),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: _promptCreateClientProfile,
            icon: const Icon(Icons.add_rounded, size: 18),
            label: const Text('New Client Profile'),
          ),
        ),
      ],
    );
  }

  Widget _buildClientProfileRow(
    ColorScheme colors,
    ClientProfile profile,
    String? activeId,
  ) {
    final isActive = profile.id == activeId;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: isActive
            ? colors.primary.withValues(alpha: 0.08)
            : colors.onSurface.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isActive
              ? colors.primary.withValues(alpha: 0.45)
              : colors.outlineVariant,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                isActive
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
                size: 20,
                color: colors.primary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      profile.name,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _clientSourceSummary(profile),
                      style: TextStyle(
                        fontSize: 12,
                        color: colors.onSurfaceVariant,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              if (profile.hasPin)
                const Padding(
                  padding: EdgeInsets.only(right: 4),
                  child: Icon(Icons.lock_outline, size: 15),
                ),
              TextButton(
                onPressed: isActive
                    ? null
                    : () => _activateClientProfile(profile),
                child: const Text('Switch'),
              ),
            ],
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: <Widget>[
              TextButton.icon(
                onPressed: () => _promptEditClientProfileSources(profile),
                icon: const Icon(Icons.tune_rounded, size: 16),
                label: const Text('Sources'),
              ),
              IconButton(
                tooltip: 'Delete profile',
                onPressed: () => _deleteClientProfile(profile),
                icon: const Icon(Icons.delete_outline, size: 18),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _activateClientProfile(ClientProfile profile) async {
    if (profile.hasPin) {
      final pin = await _promptClientPin(profile);
      if (pin == null || !verifyClientPin(profile, pin)) {
        if (mounted && pin != null) {
          _showSnack('Incorrect PIN.');
        }
        return;
      }
    }
    final onSelected = widget.onClientProfileSelected;
    if (onSelected != null) {
      await onSelected(profile.id);
    }
    await _loadPrefs();
    if (mounted) {
      _showSnack('Switched to ${profile.name}.');
    }
  }

  Future<String?> _promptClientPin(ClientProfile profile) async {
    final controller = TextEditingController();
    try {
      return await showDialog<String>(
        context: context,
        builder: (dialogContext) => AlertDialog(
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
        ),
      );
    } finally {
      controller.dispose();
    }
  }

  Future<void> _promptCreateClientProfile() async {
    final nameController = TextEditingController();
    final pinController = TextEditingController();
    String? error;
    ClientProfile? created;
    try {
      created = await showDialog<ClientProfile>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: const Text('New Client Profile'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                TextField(
                  controller: nameController,
                  autofocus: true,
                  textCapitalization: TextCapitalization.words,
                  decoration:
                      const InputDecoration(labelText: 'Profile name'),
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
                        color: Theme.of(context).colorScheme.error,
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
                    setDialogState(
                      () => error = 'Profile name is required.',
                    );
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
    if (created == null || !mounted) {
      return;
    }
    final profile = created;
    final duplicate = _clientProfiles.profiles.any(
      (existing) =>
          existing.name.toLowerCase() == profile.name.toLowerCase(),
    );
    if (duplicate) {
      _showSnack('A profile named "${profile.name}" already exists.');
      return;
    }
    final next = _clientProfiles.withProfile(profile);
    await _persistClientProfiles(next);
    if (mounted) {
      _showSnack('Client profile "${profile.name}" created.');
    }
  }

  Future<void> _promptEditClientProfileSources(ClientProfile profile) async {
    final entries = _registry.entries;
    var allSources = profile.allowsAllSources;
    final selected = <String>{...profile.allowedSourceIds};
    final result = await showDialog<ClientProfile>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text('Sources for ${profile.name}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('All sources'),
                value: allSources,
                onChanged: (value) =>
                    setDialogState(() => allSources = value),
              ),
              if (!allSources)
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: <Widget>[
                    for (final entry in entries)
                      FilterChip(
                        label: Text(entry.label),
                        selected: selected.contains(entry.id),
                        onSelected: (value) => setDialogState(() {
                          if (value) {
                            selected.add(entry.id);
                          } else {
                            selected.remove(entry.id);
                          }
                        }),
                      ),
                  ],
                ),
            ],
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(
                profile.copyWith(
                  allowedSourceIds:
                      allSources ? const <String>[] : selected.toList(),
                ),
              ),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (result == null || !mounted) {
      return;
    }
    await _persistClientProfiles(_clientProfiles.withProfile(result));
    if (mounted) {
      _showSnack('Sources updated for ${result.name}.');
    }
  }

  Future<void> _deleteClientProfile(ClientProfile profile) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete client profile'),
        content: Text(
          'Remove "${profile.name}" from this device? Local watch history '
          'for this profile is kept on disk but hidden.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    final wasActive = _prefs?.activeClientProfileId == profile.id;
    await _persistClientProfiles(_clientProfiles.withoutProfile(profile.id));
    if (wasActive) {
      final onSelected = widget.onClientProfileSelected;
      if (onSelected != null) {
        await onSelected(null);
      }
      await _loadPrefs();
    }
    if (mounted) {
      _showSnack('Client profile "${profile.name}" deleted.');
    }
  }

  Widget _buildAccountSection(ColorScheme colors) {
    // Client profile activation and dialogs live below.
    final servers = _registry.serverSources;
    final buckets = _registry.rawS3Sources;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _buildSectionHeader(colors, 'PROFILES / ACCOUNT'),
        const SizedBox(height: 12),
        for (final bucket in buckets) _buildBucketProfileRow(colors, bucket),
        for (final server in servers) _buildServerAccountRow(colors, server),
      ],
    );
  }

  Widget _buildBucketProfileRow(ColorScheme colors, RawS3Source bucket) {
    final profiles = _bucketProfiles[bucket.id] ?? const <UserProfile>[];
    final activeId = bucket.activeProfileId;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.onSurface.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                Icons.switch_account_rounded,
                size: 22,
                color: colors.primary,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      bucket.label,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      activeId == null
                          ? (profiles.isEmpty
                              ? 'No profiles yet'
                              : 'No profile selected')
                          : 'Active: ${_profileName(bucket, activeId)}',
                      style: TextStyle(
                        fontSize: 12,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (profiles.isNotEmpty) ...<Widget>[
            const SizedBox(height: 8),
            for (final profile in profiles)
              Row(
                children: <Widget>[
                  Icon(
                    profile.id == activeId
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    size: 18,
                    color: colors.primary,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      profile.name,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (profile.hasPin)
                    const Icon(Icons.lock_outline, size: 15),
                  TextButton(
                    onPressed: profile.id == activeId
                        ? null
                        : () => _switchProfile(bucket, profile),
                    child: const Text('Switch'),
                  ),
                  IconButton(
                    tooltip: 'Delete profile',
                    onPressed: () => _deleteProfile(bucket, profile),
                    icon: const Icon(Icons.delete_outline, size: 18),
                  ),
                ],
              ),
          ],
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: () => _createProfile(bucket),
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('New Profile'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildServerAccountRow(ColorScheme colors, MedeaServerSource server) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.primary.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.primary.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: <Widget>[
          Icon(Icons.dns_rounded, size: 22, color: colors.primary),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  server.username.isEmpty ? server.label : server.username,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  server.subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          TextButton.icon(
            onPressed: () => _switchServerAccount(server),
            icon: const Icon(Icons.swap_horiz_rounded, size: 18),
            label: const Text('Switch'),
          ),
          OutlinedButton.icon(
            onPressed: () => _removeSource(server),
            icon: const Icon(Icons.logout_rounded),
            label: const Text('Sign out'),
          ),
        ],
      ),
    );
  }

  Future<void> _loadBucketProfiles() async {
    for (final bucket in _registry.rawS3Sources) {
      final s3 = S3Client(config: bucket.s3Config);
      try {
        final store = await CatalogRepository(s3: s3).loadProfiles();
        if (!mounted) {
          return;
        }
        setState(() => _bucketProfiles[bucket.id] = store.profiles);
      } catch (error) {
        debugPrint('SetupScreen: load profiles for ${bucket.id} failed: $error');
      } finally {
        s3.dispose();
      }
    }
  }

  String _profileName(RawS3Source bucket, String id) {
    for (final profile in _bucketProfiles[bucket.id] ?? const <UserProfile>[]) {
      if (profile.id == id) {
        return profile.name;
      }
    }
    return id;
  }

  Future<void> _createProfile(RawS3Source bucket) async {
    final nameController = TextEditingController();
    final pinController = TextEditingController();
    String? error;
    UserProfile? created;
    try {
      created = await showDialog<UserProfile>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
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
                        color: Theme.of(context).colorScheme.error,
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
                    UserProfile(
                      id: generateUuidV4(),
                      name: name,
                      pinHash: pin.isEmpty ? null : hashPin(pin),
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
    if (created == null || !mounted) {
      return;
    }
    final profile = created;
    final s3 = S3Client(config: bucket.s3Config);
    try {
      final repository = CatalogRepository(s3: s3);
      final store = await repository.loadProfiles();
      if (store.profiles.any(
        (existing) =>
            existing.name.toLowerCase() == profile.name.toLowerCase(),
      )) {
        if (mounted) {
          _showSnack('A profile named "${profile.name}" already exists.');
        }
        return;
      }
      final next = store.withProfile(profile).copyWith(
        updatedAt: DateTime.now().toUtc().toIso8601String(),
      );
      await repository.saveProfiles(next);
      if (!mounted) {
        return;
      }
      await _persistRegistryEntry(
        bucket.copyWith(activeProfileId: profile.id),
      );
      await _loadBucketProfiles();
      if (mounted) {
        _showSnack('Profile "${profile.name}" created.');
      }
    } catch (error) {
      if (mounted) {
        _showSnack('Could not create profile: $error');
      }
    } finally {
      s3.dispose();
    }
  }

  Future<void> _switchProfile(RawS3Source bucket, UserProfile profile) async {
    if (profile.hasPin) {
      final pin = await _promptProfilePin(profile);
      if (pin == null || !mounted) {
        return;
      }
      if (!verifyPin(profile, pin)) {
        _showSnack('Incorrect PIN.');
        return;
      }
    }
    await _persistRegistryEntry(bucket.copyWith(activeProfileId: profile.id));
    if (mounted) {
      _showSnack('Switched to ${profile.name}.');
    }
  }

  Future<void> _deleteProfile(RawS3Source bucket, UserProfile profile) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Delete ${profile.name}?'),
        content: const Text(
          'This removes the profile from the shared bucket. Per-device watch '
          'progress files stay in place.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    final s3 = S3Client(config: bucket.s3Config);
    try {
      final repository = CatalogRepository(s3: s3);
      final store = await repository.loadProfiles();
      final remaining = store.profiles
          .where((existing) => existing.id != profile.id)
          .toList(growable: false);
      await repository.saveProfiles(
        ProfileStore(version: store.version, profiles: remaining).copyWith(
          updatedAt: DateTime.now().toUtc().toIso8601String(),
        ),
      );
      if (!mounted) {
        return;
      }
      if (bucket.activeProfileId == profile.id) {
        await _persistRegistryEntry(
          bucket.copyWith(
            activeProfileId: remaining.isEmpty ? null : remaining.first.id,
          ),
        );
      }
      await _loadBucketProfiles();
      if (mounted) {
        _showSnack('Deleted ${profile.name}.');
      }
    } catch (error) {
      if (mounted) {
        _showSnack('Could not delete profile: $error');
      }
    } finally {
      s3.dispose();
    }
  }

  Future<String?> _promptProfilePin(UserProfile profile) async {
    final controller = TextEditingController();
    try {
      return await showDialog<String>(
        context: context,
        builder: (dialogContext) => AlertDialog(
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
        ),
      );
    } finally {
      controller.dispose();
    }
  }

  Future<void> _switchServerAccount(MedeaServerSource server) async {
    final servers = _registry.serverSources;
    if (servers.length <= 1) {
      _showSnack('This is the active server account.');
      return;
    }
    final selected = await showDialog<String>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: const Text('Switch Server Account'),
        children: <Widget>[
          for (final candidate in servers)
            SimpleDialogOption(
              onPressed: () => Navigator.of(dialogContext).pop(candidate.id),
              child: Row(
                children: <Widget>[
                  Icon(
                    candidate.id == server.id
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    size: 18,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      candidate.username.isEmpty
                          ? candidate.label
                          : candidate.username,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
    if (selected == null || selected == server.id || !mounted) {
      return;
    }
    final chosen = _registry.byId(selected);
    final repository = widget.registryRepository;
    if (chosen == null || repository == null) {
      return;
    }
    // Move the chosen account to the front so it becomes the primary server.
    final reordered = <MediaSourceEntry>[
      chosen,
      for (final entry in _registry.entries)
        if (entry.id != chosen.id) entry,
    ];
    final next = SourceRegistry(
      version: _registry.version,
      entries: reordered,
    );
    await repository.save(next);
    if (!mounted) {
      return;
    }
    setState(() => _registry = next);
    widget.onSaved?.call();
    widget.onRegistryChanged?.call();
    _showSnack('Switched server account.');
  }

  String _folderLabel(String path) {
    final normalized = path.replaceAll('\\', '/');
    final segments = normalized
        .split('/')
        .where((segment) => segment.isNotEmpty)
        .toList();
    if (segments.isEmpty) {
      return path;
    }
    return segments.last;
  }

  /// Adds an entry to the registry without navigating away (used by onboarding).
  Future<void> _saveRegistryEntry(MediaSourceEntry entry) async {
    final repository = widget.registryRepository;
    if (repository == null) {
      return;
    }
    final next = _registry.withEntry(entry);
    await repository.save(next);
    _registry = next;
  }

  // ---------------------------------------------------------------------------
  // Onboarding
  // ---------------------------------------------------------------------------

  Widget _buildOnboarding(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: switch (_mode) {
                _OnboardingMode.choice => _buildOnboardingChoice(colors),
                _OnboardingMode.server => _buildOnboardingServer(colors),
                _OnboardingMode.offline => _buildOnboardingOffline(colors),
                _OnboardingMode.remote => _buildOnboardingRemote(colors),
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildOnboardingChoice(ColorScheme colors) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _buildHeader(colors),
        const SizedBox(height: 28),
        Text(
          'How do you want to start?',
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          'Start offline with folders on this device, or connect a remote '
          'Garage S3 bucket. You can add both later in Settings.',
          style: TextStyle(
            fontSize: 13,
            height: 1.4,
            color: colors.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 20),
        _buildChoiceCard(
          colors: colors,
          icon: Icons.dns_rounded,
          title: 'Connect Medea Server (Recommended)',
          subtitle:
              'Sign in with a username and password. Syncs your library and '
              'progress across devices.',
          onTap: () => setState(() => _mode = _OnboardingMode.server),
        ),
        const SizedBox(height: 12),
        _buildChoiceCard(
          colors: colors,
          icon: Icons.folder_open_rounded,
          title: 'Start Offline (Local Folders)',
          subtitle: 'Scan videos already on this device. No account needed.',
          onTap: () => setState(() => _mode = _OnboardingMode.offline),
        ),
        const SizedBox(height: 12),
        _buildChoiceCard(
          colors: colors,
          icon: Icons.cloud_rounded,
          title: 'Connect Raw S3 (Advanced)',
          subtitle: 'Sync a library from your own Garage S3 bucket.',
          onTap: () => setState(() => _mode = _OnboardingMode.remote),
        ),
      ],
    );
  }

  Widget _buildChoiceCard({
    required ColorScheme colors,
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: colors.onSurface.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: colors.outlineVariant),
        ),
        child: Row(
          children: <Widget>[
            Icon(icon, size: 28, color: colors.primary),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.35,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Icon(Icons.chevron_right_rounded, color: colors.onSurfaceVariant),
          ],
        ),
      ),
    );
  }

  Widget _buildBackRow() {
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        onPressed: () => setState(() => _mode = _OnboardingMode.choice),
        icon: const Icon(Icons.arrow_back_rounded),
        label: const Text('Back'),
      ),
    );
  }

  Widget _buildOnboardingServer(ColorScheme colors) {
    final busy = _serverBusy;
    final needsSetup = _serverNeedsSetup == true;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _buildBackRow(),
        const SizedBox(height: 8),
        _buildHeader(colors),
        const SizedBox(height: 20),
        Text(
          'Sign in to your personal Medea Hub Server. Movies and episodes '
          'stream directly from your S3 storage — the server only handles '
          'accounts, metadata and progress.',
          style: TextStyle(
            fontSize: 13,
            height: 1.4,
            color: colors.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 20),
        _buildTextField(
          controller: _serverUrlController,
          label: 'Server URL',
          hint: 'https://media.example.com',
          keyboardType: TextInputType.url,
          enabled: !busy,
        ),
        const SizedBox(height: 14),
        _buildTextField(
          controller: _serverUsernameController,
          label: 'Username',
          hint: 'e.g. admin',
          enabled: !busy,
        ),
        const SizedBox(height: 14),
        _buildTextField(
          controller: _serverPasswordController,
          label: 'Password',
          obscure: true,
          enabled: !busy,
        ),
        const SizedBox(height: 18),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          alignment: WrapAlignment.end,
          children: <Widget>[
            OutlinedButton.icon(
              onPressed: busy ? null : _checkServer,
              icon: _serverBusy && !needsSetup
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.network_check),
              label: const Text('Check Server'),
            ),
            FilledButton.icon(
              onPressed: busy ? null : _connectServer,
              icon: _serverBusy
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Icon(
                      needsSetup
                          ? Icons.person_add_alt_1_rounded
                          : Icons.login_rounded,
                    ),
              label: Text(needsSetup ? 'Create Admin Account' : 'Sign In'),
            ),
          ],
        ),
        if (_serverStatus != null) ...[
          const SizedBox(height: 16),
          Row(
            children: <Widget>[
              Icon(Icons.check_circle, size: 18, color: colors.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _serverStatus!,
                  style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
                ),
              ),
            ],
          ),
        ],
        if (_serverError != null) ...[
          const SizedBox(height: 16),
          _errorBox(_serverError!),
        ],
      ],
    );
  }

  Future<void> _checkServer() async {
    final url = _serverUrlController.text.trim();
    if (url.isEmpty) {
      setState(() => _serverError = 'Enter the server URL first.');
      return;
    }
    setState(() {
      _serverBusy = true;
      _serverError = null;
      _serverStatus = null;
      _serverNeedsSetup = null;
    });
    final client = MedeaServerClient();
    try {
      final health = await client.checkHealth(url);
      if (!mounted) {
        return;
      }
      setState(() {
        _serverNeedsSetup = health.needsSetup;
        _serverStatus = health.needsSetup
            ? 'Server reachable — no accounts yet. Create the first admin.'
            : 'Server reachable. Sign in to continue.';
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _serverError = _describeServerError(error));
    } finally {
      client.dispose();
      if (mounted) {
        setState(() => _serverBusy = false);
      }
    }
  }

  Future<void> _connectServer() async {
    final url = _serverUrlController.text.trim();
    final username = _serverUsernameController.text.trim();
    final password = _serverPasswordController.text;
    if (url.isEmpty || username.isEmpty || password.isEmpty) {
      setState(() => _serverError = 'Server URL, username and password are '
          'all required.');
      return;
    }
    setState(() {
      _serverBusy = true;
      _serverError = null;
      _serverStatus = null;
    });
    final client = MedeaServerClient();
    try {
      final health = await client.checkHealth(url);
      final config = health.needsSetup
          ? await client.setupAdmin(url, username, password)
          : await client.login(url, username, password);
      await _repository.saveServerConfig(config);
      await _saveRegistryEntry(
        MedeaServerSource(
          id: 'server-${generateUuidV4()}',
          label: config.username.isEmpty ? config.serverUrl : config.username,
          serverUrl: config.serverUrl,
          username: config.username,
          role: config.role,
          token: config.token,
          userId: config.userId,
        ),
      );
      if (!mounted) {
        return;
      }
      widget.onSaved?.call();
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _serverError = _describeServerError(error));
    } finally {
      client.dispose();
      if (mounted) {
        setState(() => _serverBusy = false);
      }
    }
  }

  String _describeServerError(Object error) {
    if (error is MedeaServerException) {
      return error.message;
    }
    if (error is ConfigStorageException) {
      return error.message;
    }
    return error.toString();
  }

  Widget _buildOnboardingOffline(ColorScheme colors) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _buildBackRow(),
        const SizedBox(height: 8),
        _buildHeader(colors),
        const SizedBox(height: 24),
        Text(
          'Choose folders with movies and TV episodes. Medea scans them '
          'recursively and plays them directly from disk.',
          style: TextStyle(
            fontSize: 13,
            height: 1.4,
            color: colors.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 16),
        _buildFolderList(colors),
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          alignment: WrapAlignment.end,
          children: <Widget>[
            OutlinedButton.icon(
              onPressed: _pickingDirectory ? null : _pickLocalDirectory,
              icon: _pickingDirectory
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.add_rounded),
              label: const Text('Add Folder'),
            ),
            FilledButton.icon(
              onPressed: (_savingLocal || _localDirectories.isEmpty)
                  ? null
                  : _startOffline,
              icon: _savingLocal
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.play_arrow_rounded),
              label: const Text('Start Watching'),
            ),
          ],
        ),
        if (_localError != null) ...[
          const SizedBox(height: 16),
          _errorBox(_localError!),
        ],
      ],
    );
  }

  Widget _buildOnboardingRemote(ColorScheme colors) {
    final busy = _connecting;
    return Form(
      key: _formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _buildBackRow(),
          const SizedBox(height: 8),
          _buildHeader(colors),
          const SizedBox(height: 20),
          ..._s3FieldChildren(busy),
          const SizedBox(height: 18),
          Text(
            'Create a profile',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: colors.onSurface,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Profiles keep separate watch histories in the same bucket.',
            style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
          ),
          const SizedBox(height: 12),
          _buildTextField(
            controller: _profileNameController,
            label: 'Profile Name',
            hint: 'e.g. Alex',
            enabled: !busy,
          ),
          const SizedBox(height: 14),
          _buildTextField(
            controller: _profilePinController,
            label: '4-digit PIN (optional)',
            enabled: !busy,
            keyboardType: TextInputType.number,
            validator: _validatePin,
          ),
          const SizedBox(height: 20),
          _buildRemoteActions(busy),
          if (_profileError != null) ...[
            const SizedBox(height: 16),
            _errorBox(_profileError!),
          ],
          if (_actionError != null) ...[
            const SizedBox(height: 16),
            _errorBox(_actionError!),
          ],
          if (_steps.isNotEmpty) ...[
            const SizedBox(height: 20),
            _buildSteps(colors),
          ],
        ],
      ),
    );
  }

  Widget _buildRemoteActions(bool busy) {
    return Wrap(
      spacing: 12,
      runSpacing: 12,
      alignment: WrapAlignment.end,
      children: <Widget>[
        OutlinedButton.icon(
          onPressed: busy ? null : _testConnection,
          icon: const Icon(Icons.network_check),
          label: const Text('Test Connection'),
        ),
        FilledButton.icon(
          onPressed: busy ? null : _saveOnboardingRemote,
          icon: _connecting
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.link_rounded),
          label: const Text('Connect'),
        ),
      ],
    );
  }
}

enum _StepStatus { pending, running, success, failure }

/// Which onboarding screen is currently visible.
enum _OnboardingMode { choice, server, offline, remote }

/// Which add-source form the settings screen is currently editing.
enum _AddSourceMode { none, server, rawS3, local }

class _TestStep {
  _TestStep(this.label);

  final String label;
  _StepStatus status = _StepStatus.pending;
  String? detail;
}

/// A selectable accent swatch shown in the Appearance settings card.
class _AccentSwatch extends StatelessWidget {
  const _AccentSwatch({
    required this.accent,
    required this.selected,
    required this.onTap,
  });

  final MedeaAccent accent;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final onAccent = MedeaTheme.onAccentOf(accent);
    return InkWell(
      borderRadius: BorderRadius.circular(MedeaTheme.radiusSmall),
      onTap: onTap,
      child: Container(
        width: 150,
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: MedeaColors.surfaceHigh,
          borderRadius: BorderRadius.circular(MedeaTheme.radiusSmall),
          border: Border.all(
            color: selected ? accent.color : MedeaColors.border,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: Row(
          children: <Widget>[
            Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                color: accent.color,
                shape: BoxShape.circle,
              ),
              child: selected
                  ? Icon(Icons.check_rounded, size: 16, color: onAccent)
                  : null,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                accent.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: MedeaColors.textPrimary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
