import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/catalog/catalog_models.dart';
import '../../core/sources/source_models.dart';
import '../../core/sources/source_registry.dart';
import '../../core/sources/storage_usage.dart';
import '../../core/sources/transfer_service.dart';
import '../../core/theme/medea_theme.dart';

/// Opens the cross-storage transfer flow.
///
/// When [preselectedItem] is provided the sheet starts in single-item mode: the
/// source is inferred from the item and only the destination and Copy/Move
/// choice remain. Otherwise the user picks a source, then one or more items.
Future<void> showTransferSheet(
  BuildContext context, {
  required SourceRuntime runtime,
  required MediaCatalog catalog,
  required SourceRegistryRepository registryRepository,
  MediaItem? preselectedItem,
  VoidCallback? onCompleted,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: MedeaColors.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(MedeaTheme.radius)),
    ),
    builder: (_) => _TransferSheet(
      runtime: runtime,
      catalog: catalog,
      registryRepository: registryRepository,
      preselectedItem: preselectedItem,
      onCompleted: onCompleted,
    ),
  );
}

class _TransferSheet extends StatefulWidget {
  const _TransferSheet({
    required this.runtime,
    required this.catalog,
    required this.registryRepository,
    this.preselectedItem,
    this.onCompleted,
  });

  final SourceRuntime runtime;
  final MediaCatalog catalog;
  final SourceRegistryRepository registryRepository;
  final MediaItem? preselectedItem;
  final VoidCallback? onCompleted;

  @override
  State<_TransferSheet> createState() => _TransferSheetState();
}

class _TransferSheetState extends State<_TransferSheet> {
  SourceRegistry _registry = SourceRegistry.empty();
  MediaSourceEntry? _source;
  MediaSourceEntry? _destination;
  final Set<String> _selectedIds = <String>{};
  TransferMode _mode = TransferMode.copy;

  TransferService? _service;
  bool _loading = true;
  bool _running = false;
  String? _error;
  TransferResult? _result;

  bool get _singleMode => widget.preselectedItem != null;

  @override
  void initState() {
    super.initState();
    unawaited(_init());
  }

  @override
  void dispose() {
    _service?.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    SourceRegistry registry;
    try {
      registry = await widget.registryRepository.load();
    } catch (_) {
      registry = widget.runtime.registry;
    }
    if (!mounted) {
      return;
    }

    final item = widget.preselectedItem;
    MediaSourceEntry? source;
    if (item != null) {
      source = registry.byId(item.sourceId ?? '');
      if (source == null) {
        // Fall back to matching by source type when sourceId is missing.
        for (final entry in registry.enabledEntries) {
          if (_kindMatchesType(entry.kind, item.sourceType)) {
            source = entry;
            break;
          }
        }
      }
    }
    final enabled = registry.enabledEntries;
    source ??= enabled.isEmpty ? null : enabled.first;

    setState(() {
      _registry = registry;
      _source = source;
      if (item != null) {
        _selectedIds.add(item.id);
      }
      _loading = false;
    });
  }

  List<MediaItem> get _sourceItems {
    final source = _source;
    if (source == null) {
      return const <MediaItem>[];
    }
    final items = widget.catalog.items
        .where((item) => item.sourceId == source.id)
        .toList(growable: false);
    items.sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    return items;
  }

  List<MediaSourceEntry> get _destinationOptions {
    final source = _source;
    return _registry.enabledEntries
        .where((entry) => source == null || entry.id != source.id)
        .toList(growable: false);
  }

  void _selectSource(MediaSourceEntry entry) {
    if (_running) {
      return;
    }
    setState(() {
      _source = entry;
      if (!_singleMode) {
        _selectedIds.clear();
      }
      if (_destination?.id == entry.id) {
        _destination = null;
      }
    });
  }

  void _toggleItem(String id) {
    if (_running) {
      return;
    }
    setState(() {
      if (_selectedIds.contains(id)) {
        if (_singleMode) {
          return;
        }
        _selectedIds.remove(id);
      } else {
        _selectedIds.add(id);
      }
    });
  }

  Future<void> _start() async {
    final source = _source;
    final destination = _destination;
    if (source == null || destination == null || _selectedIds.isEmpty) {
      return;
    }
    final selected = widget.catalog.items
        .where((item) => _selectedIds.contains(item.id))
        .toList(growable: false);

    final service = TransferService(runtime: widget.runtime);
    setState(() {
      _running = true;
      _error = null;
      _result = null;
      _service = service;
    });

    try {
      final result = await service.transfer(
        source: source,
        destination: destination,
        items: selected,
        mode: _mode,
      );
      if (!mounted) {
        return;
      }
      setState(() => _result = result);
      widget.onCompleted?.call();
    } on StorageQuotaExceededException catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
      }
    } on TransferCancelledException {
      if (mounted) {
        setState(() => _error = 'Transfer cancelled.');
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = 'Transfer failed: $error');
      }
    } finally {
      service.dispose();
      if (mounted) {
        setState(() {
          _running = false;
          _service = null;
        });
      }
    }
  }

  void _cancel() {
    _service?.cancel();
  }

  @override
  Widget build(BuildContext context) {
    final maxHeight = MediaQuery.of(context).size.height * 0.9;
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          child: _loading
              ? const SizedBox(
                  height: 160,
                  child: Center(child: CircularProgressIndicator()),
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    _buildHeader(context),
                    const SizedBox(height: 8),
                    Flexible(
                      child: SingleChildScrollView(child: _buildBody(context)),
                    ),
                    const SizedBox(height: 8),
                    _buildFooter(context),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    return Row(
      children: <Widget>[
        Icon(Icons.swap_horiz_rounded, color: MedeaTheme.accentOf(context)),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            'Transfer Media',
            style: Theme.of(context).textTheme.titleLarge,
          ),
        ),
        IconButton(
          tooltip: 'Close',
          onPressed: _running ? null : () => Navigator.of(context).maybePop(),
          icon: const Icon(Icons.close_rounded),
        ),
      ],
    );
  }

  Widget _buildBody(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (!_singleMode) ...<Widget>[
          _label(context, 'Source'),
          const SizedBox(height: 8),
          _buildSourcePicker(context),
          const SizedBox(height: 16),
        ],
        _label(context, _singleMode ? 'Item' : 'Select items'),
        const SizedBox(height: 8),
        _buildItemList(context),
        const SizedBox(height: 16),
        _label(context, 'Destination'),
        const SizedBox(height: 8),
        _buildDestinationPicker(context),
        const SizedBox(height: 16),
        _label(context, 'Mode'),
        const SizedBox(height: 8),
        SegmentedButton<TransferMode>(
          segments: const <ButtonSegment<TransferMode>>[
            ButtonSegment<TransferMode>(
              value: TransferMode.copy,
              label: Text('Copy'),
              icon: Icon(Icons.copy_rounded, size: 18),
            ),
            ButtonSegment<TransferMode>(
              value: TransferMode.move,
              label: Text('Move'),
              icon: Icon(Icons.drive_file_move_rounded, size: 18),
            ),
          ],
          selected: <TransferMode>{_mode},
          onSelectionChanged: _running
              ? null
              : (selection) => setState(() => _mode = selection.first),
        ),
        if (_error != null) ...<Widget>[
          const SizedBox(height: 16),
          _errorBox(_error!),
        ],
      ],
    );
  }

  Widget _buildSourcePicker(BuildContext context) {
    final entries = _registry.enabledEntries;
    if (entries.isEmpty) {
      return Text(
        'No storage endpoints are configured.',
        style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
      );
    }
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: <Widget>[
        for (final entry in entries)
          ChoiceChip(
            label: Text(entry.label),
            selected: _source?.id == entry.id,
            onSelected: _running ? null : (_) => _selectSource(entry),
          ),
      ],
    );
  }

  Widget _buildItemList(BuildContext context) {
    final items = _sourceItems;
    if (items.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: MedeaColors.surfaceHigh,
          borderRadius: BorderRadius.circular(MedeaTheme.radiusSmall),
          border: Border.all(color: MedeaColors.border),
        ),
        child: Text(
          'This endpoint has no media to transfer.',
          style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
      );
    }
    return Container(
      constraints: const BoxConstraints(maxHeight: 280),
      decoration: BoxDecoration(
        color: MedeaColors.surfaceHigh,
        borderRadius: BorderRadius.circular(MedeaTheme.radiusSmall),
        border: Border.all(color: MedeaColors.border),
      ),
      child: ListView.builder(
        shrinkWrap: true,
        itemCount: items.length,
        itemBuilder: (context, index) {
          final item = items[index];
          final selected = _selectedIds.contains(item.id);
          final subtitle = item.isMovie
              ? 'Movie'
              : '${_libraryLabel(item.libraryId)} · ${item.episodes.length} '
                  'episodes';
          return CheckboxListTile(
            dense: true,
            value: selected,
            onChanged: _running ? null : (_) => _toggleItem(item.id),
            title: Text(
              item.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: MedeaColors.textPrimary),
            ),
            subtitle: Text(
              subtitle,
              style: const TextStyle(
                color: MedeaColors.textSecondary,
                fontSize: 12,
              ),
            ),
            controlAffinity: ListTileControlAffinity.leading,
            activeColor: MedeaTheme.accentOf(context),
          );
        },
      ),
    );
  }

  Widget _buildDestinationPicker(BuildContext context) {
    final options = _destinationOptions;
    if (options.isEmpty) {
      return Text(
        'Add another storage endpoint to enable transfers.',
        style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
      );
    }
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: <Widget>[
        for (final entry in options)
          ChoiceChip(
            label: Text(entry.label),
            avatar: Icon(_kindIcon(entry.kind), size: 16),
            selected: _destination?.id == entry.id,
            onSelected: _running
                ? null
                : (_) => setState(() => _destination = entry),
          ),
      ],
    );
  }

  Widget _buildFooter(BuildContext context) {
    if (_result != null) {
      final result = _result!;
      return Row(
        children: <Widget>[
          const Icon(Icons.check_circle_rounded, color: MedeaColors.success),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Transferred ${result.itemCount} item(s), '
              '${formatStorageBytes(result.bytesTransferred)}.',
              style: const TextStyle(color: MedeaColors.textPrimary),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).maybePop(),
            child: const Text('Done'),
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (_running && _service != null)
          ValueListenableBuilder<TransferProgress>(
            valueListenable: _service!.progress,
            builder: (context, progress, _) => _buildProgress(context, progress),
          ),
        const SizedBox(height: 8),
        Row(
          children: <Widget>[
            if (_running)
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _cancel,
                  icon: const Icon(Icons.cancel_rounded),
                  label: const Text('Cancel'),
                ),
              )
            else
              Expanded(
                child: FilledButton.icon(
                  onPressed: _canStart ? _start : null,
                  icon: const Icon(Icons.playlist_add_check_rounded),
                  label: Text(
                    _mode == TransferMode.move ? 'Move media' : 'Copy media',
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }

  bool get _canStart =>
      !_running &&
      _source != null &&
      _destination != null &&
      _destination!.id != _source!.id &&
      _selectedIds.isNotEmpty;

  Widget _buildProgress(BuildContext context, TransferProgress progress) {
    final text = progress.text;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: LinearProgressIndicator(
            value: progress.fraction,
            minHeight: 8,
            backgroundColor: MedeaColors.border,
            valueColor: AlwaysStoppedAnimation<Color>(
              MedeaTheme.accentOf(context),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                progress.currentFile.isEmpty
                    ? 'Preparing…'
                    : _basename(progress.currentFile),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: MedeaColors.textSecondary,
                  fontSize: 12,
                ),
              ),
            ),
            Text(
              '${text.files} · ${text.bytes}',
              style: const TextStyle(
                color: MedeaColors.textSecondary,
                fontSize: 12,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _label(BuildContext context, String text) {
    return Text(
      text.toUpperCase(),
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.6,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    );
  }

  Widget _errorBox(String message) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: MedeaColors.accent.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(MedeaTheme.radiusSmall),
        border: Border.all(color: MedeaColors.accent.withValues(alpha: 0.4)),
      ),
      child: Text(
        message,
        style: const TextStyle(color: MedeaColors.textPrimary, fontSize: 13),
      ),
    );
  }
}

bool _kindMatchesType(SourceKind kind, MediaSourceType type) => switch (kind) {
  SourceKind.local => type == MediaSourceType.local,
  SourceKind.rawS3 => type == MediaSourceType.rawS3,
  SourceKind.medeaServer => type == MediaSourceType.medeaServer,
};

IconData _kindIcon(SourceKind kind) => switch (kind) {
  SourceKind.local => Icons.folder_outlined,
  SourceKind.rawS3 => Icons.cloud_outlined,
  SourceKind.medeaServer => Icons.dns_outlined,
};

String _libraryLabel(String libraryId) => switch (libraryId) {
  'movies' => 'Movie',
  'series' => 'Series',
  'anime' => 'Anime',
  _ => 'Item',
};

String _basename(String path) {
  final normalized = path.replaceAll('\\', '/');
  final segments = normalized.split('/').where((s) => s.isNotEmpty).toList();
  return segments.isEmpty ? normalized : segments.last;
}
