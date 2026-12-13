import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/catalog/catalog_models.dart';
import '../../core/sources/source_models.dart';
import '../../core/sources/source_registry.dart';
import '../../core/sources/storage_usage.dart';
import '../../core/theme/medea_theme.dart';
import 'transfer_sheet.dart';

const int _bytesPerGb = 1024 * 1024 * 1024;

/// Full-screen per-endpoint storage overview with quota management and
/// cross-storage transfers.
///
/// Reachable from Settings → Storage & Transfers. Each connected endpoint is
/// shown as a card with a usage bar, item counts, online status, a "Set Limit"
/// action and a shortcut into the transfer flow.
class StorageScreen extends StatefulWidget {
  const StorageScreen({
    super.key,
    required this.runtime,
    required this.catalog,
    required this.registry,
    required this.registryRepository,
    this.onRegistryChanged,
  });

  final SourceRuntime runtime;
  final MediaCatalog catalog;
  final SourceRegistry registry;
  final SourceRegistryRepository registryRepository;

  /// Invoked after a quota or transfer changes the registry/catalog so the host
  /// shell can refresh.
  final VoidCallback? onRegistryChanged;

  @override
  State<StorageScreen> createState() => _StorageScreenState();
}

class _StorageScreenState extends State<StorageScreen> {
  late StorageUsageService _service;
  late SourceRegistry _registry;
  List<StorageUsage> _usages = <StorageUsage>[];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _registry = widget.registry;
    _service = StorageUsageService(runtime: widget.runtime);
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final usages = <StorageUsage>[];
    for (final entry in _registry.enabledEntries) {
      try {
        usages.add(await _service.usageFor(entry, widget.catalog));
      } catch (error) {
        debugPrint('StorageScreen: usage for "${entry.id}" failed: $error');
        usages.add(
          StorageUsage(
            sourceId: entry.id,
            label: entry.label,
            kind: entry.kind,
            usedBytes: 0,
            maxStorageBytes: entry.maxStorageBytes,
            online: false,
            detail: entry.subtitle,
          ),
        );
      }
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _usages = usages;
      _loading = false;
    });
  }

  Future<void> _setLimit(StorageUsage usage) async {
    final entry = _registry.byId(usage.sourceId);
    if (entry == null) {
      return;
    }
    final choice = await _promptLimit(context, usage);
    if (choice == null || choice.cancelled) {
      return;
    }
    final updated = _registry.withEntry(_withLimit(entry, choice.bytes));
    await widget.registryRepository.save(updated);
    if (!mounted) {
      return;
    }
    setState(() => _registry = updated);
    widget.onRegistryChanged?.call();
    await _load();
  }

  Future<void> _openTransfer() async {
    await showTransferSheet(
      context,
      runtime: widget.runtime,
      catalog: widget.catalog,
      registryRepository: widget.registryRepository,
      onCompleted: () {
        widget.onRegistryChanged?.call();
        unawaited(_load());
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Storage & Transfers'),
        actions: <Widget>[
          IconButton(
            tooltip: 'Refresh',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _openTransfer,
        icon: const Icon(Icons.swap_horiz_rounded),
        label: const Text('Transfer Media…'),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: _loading && _usages.isEmpty
                ? const Center(child: CircularProgressIndicator())
                : RefreshIndicator(
                    onRefresh: _load,
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(20, 20, 20, 100),
                      children: <Widget>[
                        _buildIntro(context),
                        const SizedBox(height: 16),
                        if (_usages.isEmpty)
                          _buildEmpty(context)
                        else
                          for (final usage in _usages) ...<Widget>[
                            _StorageCard(
                              usage: usage,
                              onSetLimit: () => _setLimit(usage),
                              onTransfer: _openTransfer,
                            ),
                            const SizedBox(height: 14),
                          ],
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  Widget _buildIntro(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          'Storage',
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        const SizedBox(height: 4),
        Text(
          'Monitor each endpoint, set quotas, and move media between them.',
          style: TextStyle(
            fontSize: 13,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  Widget _buildEmpty(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: MedeaColors.surface,
        borderRadius: BorderRadius.circular(MedeaTheme.radius),
        border: Border.all(color: MedeaColors.border),
      ),
      child: Text(
        'No storage endpoints are configured yet. Add a server, S3 bucket, or '
        'local folder in Settings to get started.',
        style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
      ),
    );
  }
}

MediaSourceEntry _withLimit(MediaSourceEntry entry, int? bytes) => switch (entry) {
  MedeaServerSource() => entry.copyWith(maxStorageBytes: bytes),
  RawS3Source() => entry.copyWith(maxStorageBytes: bytes),
  LocalFolderSource() => entry.copyWith(maxStorageBytes: bytes),
  _ => entry,
};

// -----------------------------------------------------------------------------
// Limit dialog
// -----------------------------------------------------------------------------

class _LimitChoice {
  const _LimitChoice({this.cancelled = false, this.bytes});

  final bool cancelled;
  final int? bytes;
}

Future<_LimitChoice?> _promptLimit(
  BuildContext context,
  StorageUsage usage,
) async {
  final controller = TextEditingController(
    text: usage.maxStorageBytes == null
        ? ''
        : (usage.maxStorageBytes! / _bytesPerGb).toStringAsFixed(
            (usage.maxStorageBytes! / _bytesPerGb) % 1 == 0 ? 0 : 2,
          ),
  );

  final choice = await showDialog<_LimitChoice>(
    context: context,
    builder: (context) {
      String? error;
      return StatefulBuilder(
        builder: (context, setState) {
          void submit({required bool unlimited}) {
            if (unlimited) {
              Navigator.of(context).pop(const _LimitChoice(bytes: null));
              return;
            }
            final text = controller.text.trim();
            final gb = double.tryParse(text);
            if (gb == null || gb <= 0) {
              setState(() => error = 'Enter a positive number of gigabytes.');
              return;
            }
            final bytes = (gb * _bytesPerGb).round();
            Navigator.of(context).pop(_LimitChoice(bytes: bytes));
          }

          return AlertDialog(
            title: Text('Storage limit · ${usage.label}'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  'Used ${formatStorageBytes(usage.usedBytes)}. Leave empty '
                  'and choose Unlimited to remove the cap.',
                  style: const TextStyle(color: MedeaColors.textSecondary),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: controller,
                  autofocus: true,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: InputDecoration(
                    labelText: 'Limit (GB)',
                    suffixText: 'GB',
                    errorText: error,
                  ),
                ),
              ],
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => submit(unlimited: true),
                child: const Text('Unlimited'),
              ),
              TextButton(
                onPressed: () =>
                    Navigator.of(context).pop(const _LimitChoice(cancelled: true)),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => submit(unlimited: false),
                child: const Text('Save'),
              ),
            ],
          );
        },
      );
    },
  );
  controller.dispose();
  return choice;
}

// -----------------------------------------------------------------------------
// Card
// -----------------------------------------------------------------------------

class _StorageCard extends StatelessWidget {
  const _StorageCard({
    required this.usage,
    required this.onSetLimit,
    required this.onTransfer,
  });

  final StorageUsage usage;
  final VoidCallback onSetLimit;
  final VoidCallback onTransfer;

  @override
  Widget build(BuildContext context) {
    final fraction = usage.fraction;
    final barColor = _barColor(context, fraction);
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
          _buildHeader(context),
          const SizedBox(height: 14),
          _buildUsageBar(context, fraction, barColor),
          const SizedBox(height: 14),
          _buildCounts(context),
          const SizedBox(height: 14),
          _buildActions(context),
        ],
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    return Row(
      children: <Widget>[
        Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: MedeaColors.surfaceHigh,
            borderRadius: BorderRadius.circular(MedeaTheme.radiusSmall),
            border: Border.all(color: MedeaColors.border),
          ),
          child: Icon(_kindIcon(usage.kind), color: MedeaColors.textPrimary),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                usage.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              if (usage.detail != null && usage.detail!.isNotEmpty)
                Text(
                  usage.detail!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    color: MedeaColors.textSecondary,
                  ),
                ),
            ],
          ),
        ),
        _StatusBadge(online: usage.online),
      ],
    );
  }

  Widget _buildUsageBar(BuildContext context, double? fraction, Color color) {
    final max = usage.maxStorageBytes;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            Text(
              formatStorageBytes(usage.usedBytes),
              style: const TextStyle(
                fontWeight: FontWeight.w600,
                color: MedeaColors.textPrimary,
              ),
            ),
            Text(
              max == null
                  ? ' used'
                  : ' of ${formatStorageBytes(max)}',
              style: const TextStyle(
                color: MedeaColors.textSecondary,
                fontSize: 12,
              ),
            ),
            const Spacer(),
            if (fraction != null)
              Text(
                '${(fraction * 100).toStringAsFixed(0)}%',
                style: TextStyle(
                  color: color,
                  fontWeight: FontWeight.w600,
                  fontSize: 12,
                ),
              )
            else
              const Text(
                'Unlimited',
                style: TextStyle(
                  color: MedeaColors.textSecondary,
                  fontSize: 12,
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: LinearProgressIndicator(
            value: fraction ?? 0,
            minHeight: 8,
            backgroundColor: MedeaColors.border,
            valueColor: AlwaysStoppedAnimation<Color>(
              fraction == null ? MedeaColors.success : color,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildCounts(BuildContext context) {
    final entries = <(String, int)>[
      ('Movies', usage.movies),
      ('Series', usage.series),
      ('Anime', usage.anime),
      ('Episodes', usage.episodes),
    ];
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: <Widget>[
        for (final entry in entries)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: MedeaColors.surfaceHigh,
              borderRadius: BorderRadius.circular(MedeaTheme.radiusSmall),
              border: Border.all(color: MedeaColors.border),
            ),
            child: RichText(
              text: TextSpan(
                style: const TextStyle(fontSize: 12),
                children: <TextSpan>[
                  TextSpan(
                    text: '${entry.$2} ',
                    style: const TextStyle(
                      color: MedeaColors.textPrimary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  TextSpan(
                    text: entry.$1,
                    style: const TextStyle(color: MedeaColors.textSecondary),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildActions(BuildContext context) {
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: <Widget>[
        OutlinedButton.icon(
          onPressed: onSetLimit,
          icon: const Icon(Icons.tune_rounded, size: 18),
          label: const Text('Set Limit'),
          style: OutlinedButton.styleFrom(
            foregroundColor: MedeaColors.textPrimary,
            side: const BorderSide(color: MedeaColors.border),
          ),
        ),
        OutlinedButton.icon(
          onPressed: onTransfer,
          icon: const Icon(Icons.swap_horiz_rounded, size: 18),
          label: const Text('Transfer Media…'),
          style: OutlinedButton.styleFrom(
            foregroundColor: MedeaColors.textPrimary,
            side: const BorderSide(color: MedeaColors.border),
          ),
        ),
      ],
    );
  }

  Color _barColor(BuildContext context, double? fraction) {
    if (fraction == null) {
      return MedeaColors.success;
    }
    if (fraction > 0.95) {
      return const Color(0xFFDC143C); // crimson
    }
    if (fraction > 0.8) {
      return const Color(0xFFFFB020); // amber
    }
    return MedeaTheme.accentOf(context);
  }
}

class _StatusBadge extends StatelessWidget {
  const _StatusBadge({required this.online});

  final bool online;

  @override
  Widget build(BuildContext context) {
    final color = online ? MedeaColors.success : const Color(0xFFDC143C);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(
            online ? 'Online' : 'Offline',
            style: TextStyle(
              color: color,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

IconData _kindIcon(SourceKind kind) => switch (kind) {
  SourceKind.local => Icons.folder_outlined,
  SourceKind.rawS3 => Icons.cloud_outlined,
  SourceKind.medeaServer => Icons.dns_outlined,
};
