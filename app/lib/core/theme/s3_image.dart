import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../s3/s3_client.dart';
import 'medea_theme.dart';

/// Disk-backed image loader for private Garage assets.
///
/// Each object key is downloaded at most once and stored under
/// `<appSupportDir>/medea/image_cache/<sha256(key)>`. Because the file is cached
/// by key (not by presigned URL), an expiring presigned URL never forces a
/// re-download. Concurrent requests for the same key share one in-flight
/// download.
class S3ImageCache {
  S3ImageCache._();

  /// Process-wide cache instance.
  static final S3ImageCache instance = S3ImageCache._();

  final Map<String, Future<File?>> _inflight = <String, Future<File?>>{};
  Directory? _directory;

  /// Returns a local [File] for [objectKey], downloading it when needed.
  ///
  /// Returns `null` when the object is missing or the cache is unavailable
  /// (e.g. no app-support directory in a unit-test environment).
  Future<File?> resolve(S3Client s3, String objectKey) async {
    if (objectKey.isEmpty) {
      return null;
    }

    final File file;
    try {
      file = await _fileFor(objectKey);
    } catch (error) {
      debugPrint('S3ImageCache: cache directory unavailable: $error');
      return null;
    }

    if (await file.exists()) {
      return file;
    }

    final pending = _inflight[objectKey];
    if (pending != null) {
      return pending;
    }

    final future = _download(s3, objectKey, file);
    _inflight[objectKey] = future;
    try {
      return await future;
    } finally {
      _inflight.remove(objectKey);
    }
  }

  Future<File> _fileFor(String objectKey) async {
    final directory = await _cacheDirectory();
    final name = sha256.convert(utf8.encode(objectKey)).toString();
    return File('${directory.path}/$name');
  }

  Future<Directory> _cacheDirectory() async {
    final cached = _directory;
    if (cached != null) {
      return cached;
    }
    final base = await getApplicationSupportDirectory();
    final directory = Directory('${base.path}/medea/image_cache');
    await directory.create(recursive: true);
    _directory = directory;
    return directory;
  }

  Future<File?> _download(S3Client s3, String objectKey, File file) async {
    try {
      final bytes = await s3.getObject(objectKey);
      if (bytes == null || bytes.isEmpty) {
        return null;
      }
      await file.writeAsBytes(bytes, flush: true);
      return file;
    } catch (error) {
      debugPrint('S3ImageCache: failed to download "$objectKey": $error');
      return null;
    }
  }
}

/// A poster/backdrop image resolved from a private Garage bucket and cached on
/// disk.
///
/// Renders `Image.file` with a bounded decode size ([cacheWidth]) and a dark
/// shimmer placeholder while loading, falling back to an icon when the object
/// is missing or null.
class S3Image extends StatefulWidget {
  const S3Image({
    super.key,
    required this.s3,
    required this.objectKey,
    this.cacheWidth,
    this.fit = BoxFit.cover,
    this.width,
    this.height,
    this.borderRadius,
    this.fallbackIcon = Icons.image_outlined,
    this.semanticLabel,
  });

  /// S3 client used to download missing objects. May be `null` for local-only
  /// items with no poster source, in which case the fallback icon is shown.
  final S3Client? s3;

  /// Bucket key such as `assets/posters/<id>.jpg`. `null` renders the fallback.
  final String? objectKey;

  /// Pixel width passed to the decoder to keep memory low.
  final int? cacheWidth;

  /// How the image fits its box.
  final BoxFit fit;

  final double? width;
  final double? height;

  /// Optional rounding applied to the rendered box.
  final BorderRadius? borderRadius;

  /// Icon shown when the image is missing.
  final IconData fallbackIcon;

  final String? semanticLabel;

  @override
  State<S3Image> createState() => _S3ImageState();
}

class _S3ImageState extends State<S3Image> {
  File? _file;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant S3Image oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.objectKey != widget.objectKey ||
        !identical(oldWidget.s3, widget.s3)) {
      _load();
    }
  }

  Future<void> _load() async {
    final key = widget.objectKey;
    if (key == null || key.isEmpty) {
      if (mounted) {
        setState(() {
          _file = null;
          _loading = false;
        });
      }
      return;
    }

    if (mounted) {
      setState(() => _loading = true);
    }
    final client = widget.s3;
    if (client == null) {
      if (mounted) {
        setState(() {
          _file = null;
          _loading = false;
        });
      }
      return;
    }
    final file = await S3ImageCache.instance.resolve(client, key);
    if (!mounted) {
      return;
    }
    setState(() {
      _file = file;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final Widget content;
    if (_loading) {
      content = const _ShimmerPlaceholder();
    } else {
      final file = _file;
      if (file == null) {
        content = _Fallback(icon: widget.fallbackIcon);
      } else {
        content = Image.file(
          file,
          width: widget.width,
          height: widget.height,
          fit: widget.fit,
          cacheWidth: widget.cacheWidth,
          gaplessPlayback: true,
          semanticLabel: widget.semanticLabel,
          errorBuilder: (_, _, _) => _Fallback(icon: widget.fallbackIcon),
        );
      }
    }

    Widget result = content;
    if (widget.width != null || widget.height != null) {
      result = SizedBox(width: widget.width, height: widget.height, child: result);
    }
    final radius = widget.borderRadius;
    if (radius != null) {
      result = ClipRRect(borderRadius: radius, child: result);
    }
    return result;
  }
}

/// Dark, animated shimmer used while an image is being fetched.
class _ShimmerPlaceholder extends StatefulWidget {
  const _ShimmerPlaceholder();

  @override
  State<_ShimmerPlaceholder> createState() => _ShimmerPlaceholderState();
}

class _ShimmerPlaceholderState extends State<_ShimmerPlaceholder>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1300),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final position = -1.0 + _controller.value * 2.0;
        return DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment(position - 1, 0),
              end: Alignment(position + 1, 0),
              colors: const <Color>[
                MedeaColors.surface,
                MedeaColors.surfaceHigh,
                MedeaColors.surface,
              ],
              stops: const <double>[0.25, 0.5, 0.75],
            ),
          ),
        );
      },
    );
  }
}

/// Neutral icon shown when an image is missing.
class _Fallback extends StatelessWidget {
  const _Fallback({required this.icon});

  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: MedeaColors.surface,
      child: Center(
        child: Icon(icon, color: MedeaColors.textSecondary, size: 28),
      ),
    );
  }
}
