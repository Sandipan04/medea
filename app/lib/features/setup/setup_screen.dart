import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import '../../core/config/config_repository.dart';
import '../../core/config/s3_config.dart';
import '../../core/s3/s3_client.dart';

/// Phase 1 entry point: collect S3 credentials and verify the connection.
class SetupScreen extends StatefulWidget {
  const SetupScreen({super.key, this.repository, this.onSaved});

  /// Injectable repository, primarily for widget tests.
  final ConfigRepository? repository;

  /// Invoked after the configuration is saved successfully.
  final VoidCallback? onSaved;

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

  late final ConfigRepository _repository;

  bool _obscureSecret = true;
  bool _saving = false;
  bool _testing = false;
  String? _loadError;
  String? _actionError;
  List<_TestStep> _steps = <_TestStep>[];

  @override
  void initState() {
    super.initState();
    _repository = widget.repository ?? ConfigRepository();
    unawaited(_loadSavedConfig());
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
        _tmdbController.text = config.tmdbReadToken ?? '';
        _openSubtitlesController.text = config.openSubtitlesApiKey ?? '';
      });
    } on ConfigStorageException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _loadError = error.message);
    }
  }

  S3Config _configFromForm() {
    final token = _tmdbController.text.trim();
    final openSubtitlesKey = _openSubtitlesController.text.trim();
    return S3Config(
      endpoint: _endpointController.text,
      bucket: _bucketController.text.trim(),
      region: _regionController.text.trim(),
      accessKeyId: _accessKeyController.text.trim(),
      secretAccessKey: _secretController.text,
      tmdbReadToken: token.isEmpty ? null : token,
      openSubtitlesApiKey: openSubtitlesKey.isEmpty ? null : openSubtitlesKey,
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
                      validator: (value) =>
                          _required(value, 'Bucket name is required'),
                    ),
                    const SizedBox(height: 14),
                    _buildTextField(
                      controller: _regionController,
                      label: 'Region',
                      hint: S3Config.defaultRegion,
                      enabled: !busy,
                      validator: (value) =>
                          _required(value, 'Region is required'),
                    ),
                    const SizedBox(height: 14),
                    _buildTextField(
                      controller: _accessKeyController,
                      label: 'Access Key ID',
                      enabled: !busy,
                      validator: (value) =>
                          _required(value, 'Access key id is required'),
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
                          _obscureSecret
                              ? Icons.visibility
                              : Icons.visibility_off,
                        ),
                      ),
                      validator: (value) {
                        if (value == null || value.trim().isEmpty) {
                          return 'Secret access key is required';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 14),
                    _buildTextField(
                      controller: _tmdbController,
                      label: 'TMDB Read Token (optional)',
                      enabled: !busy,
                    ),
                    const SizedBox(height: 14),
                    _buildTextField(
                      controller: _openSubtitlesController,
                      label: 'OpenSubtitles API Key (optional)',
                      enabled: !busy,
                      helperText:
                          'Optional — free key from opensubtitles.com/consumers '
                          'for in-app subtitle downloads',
                    ),
                    const SizedBox(height: 20),
                    _buildActions(busy),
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
}

enum _StepStatus { pending, running, success, failure }

class _TestStep {
  _TestStep(this.label);

  final String label;
  _StepStatus status = _StepStatus.pending;
  String? detail;
}
