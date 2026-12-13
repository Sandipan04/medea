import 'dart:typed_data';

/// Object-key helpers for the uploader.
///
/// These are pure functions so they can be unit tested without any I/O and so
/// the key layout stays in one place.
///
/// v2.0.0 groups every item under a single folder so artwork, subtitles and
/// external audio travel with the media:
///
/// * Movies: `movies/<slug>/<file>.mkv`, `movies/<slug>/poster.jpg`,
///   `movies/<slug>/backdrop.jpg`, `movies/<slug>/subtitles/<lang>.srt`,
///   `movies/<slug>/audio/<track>.mka`.
/// * Series/Anime: `<series|anime>/<slug>/poster.jpg|backdrop.jpg` with
///   `season-<NN>/` subfolders holding episode files plus a nested `subtitles/`
///   and `audio/` folder.
///
/// Older flat `media/...` keys keep working because the scanner and player read
/// the key stored on each catalog item; only newly uploaded items use the
/// layout above.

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

/// Legacy season folder token, e.g. `s01`.
///
/// Kept for episode-id composition; new object keys use [seasonDir].
String seasonFolder(int season) => 's${_pad2(season)}';

/// Standard per-season folder, e.g. `season-01`.
String seasonDir(int season) => 'season-${_pad2(season)}';

/// Episode file prefix, e.g. `e02`.
String episodePrefix(int episode) => 'e${_pad2(episode)}';

/// The per-item folder root, e.g. `movies/<slug>` or `anime/<slug>`.
String itemFolder(String libraryId, String slug) => '$libraryId/$slug';

// ---------------------------------------------------------------------------
// Movies
// ---------------------------------------------------------------------------

/// Video key for a movie: `movies/<slug>/<file>`.
String movieVideoKey(String slug, String fileName) {
  return '${itemFolder('movies', slug)}/${sanitizeFileName(fileName)}';
}

/// Poster key for a movie folder: `movies/<slug>/poster.<ext>`.
String moviePosterKey(String slug, String ext) =>
    '${itemFolder('movies', slug)}/poster.${_normExt(ext)}';

/// Backdrop key for a movie folder: `movies/<slug>/backdrop.<ext>`.
String movieBackdropKey(String slug, String ext) =>
    '${itemFolder('movies', slug)}/backdrop.${_normExt(ext)}';

/// Subtitle key for a movie: `movies/<slug>/subtitles/<lang>.<ext>`.
String movieSubtitleKey(String slug, String lang, String fileName) {
  return '${itemFolder('movies', slug)}/subtitles/'
      '${_sidecarName(lang, fileName)}';
}

/// External-audio key for a movie: `movies/<slug>/audio/<track>.<ext>`.
String movieAudioKey(String slug, String track, String fileName) {
  return '${itemFolder('movies', slug)}/audio/'
      '${_sidecarName(track, fileName, defaultExt: 'mka')}';
}

// ---------------------------------------------------------------------------
// Series / Anime
// ---------------------------------------------------------------------------

/// Video key for an episode:
/// `<libraryId>/<slug>/season-<NN>/<file>`.
String episodeVideoKey(
  String libraryId,
  String slug,
  int season,
  String fileName,
) {
  return '${itemFolder(libraryId, slug)}/${seasonDir(season)}/'
      '${sanitizeFileName(fileName)}';
}

/// Poster key for a series/anime folder: `<libraryId>/<slug>/poster.<ext>`.
String seriesPosterKey(String libraryId, String slug, String ext) =>
    '${itemFolder(libraryId, slug)}/poster.${_normExt(ext)}';

/// Backdrop key for a series/anime folder: `<libraryId>/<slug>/backdrop.<ext>`.
String seriesBackdropKey(String libraryId, String slug, String ext) =>
    '${itemFolder(libraryId, slug)}/backdrop.${_normExt(ext)}';

/// Subtitle key for an episode:
/// `<libraryId>/<slug>/season-<NN>/subtitles/e<EE>_<lang>.<ext>`.
String episodeSubtitleKey(
  String libraryId,
  String slug,
  int season,
  int episode,
  String lang,
  String fileName,
) {
  return '${itemFolder(libraryId, slug)}/${seasonDir(season)}/subtitles/'
      '${_episodeSidecarName(episode, lang, fileName)}';
}

/// External-audio key for an episode:
/// `<libraryId>/<slug>/season-<NN>/audio/e<EE>_<track>.<ext>`.
String episodeAudioKey(
  String libraryId,
  String slug,
  int season,
  int episode,
  String track,
  String fileName,
) {
  return '${itemFolder(libraryId, slug)}/${seasonDir(season)}/audio/'
      '${_episodeSidecarName(episode, track, fileName, defaultExt: 'mka')}';
}

String _sidecarName(String lang, String fileName, {String defaultExt = 'srt'}) {
  final safeLang = _safeToken(lang);
  final prefix = safeLang.isEmpty ? 'und' : safeLang.toLowerCase();
  final ext = fileExtension(fileName).isEmpty
      ? defaultExt
      : fileExtension(fileName);
  return '$prefix.$ext';
}

String _episodeSidecarName(
  int episode,
  String lang,
  String fileName, {
  String defaultExt = 'srt',
}) {
  final safeLang = _safeToken(lang);
  final prefix = safeLang.isEmpty ? 'und' : safeLang.toLowerCase();
  final ext = fileExtension(fileName).isEmpty
      ? defaultExt
      : fileExtension(fileName);
  return '${episodePrefix(episode)}_$prefix.$ext';
}

String _safeToken(String value) {
  return value.trim().replaceAll(RegExp(r'[^A-Za-z0-9-]'), '');
}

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
