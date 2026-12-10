import 'dart:typed_data';

/// Object-key helpers for the uploader.
///
/// These are pure functions so they can be unit tested without any I/O and so
/// the key layout stays in one place.

/// Lowercases [input] and joins word runs with single dashes.
String slugify(String input) {
  final lower = input.toLowerCase().trim();
  final replaced = lower.replaceAll(RegExp(r'[^a-z0-9]+'), '-');
  return replaced.replaceAll(RegExp(r'^-+|-+$'), '');
}

/// A short, monotonically increasing suffix derived from the clock in base 36.
String timestampSuffix([DateTime? now]) {
  final millis = (now ?? DateTime.now()).millisecondsSinceEpoch;
  return millis.toRadixString(36);
}

/// Generates a deterministic-safe item id: `slug-<suffix>`.
String generateItemId(String title, {DateTime? now}) {
  final slug = slugify(title);
  final safeSlug = slug.isEmpty ? 'item' : slug;
  return '$safeSlug-${timestampSuffix(now)}';
}

/// Strips path components and unsafe characters from a file name.
String sanitizeFileName(String name) {
  final base = name.replaceAll('\\', '/').split('/').last.trim();
  final cleaned = base.replaceAll(RegExp(r'\s+'), '_');
  final safe = cleaned.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '');
  return safe.isEmpty ? 'file' : safe;
}

/// Returns the lowercased, dot-less extension of [fileName], or `''`.
String fileExtension(String fileName) {
  final base = fileName.replaceAll('\\', '/').split('/').last;
  final dot = base.lastIndexOf('.');
  if (dot <= 0 || dot == base.length - 1) {
    return '';
  }
  return base.substring(dot + 1).toLowerCase();
}

String _pad2(int value) => value.toString().padLeft(2, '0');

/// Season folder, e.g. `s01`.
String seasonFolder(int season) => 's${_pad2(season)}';

/// Episode file prefix, e.g. `e02`.
String episodePrefix(int episode) => 'e${_pad2(episode)}';

/// Video key for a movie: `media/movies/<id>/<file>`.
String movieVideoKey(String id, String fileName) {
  return 'media/movies/$id/${sanitizeFileName(fileName)}';
}

/// Video key for an episode:
/// `media/series/<seriesId>/s<XX>/e<YY>_<file>`.
String episodeVideoKey(
  String seriesId,
  int season,
  int episode,
  String fileName,
) {
  final prefix = episodePrefix(episode);
  return 'media/series/$seriesId/${seasonFolder(season)}/'
      '${prefix}_${sanitizeFileName(fileName)}';
}

/// Subtitle key for a movie: `media/movies/<id>/subs/<lang>_<file>`.
String movieSubtitleKey(String id, String lang, String fileName) {
  return 'media/movies/$id/subs/${_subtitleName(lang, fileName)}';
}

/// Subtitle key for an episode:
/// `media/series/<seriesId>/s<XX>/subs/<lang>_<file>`.
String episodeSubtitleKey(
  String seriesId,
  int season,
  String lang,
  String fileName,
) {
  return 'media/series/$seriesId/${seasonFolder(season)}/subs/'
      '${_subtitleName(lang, fileName)}';
}

String _subtitleName(String lang, String fileName) {
  final safeLang = lang.trim().replaceAll(RegExp(r'[^A-Za-z0-9-]'), '');
  final prefix = safeLang.isEmpty ? 'und' : safeLang.toLowerCase();
  return '${prefix}_${sanitizeFileName(fileName)}';
}

/// Poster key: `assets/posters/<id>.<ext>`.
String posterKey(String id, String ext) =>
    'assets/posters/$id.${_normExt(ext)}';

/// Backdrop key: `assets/backdrops/<id>.<ext>`.
String backdropKey(String id, String ext) =>
    'assets/backdrops/$id.${_normExt(ext)}';

String _normExt(String ext) {
  final value = ext.toLowerCase().replaceAll('.', '');
  return value.isEmpty ? 'jpg' : value;
}

/// Infers a normalized image extension from magic bytes, falling back to the
/// URL path and finally `jpg`.
String inferImageExtension(Uri url, Uint8List bytes) {
  if (bytes.length >= 3 &&
      bytes[0] == 0xFF &&
      bytes[1] == 0xD8 &&
      bytes[2] == 0xFF) {
    return 'jpg';
  }
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47) {
    return 'png';
  }
  if (bytes.length >= 12 &&
      bytes[0] == 0x52 && // R
      bytes[1] == 0x49 && // I
      bytes[2] == 0x46 && // F
      bytes[3] == 0x46 && // F
      bytes[8] == 0x57 && // W
      bytes[9] == 0x45 && // E
      bytes[10] == 0x42 && // B
      bytes[11] == 0x50) {
    return 'webp';
  }
  final fromPath = _extFromPath(url.path);
  return fromPath.isEmpty ? 'jpg' : fromPath;
}

String _extFromPath(String path) {
  final ext = fileExtension(path);
  return switch (ext) {
    'jpg' || 'jpeg' => 'jpg',
    'png' => 'png',
    'webp' => 'webp',
    _ => '',
  };
}

/// Content type for an image extension.
String imageContentType(String ext) {
  return switch (ext) {
    'png' => 'image/png',
    'webp' => 'image/webp',
    _ => 'image/jpeg',
  };
}
