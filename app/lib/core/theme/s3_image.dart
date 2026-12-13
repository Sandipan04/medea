import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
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
  final http.Client _http = http.Client();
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

  /// Returns a local [File] for a presigned [url], downloading it when needed.
  ///
  /// [cacheKey] is the stable identity of the image (typically the object key),
  /// so an expiring presigned URL never forces a re-download. Falls back to
  /// `null` on network or filesystem failure, in which case the caller shows a
  /// fallback icon.
  Future<File?> resolveUrl(String url, String cacheKey) async {
    if (url.isEmpty || cacheKey.isEmpty) {
      return null;
    }

    final File file;
    try {
      file = await _fileFor(cacheKey);
    } catch (error) {
      debugPrint('S3ImageCache: cache directory unavailable: $error');
      return null;
    }

    if (await file.exists()) {
      return file;
    }

    final pending = _inflight[cacheKey];
    if (pending != null) {
      return pending;
    }

    final future = _downloadUrl(url, file);
    _inflight[cacheKey] = future;
    try {
      return await future;
    } finally {
      _inflight.remove(cacheKey);
    }
  }

  Future<File?> _downloadUrl(String url, File file) async {
    try {
      final response = await _http.get(Uri.parse(url));
      if (response.statusCode != 200 || response.bodyBytes.isEmpty) {
        debugPrint(
          'S3ImageCache: HTTP ${response.statusCode} for presigned image',
        );
        return null;
      }
      await file.writeAsBytes(response.bodyBytes, flush: true);
      return file;
    } catch (error) {
      debugPrint('S3ImageCache: failed to download presigned image: $error');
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
    this.imageUrl,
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

  /// Optional presigned HTTP(S) URL (Medea server mode). When present it takes
  /// precedence over [s3]/[objectKey] and is fetched over plain HTTP into the
  /// same disk cache, keyed by the stable [objectKey] (or the URL path).
  final String? imageUrl;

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
        oldWidget.imageUrl != widget.imageUrl ||
        !identical(oldWidget.s3, widget.s3)) {
      _load();
    }
  }

  Future<void> _load() async {
    final rawUrl = widget.imageUrl;
    final key = widget.objectKey;

    // Locally scanned items store an absolute path (or `file://` URI) in the
    // key field for a `poster.jpg` / `backdrop.jpg` found next to the video.
    // Render it straight from disk without touching the S3 cache.
    if (key != null && _isLocalFilePath(key)) {
      final path = key.startsWith('file://')
          ? Uri.tryParse(key)?.toFilePath() ?? key
          : key;
      final file = File(path);
      final exists = await file.exists();
      if (!mounted) {
        return;
      }
      setState(() {
        _file = exists ? file : null;
        _loading = false;
      });
      return;
    }

    // Some sources (e.g. an external TMDB/AniList image persisted for a Raw S3
    // or Medea Server item) store an absolute `http(s)://` URL in the key
    // field. Treat it as a direct URL rather than an S3 object key so it is
    // fetched over plain HTTP instead of being handed to the S3 client.
    final keyIsHttp = key != null && _isHttpUrl(key);
    final url = (rawUrl != null && rawUrl.isNotEmpty)
        ? rawUrl
        : (keyIsHttp ? key : null);

    final hasUrl = url != null && url.isNotEmpty;
    if (!hasUrl && (key == null || key.isEmpty)) {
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

    File? file;
    if (hasUrl) {
      file = await S3ImageCache.instance.resolveUrl(url, _cacheKeyFor(url));
    } else {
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
      file = await S3ImageCache.instance.resolve(client, key!);
    }

    if (!mounted) {
      return;
    }
    setState(() {
      _file = file;
      _loading = false;
    });
  }

  /// A stable cache key: the object key when it is a real S3 key, otherwise the
  /// URL path (without the expiring query string). External `http(s)` URLs use
  /// the path so a changed query string never causes a re-download.
  String _cacheKeyFor(String url) {
    final key = widget.objectKey;
    if (key != null && key.isNotEmpty && !_isHttpUrl(key)) {
      return key;
    }
    final uri = Uri.tryParse(url);
    return uri?.path ?? url;
  }

  static bool _isHttpUrl(String value) {
    return value.startsWith('http://') || value.startsWith('https://');
  }

  static bool _isLocalFilePath(String value) {
    return value.startsWith('/') ||
        value.startsWith('file://') ||
        RegExp(r'^[A-Za-z]:[\\/]').hasMatch(value);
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
