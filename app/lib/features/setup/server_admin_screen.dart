import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/server/medea_server_client.dart';
import '../../core/sources/source_models.dart';
import '../../core/theme/medea_theme.dart';

/// Which tab the [ServerAdminScreen] should open on.
enum ServerAdminTab { storages, users }

/// A dark, admin-only console for managing a connected Medea Hub Server.
///
/// Two tabs mirror the server's admin API: **Storage Nodes** (register/remove
/// S3-compatible backends, solving "no storage configured") and **Users**
/// (create/delete accounts and their roles). Every action runs against the
/// server directly; the client never holds bucket credentials.
class ServerAdminScreen extends StatefulWidget {
  const ServerAdminScreen({
    super.key,
    required this.client,
    required this.source,
    this.initialTab = ServerAdminTab.storages,
  });

  /// Authenticated server client (must be an admin).
  final MedeaServerClient client;

  /// The signed-in admin source, used for its label and to guard self-deletion.
  final MedeaServerSource source;

  /// Tab to show first.
  final ServerAdminTab initialTab;

  @override
  State<ServerAdminScreen> createState() => _ServerAdminScreenState();
}

class _ServerAdminScreenState extends State<ServerAdminScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;

  List<ServerStorageNode> _storages = <ServerStorageNode>[];
  List<ServerUser> _users = <ServerUser>[];
  bool _loadingStorages = true;
  bool _loadingUsers = true;
  String? _storagesError;
  String? _usersError;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(
      length: 2,
      vsync: this,
      initialIndex: widget.initialTab.index,
    );
    unawaited(_loadStorages());
    unawaited(_loadUsers());
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _loadStorages() async {
    setState(() {
      _loadingStorages = true;
      _storagesError = null;
    });
    try {
      final nodes = await widget.client.listStorages();
      if (!mounted) {
        return;
      }
      setState(() {
        _storages = nodes;
        _loadingStorages = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _storagesError = _describe(error);
        _loadingStorages = false;
      });
    }
  }

  Future<void> _loadUsers() async {
    setState(() {
      _loadingUsers = true;
      _usersError = null;
    });
    try {
      final users = await widget.client.listUsers();
      if (!mounted) {
        return;
      }
      setState(() {
        _users = users;
        _loadingUsers = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _usersError = _describe(error);
        _loadingUsers = false;
      });
    }
  }

  Future<void> _addStorage() async {
    final created = await showDialog<bool>(
      context: context,
      builder: (dialogContext) =>
          _AddStorageDialog(client: widget.client),
    );
    if (created == true) {
      await _loadStorages();
    }
  }

  Future<void> _removeStorage(ServerStorageNode node) async {
    final confirmed = await _confirm(
      title: 'Remove storage node?',
      message:
          '"${node.name}" (${node.bucket}) will no longer accept uploads or '
          'serve new streams. Existing files in the bucket are not deleted.',
      confirmLabel: 'Remove',
    );
    if (!confirmed) {
      return;
    }
    try {
      await widget.client.deleteStorage(node.id);
      if (!mounted) {
        return;
      }
      _snack('Storage node removed.');
      await _loadStorages();
    } catch (error) {
      if (!mounted) {
        return;
      }
      _snack(_describe(error), error: true);
    }
  }

  Future<void> _createUser() async {
    final created = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => _CreateUserDialog(client: widget.client),
    );
    if (created == true) {
      await _loadUsers();
    }
  }

  Future<void> _removeUser(ServerUser user) async {
    final confirmed = await _confirm(
      title: 'Delete user?',
      message:
          'Account "${user.username}" (${user.role}) will be permanently '
          'removed. Their watch progress stays but can no longer be accessed.',
      confirmLabel: 'Delete',
    );
    if (!confirmed) {
      return;
    }
    try {
      await widget.client.deleteUser(user.id);
      if (!mounted) {
        return;
      }
      _snack('User deleted.');
      await _loadUsers();
    } catch (error) {
      if (!mounted) {
        return;
      }
      _snack(_describe(error), error: true);
    }
  }

  bool _isSelf(ServerUser user) {
    final selfId = widget.source.userId;
    if (selfId != null && selfId.isNotEmpty) {
      return user.id == selfId;
    }
    return user.username == widget.source.username;
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Server Admin'),
        bottom: TabBar(
          controller: _tabs,
          tabs: const <Widget>[
            Tab(icon: Icon(Icons.sd_storage_outlined), text: 'Storage Nodes'),
            Tab(icon: Icon(Icons.people_alt_outlined), text: 'Users'),
          ],
        ),
      ),
      body: SafeArea(
        child: TabBarView(
          controller: _tabs,
          children: <Widget>[
            _buildStoragesTab(colors),
            _buildUsersTab(colors),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Storage Nodes tab
  // ---------------------------------------------------------------------------

  Widget _buildStoragesTab(ColorScheme colors) {
    return RefreshIndicator(
      onRefresh: _loadStorages,
      child: ListView(
        padding: const EdgeInsets.symmetric(
          horizontal: MedeaTheme.pagePadding,
          vertical: 20,
        ),
        children: <Widget>[
          _intro(
            colors,
            icon: Icons.cloud_queue_rounded,
            title: 'Storage Nodes',
            body:
                'Backends that hold your media. At least one node is required '
                'before uploads can be routed to this server.',
          ),
          const SizedBox(height: 16),
          if (_loadingStorages)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 40),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_storagesError != null)
            _errorBox(colors, _storagesError!, onRetry: _loadStorages)
          else if (_storages.isEmpty)
            _emptyCard(
              colors,
              icon: Icons.cloud_off_rounded,
              text: 'No storage configured yet. Add a node to start uploading.',
            )
          else
            for (final node in _storages) _storageCard(colors, node),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _addStorage,
            icon: const Icon(Icons.add_rounded),
            label: const Text('+ Add Storage Node'),
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 14),
            ),
          ),
        ],
      ),
    );
  }

  Widget _storageCard(ColorScheme colors, ServerStorageNode node) {
    final quota = node.maxStorageBytes == null
        ? 'Unlimited'
        : _formatBytes(node.maxStorageBytes!);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: _cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.storage_rounded, size: 24, color: colors.primary),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      node.name.isEmpty ? node.bucket : node.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      node.endpoint,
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
              IconButton(
                tooltip: 'Remove node',
                onPressed: () => _removeStorage(node),
                icon: const Icon(Icons.delete_outline_rounded),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              _pill(colors, 'bucket: ${node.bucket}'),
              _pill(colors, 'region: ${node.region}'),
              _pill(colors, node.pathStyle ? 'path-style' : 'vhost-style'),
              _pill(colors, 'quota: $quota'),
            ],
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Users tab
  // ---------------------------------------------------------------------------

  Widget _buildUsersTab(ColorScheme colors) {
    return RefreshIndicator(
      onRefresh: _loadUsers,
      child: ListView(
        padding: const EdgeInsets.symmetric(
          horizontal: MedeaTheme.pagePadding,
          vertical: 20,
        ),
        children: <Widget>[
          _intro(
            colors,
            icon: Icons.people_alt_rounded,
            title: 'Users',
            body:
                'Accounts that can sign in to this server. Admins can manage '
                'media, storages, and other users; regular users are read-only.',
          ),
          const SizedBox(height: 16),
          if (_loadingUsers)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 40),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_usersError != null)
            _errorBox(colors, _usersError!, onRetry: _loadUsers)
          else if (_users.isEmpty)
            _emptyCard(
              colors,
              icon: Icons.person_off_rounded,
              text: 'No users reported by the server.',
            )
          else
            for (final user in _users) _userCard(colors, user),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _createUser,
            icon: const Icon(Icons.person_add_alt_1_rounded),
            label: const Text('+ Create User'),
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 14),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _editStorageAccess(ServerUser user) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => _UserStorageAccessDialog(
        client: widget.client,
        user: user,
        storages: _storages,
      ),
    );
    if (saved == true) {
      await _loadUsers();
    }
  }

  Widget _userCard(ColorScheme colors, ServerUser user) {
    final self = _isSelf(user);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: _cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                user.isAdmin
                    ? Icons.shield_rounded
                    : Icons.person_outline_rounded,
                size: 24,
                color: user.isAdmin ? colors.primary : colors.onSurfaceVariant,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Flexible(
                          child: Text(
                            user.username,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (self) ...<Widget>[
                          const SizedBox(width: 8),
                          _pill(colors, 'you'),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      user.role == 'admin' ? 'Administrator' : 'User',
                      style: TextStyle(
                        fontSize: 12,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip:
                    self ? 'You cannot delete your own account' : 'Delete user',
                onPressed: self ? null : () => _removeUser(user),
                icon: const Icon(Icons.delete_outline_rounded),
              ),
            ],
          ),
          if (!user.isAdmin) ...<Widget>[
            const SizedBox(height: 10),
            Row(
              children: <Widget>[
                Icon(
                  Icons.lock_outline_rounded,
                  size: 18,
                  color: colors.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _describeStorageAccess(user),
                    style: TextStyle(
                      fontSize: 12,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
                TextButton.icon(
                  onPressed: () => _editStorageAccess(user),
                  icon: const Icon(Icons.tune_rounded, size: 16),
                  label: const Text('Storage Access'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  String _describeStorageAccess(ServerUser user) {
    if (user.isAdmin || !user.restrictStorages) {
      return 'Storage access: all storages';
    }
    if (user.storageIds.isEmpty) {
      return 'Storage access: no storages';
    }
    return 'Storage access: ${user.storageIds.length} selected';
  }

  // ---------------------------------------------------------------------------
  // Shared bits
  // ---------------------------------------------------------------------------

  Widget _intro(
    ColorScheme colors, {
    required IconData icon,
    required String title,
    required String body,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Icon(icon, size: 26, color: colors.primary),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                title,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                body,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.4,
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _emptyCard(
    ColorScheme colors, {
    required IconData icon,
    required String text,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 28),
      decoration: _cardDecoration(),
      child: Column(
        children: <Widget>[
          Icon(icon, size: 34, color: colors.onSurfaceVariant),
          const SizedBox(height: 10),
          Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  Widget _errorBox(
    ColorScheme colors,
    String message, {
    required Future<void> Function() onRetry,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.error.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(MedeaTheme.radius),
        border: Border.all(color: colors.error.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.error_outline_rounded, size: 18, color: colors.error),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  message,
                  style: TextStyle(fontSize: 13, color: colors.onSurface),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerRight,
            child: OutlinedButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Retry'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _pill(ColorScheme colors, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: colors.onSurface.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Text(
        label,
        style: TextStyle(fontSize: 11, color: colors.onSurfaceVariant),
      ),
    );
  }

  BoxDecoration _cardDecoration() {
    return BoxDecoration(
      color: MedeaColors.surface,
      borderRadius: BorderRadius.circular(MedeaTheme.radius),
      border: Border.all(color: MedeaColors.border),
    );
  }

  Future<bool> _confirm({
    required String title,
    required String message,
    required String confirmLabel,
  }) async {
    final colors = Theme.of(context).colorScheme;
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: colors.error),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
    return result == true;
  }

  void _snack(String message, {bool error = false}) {
    final colors = Theme.of(context).colorScheme;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          backgroundColor: error ? colors.error : null,
        ),
      );
  }

  static String _describe(Object error) {
    if (error is MedeaServerException) {
      return error.message;
    }
    return error.toString();
  }

  static String _formatBytes(int bytes) {
    if (bytes <= 0) {
      return 'Unlimited';
    }
    const units = <String>['B', 'KB', 'MB', 'GB', 'TB'];
    var value = bytes.toDouble();
    var unit = 0;
    while (value >= 1024 && unit < units.length - 1) {
      value /= 1024;
      unit++;
    }
    final rounded = value >= 100 ? value.toStringAsFixed(0) : value.toStringAsFixed(1);
    return '$rounded ${units[unit]}';
  }
}

// -----------------------------------------------------------------------------
// Add Storage dialog
// -----------------------------------------------------------------------------

class _AddStorageDialog extends StatefulWidget {
  const _AddStorageDialog({required this.client});

  final MedeaServerClient client;

  @override
  State<_AddStorageDialog> createState() => _AddStorageDialogState();
}

class _AddStorageDialogState extends State<_AddStorageDialog> {
  final _nameController = TextEditingController();
  final _endpointController = TextEditingController();
  final _bucketController = TextEditingController();
  final _regionController = TextEditingController(text: 'garage');
  final _accessKeyController = TextEditingController();
  final _secretController = TextEditingController();
  final _maxGbController = TextEditingController();

  String _type = 'local';
  bool _pathStyle = true;
  bool _obscureSecret = true;
  bool _saving = false;
  String? _error;

  static const Map<String, String> _typeLabels = <String, String>{
    'local': 'Local Disk',
    's3': 'S3 Compatible (Garage / R2 / AWS / B2)',
    'azure_blob': 'Azure Blob Storage',
  };

  static const Map<String, String> _typeHints = <String, String>{
    'local': 'Files live on this server\'s own disk. No cloud account needed.',
    's3': 'Garage, Cloudflare R2, Backblaze B2, MinIO, or AWS S3.',
    'azure_blob': 'A container inside an Azure Storage account.',
  };

  bool get _isLocal => _type == 'local';
  bool get _isAzure => _type == 'azure_blob';

  @override
  void dispose() {
    _nameController.dispose();
    _endpointController.dispose();
    _bucketController.dispose();
    _regionController.dispose();
    _accessKeyController.dispose();
    _secretController.dispose();
    _maxGbController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final endpoint = _endpointController.text.trim();
    final bucket = _bucketController.text.trim();
    final region = _regionController.text.trim();
    final accessKey = _accessKeyController.text.trim();
    final secret = _secretController.text;
    final name = _nameController.text.trim();

    final problems = <String>[];
    if (endpoint.isEmpty) {
      problems.add(
        _isLocal
            ? 'A root folder path is required.'
            : 'An endpoint URL is required.',
      );
    }
    if (!_isLocal && bucket.isEmpty) {
      problems.add(_isAzure ? 'A container name is required.' : 'A bucket is required.');
    }
    if (!_isLocal && accessKey.isEmpty) {
      problems.add(
        _isAzure
            ? 'The storage account name is required.'
            : 'An access key is required.',
      );
    }
    if (!_isLocal && secret.isEmpty) {
      problems.add(
        _isAzure ? 'The account key is required.' : 'A secret key is required.',
      );
    }
    if (problems.isNotEmpty) {
      setState(() => _error = problems.join(' '));
      return;
    }

    double? maxGb;
    final maxText = _maxGbController.text.trim();
    if (maxText.isNotEmpty) {
      maxGb = double.tryParse(maxText);
      if (maxGb == null || maxGb <= 0) {
        setState(() => _error = 'Max storage must be a positive number of GB.');
        return;
      }
    }

    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final resolvedRegion = _isLocal
          ? ''
          : (_isAzure ? 'azure' : (region.isEmpty ? 'garage' : region));
      await widget.client.createStorage(
        name: name.isEmpty
            ? (_isLocal ? 'Local Disk' : bucket)
            : name,
        type: _type,
        endpoint: endpoint,
        bucket: _isLocal ? '' : bucket,
        region: resolvedRegion,
        accessKey: _isLocal ? '' : accessKey,
        secretKey: _isLocal ? '' : secret,
        pathStyle: _pathStyle,
        maxStorageBytes: maxGb == null ? null : (maxGb * 1024 * 1024 * 1024).round(),
      );
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _saving = false;
        _error = error is MedeaServerException ? error.message : error.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add Storage Node'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              DropdownButtonFormField<String>(
                initialValue: _type,
                decoration: const InputDecoration(labelText: 'Storage type'),
                items: <DropdownMenuItem<String>>[
                  for (final entry in _typeLabels.entries)
                    DropdownMenuItem<String>(
                      value: entry.key,
                      child: Text(entry.value),
                    ),
                ],
                onChanged: _saving
                    ? null
                    : (value) {
                        if (value != null) {
                          setState(() {
                            _type = value;
                            _error = null;
                          });
                        }
                      },
              ),
              const SizedBox(height: 6),
              Text(
                _typeHints[_type] ?? '',
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              _field(
                _nameController,
                'Name',
                hint: _isLocal ? 'VM Local Disk' : 'Primary Garage',
              ),
              const SizedBox(height: 12),
              _field(
                _endpointController,
                _isLocal
                    ? 'Root folder'
                    : (_isAzure ? 'Endpoint URL' : 'S3 endpoint'),
                hint: _isLocal
                    ? '/var/lib/medea/media'
                    : (_isAzure
                        ? 'https://<account>.blob.core.windows.net'
                        : 'https://s3.example.com'),
                keyboardType: TextInputType.url,
              ),
              if (!_isLocal) ...<Widget>[
                const SizedBox(height: 12),
                _field(_bucketController, _isAzure ? 'Container' : 'Bucket'),
                if (!_isAzure) ...<Widget>[
                  const SizedBox(height: 12),
                  _field(_regionController, 'Region', hint: 'garage'),
                ],
                const SizedBox(height: 12),
                _field(
                  _accessKeyController,
                  _isAzure ? 'Storage account name' : 'Access key',
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _secretController,
                  obscureText: _obscureSecret,
                  decoration: InputDecoration(
                    labelText: _isAzure ? 'Account key (base64)' : 'Secret key',
                    suffixIcon: IconButton(
                      icon: Icon(
                        _obscureSecret
                            ? Icons.visibility_off_outlined
                            : Icons.visibility_outlined,
                      ),
                      onPressed: () =>
                          setState(() => _obscureSecret = !_obscureSecret),
                    ),
                  ),
                ),
                if (!_isAzure) ...<Widget>[
                  const SizedBox(height: 4),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Path-style addressing'),
                    subtitle: const Text('Required by most Garage setups.'),
                    value: _pathStyle,
                    onChanged: (value) => setState(() => _pathStyle = value),
                  ),
                ],
              ],
              const SizedBox(height: 8),
              _field(
                _maxGbController,
                'Max storage (GB, optional)',
                hint: 'Leave blank for unlimited',
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
              ),
              if (_error != null) ...<Widget>[
                const SizedBox(height: 12),
                Text(
                  _error!,
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.error,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          onPressed: _saving ? null : _submit,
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

  Widget _field(
    TextEditingController controller,
    String label, {
    String? hint,
    TextInputType? keyboardType,
  }) {
    return TextField(
      controller: controller,
      keyboardType: keyboardType,
      decoration: InputDecoration(labelText: label, hintText: hint),
    );
  }
}

// -----------------------------------------------------------------------------
// Create User dialog
// -----------------------------------------------------------------------------

class _CreateUserDialog extends StatefulWidget {
  const _CreateUserDialog({required this.client});

  final MedeaServerClient client;

  @override
  State<_CreateUserDialog> createState() => _CreateUserDialogState();
}

class _CreateUserDialogState extends State<_CreateUserDialog> {
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  String _role = 'user';
  bool _obscurePassword = true;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final username = _usernameController.text.trim();
    final password = _passwordController.text;
    if (username.isEmpty || password.isEmpty) {
      setState(() => _error = 'Username and password are required.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.client.createUser(
        username: username,
        password: password,
        role: _role,
      );
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _saving = false;
        _error = error is MedeaServerException ? error.message : error.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Create User'),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            TextField(
              controller: _usernameController,
              decoration: const InputDecoration(labelText: 'Username'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _passwordController,
              obscureText: _obscurePassword,
              decoration: InputDecoration(
                labelText: 'Password',
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscurePassword
                        ? Icons.visibility_off_outlined
                        : Icons.visibility_outlined,
                  ),
                  onPressed: () =>
                      setState(() => _obscurePassword = !_obscurePassword),
                ),
              ),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: _role,
              decoration: const InputDecoration(labelText: 'Role'),
              items: const <DropdownMenuItem<String>>[
                DropdownMenuItem<String>(value: 'user', child: Text('User')),
                DropdownMenuItem<String>(value: 'admin', child: Text('Admin')),
              ],
              onChanged: (value) => setState(() => _role = value ?? 'user'),
            ),
            if (_error != null) ...<Widget>[
              const SizedBox(height: 12),
              Text(
                _error!,
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          onPressed: _saving ? null : _submit,
          icon: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.person_add_alt_1_rounded),
          label: const Text('Create'),
        ),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// Per-user storage access dialog
// -----------------------------------------------------------------------------

class _UserStorageAccessDialog extends StatefulWidget {
  const _UserStorageAccessDialog({
    required this.client,
    required this.user,
    required this.storages,
  });

  final MedeaServerClient client;
  final ServerUser user;
  final List<ServerStorageNode> storages;

  @override
  State<_UserStorageAccessDialog> createState() =>
      _UserStorageAccessDialogState();
}

class _UserStorageAccessDialogState extends State<_UserStorageAccessDialog> {
  late bool _restricted;
  late final Set<String> _selected;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _restricted = widget.user.restrictStorages;
    _selected = <String>{...widget.user.storageIds};
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.client.updateUserStorageAccess(
        widget.user.id,
        restrictStorages: _restricted,
        storageIds: _selected.toList(),
      );
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _saving = false;
        _error = error is MedeaServerException ? error.message : error.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text('Storage Access \u2014 ${widget.user.username}'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                'Choose which storage nodes this user can browse and stream from.',
                style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _restricted,
                onChanged: _saving
                    ? null
                    : (value) => setState(() => _restricted = value),
                title: const Text('Restrict to selected storages'),
                subtitle: Text(
                  _restricted
                      ? 'Only the checked nodes below are allowed.'
                      : 'This user can reach every storage node.',
                ),
              ),
              const Divider(height: 20),
              if (widget.storages.isEmpty)
                Text(
                  'No storage nodes exist yet.',
                  style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
                )
              else
                for (final node in widget.storages)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    value: _selected.contains(node.id),
                    onChanged: _restricted && !_saving
                        ? (checked) => setState(() {
                              if (checked == true) {
                                _selected.add(node.id);
                              } else {
                                _selected.remove(node.id);
                              }
                            })
                        : null,
                    title: Text(node.name.isEmpty ? node.bucket : node.name),
                    subtitle: Text('${node.type} \u00b7 ${node.endpoint}'),
                  ),
              if (_error != null) ...<Widget>[
                const SizedBox(height: 12),
                Text(
                  _error!,
                  style: TextStyle(fontSize: 12, color: colors.error),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          onPressed: _saving ? null : _save,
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
}
