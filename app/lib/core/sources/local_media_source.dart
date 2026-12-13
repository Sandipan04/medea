import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../catalog/catalog_models.dart';
import 'source_models.dart';

/// Extensions treated as playable video files.
const Set<String> _videoExtensions = <String>{
  'mkv',
  'mp4',
  'webm',
  'avi',
  'mov',
};

/// Extensions treated as sidecar subtitle files.
const Set<String> _subtitleExtensions = <String>{'srt', 'ass', 'ssa', 'vtt'};

/// Extensions treated as external audio tracks.
const Set<String> _audioExtensions = <String>{
  'mka',
  'm4a',
  'aac',
  'flac',
  'opus',
  'ac3',
  'eac3',
  'dts',
  'mp3',
  'ogg',
};

/// Extensions treated as folder artwork (`poster.*` / `backdrop.*`).
const Set<String> _imageExtensions = <String>{'jpg', 'jpeg', 'png', 'webp'};

/// Tokens stripped from a raw file stem when deriving a display title
/// (release/quality/codec noise).
const Set<String> _noiseTokens = <String>{
  '2160p',
  '1440p',
  '1080p',
  '720p',
  '480p',
  '4k',
  'uhd',
  'hd',
  'sd',
  'bluray',
  'blu-ray',
  'bdrip',
  'brrip',
  'bdremux',
  'webrip',
  'web-dl',
  'webdl',
  'web',
  'hdtv',
  'dvdrip',
  'dvd',
  'x264',
  'x265',
  'h264',
  'h265',
  'hevc',
  'avc',
  'xvid',
  'divx',
  'aac',
  'ac3',
  'eac3',
  'dts',
  'ddp',
  'dd5',
  'dd',
  'atmos',
  '10bit',
  '8bit',
  'hdr',
  'hdr10',
  'dv',
  'remux',
  'proper',
  'repack',
  'extended',
  'unrated',
  'limited',
  'internal',
  'dubbed',
  'subbed',
  'multi',
  'dual',
  'audio',
};

/// Suffix language → canonical 2-letter code.
const Map<String, String> _languageCode = <String, String>{
  'en': 'en',
  'eng': 'en',
  'hi': 'hi',
  'hin': 'hi',
  'ja': 'ja',
  'jpn': 'ja',
  'es': 'es',
  'spa': 'es',
  'fr': 'fr',
  'fre': 'fr',
  'fra': 'fr',
  'de': 'de',
  'ger': 'de',
  'deu': 'de',
  'it': 'it',
  'ita': 'it',
  'ko': 'ko',
  'kor': 'ko',
  'zh': 'zh',
  'chi': 'zh',
  'zho': 'zh',
  'pt': 'pt',
  'por': 'pt',
  'ru': 'ru',
  'rus': 'ru',
  'ar': 'ar',
  'ara': 'ar',
  'bn': 'bn',
  'ben': 'bn',
  'ta': 'ta',
  'tam': 'ta',
  'te': 'te',
  'tel': 'te',
  'ml': 'ml',
  'mal': 'ml',
  'th': 'th',
  'tha': 'th',
  'tr': 'tr',
  'tur': 'tr',
  'nl': 'nl',
  'dut': 'nl',
  'nld': 'nl',
  'pl': 'pl',
  'pol': 'pl',
  'sv': 'sv',
  'swe': 'sv',
};

/// Canonical 2-letter language code → display label.
const Map<String, String> _languageLabel = <String, String>{
  'en': 'English',
  'hi': 'Hindi',
  'ja': 'Japanese',
  'es': 'Spanish',
  'fr': 'French',
  'de': 'German',
  'it': 'Italian',
  'ko': 'Korean',
  'zh': 'Chinese',
  'pt': 'Portuguese',
  'ru': 'Russian',
  'ar': 'Arabic',
  'bn': 'Bengali',
  'ta': 'Tamil',
  'te': 'Telugu',
  'ml': 'Malayalam',
  'th': 'Thai',
  'tr': 'Turkish',
  'nl': 'Dutch',
  'pl': 'Polish',
  'sv': 'Swedish',
};

/// A season/episode pair parsed from a file stem, plus the match span so the
/// show title (before) and episode title (after) can be split out.
class EpisodeRef {
  const EpisodeRef({
    required this.season,
    required this.episode,
    required this.matchStart,
    required this.matchEnd,
  });

  final int season;
  final int episode;
  final int matchStart;
  final int matchEnd;
}

/// Scans configured local folders for video files and turns them into
/// [MediaItem]s that can play directly from disk (`file://`), with no S3 client.
///
/// The scanner is split into cheap, pure helpers ([parseEpisodeInfo],
/// [cleanMediaTitle]) so filename parsing is unit-testable without touching the
/// filesystem.
class LocalMediaSource {
  const LocalMediaSource({required this.config, this.sourceId});

  final LocalSourceConfig config;

  /// Registry source id tagged onto every scanned item so playback, progress and
  /// metadata overrides route to the exact folder source it came from.
  final String? sourceId;

  // ---------------------------------------------------------------------------
  // Scanning
  // ---------------------------------------------------------------------------

  /// Recursively scans the configured folders and returns a mixed list of local
  /// movies and grouped series (sorted by title).
  ///
  /// [overrides] maps item id to a stored metadata override; when present the
  /// editable fields of the override are merged onto the scanned item while the
  /// on-disk locations and episodes stay anchored to the real files.
  Future<List<MediaItem>> scan({
    Map<String, MediaItem> overrides = const <String, MediaItem>{},
  }) async {
    final videos = <_VideoFile>[];
    final subtitlesByDir = <String, List<_SubFile>>{};
    final audioByDir = <String, List<_SubFile>>{};
    final artworkByDir = <String, _Artwork>{};
    final seenPaths = <String>{};

    for (final rawDirectory in config.directories) {
      final directoryPath = rawDirectory.trim();
      if (directoryPath.isEmpty) {
        continue;
      }

      final List<FileSystemEntity> entities;
      try {
        entities = await Directory(directoryPath)
            .list(recursive: true, followLinks: false)
            .toList();
      } on FileSystemException {
        // Missing or unreadable folder: skip it and keep scanning the rest.
        continue;
      }

      for (final entity in entities) {
        if (entity is! File) {
          continue;
        }
        final path = _normalize(entity.path);
        final extension = _extension(path);
        if (_videoExtensions.contains(extension)) {
          final FileStat stat;
          try {
            stat = await entity.stat();
          } on FileSystemException {
            continue;
          }
          if (!seenPaths.add(path)) {
            continue;
          }
          videos.add(
            _VideoFile(
              path: path,
              name: _basename(path),
              stem: _stem(path),
              dir: _dirname(path),
              ext: extension,
              size: stat.size,
              modified: stat.modified,
            ),
          );
        } else if (_subtitleExtensions.contains(extension)) {
          final sub = _SubFile(
            path: path,
            name: _basename(path),
            stem: _stem(path),
            dir: _dirname(path),
            ext: extension,
          );
          subtitlesByDir.putIfAbsent(sub.dir, () => <_SubFile>[]).add(sub);
        } else if (_audioExtensions.contains(extension)) {
          final audio = _SubFile(
            path: path,
            name: _basename(path),
            stem: _stem(path),
            dir: _dirname(path),
            ext: extension,
          );
          audioByDir.putIfAbsent(audio.dir, () => <_SubFile>[]).add(audio);
        } else if (_imageExtensions.contains(extension)) {
          final lowerStem = _stem(path).toLowerCase();
          if (lowerStem == 'poster' || lowerStem == 'backdrop') {
            final art = artworkByDir.putIfAbsent(
              _dirname(path),
              () => _Artwork(),
            );
            if (lowerStem == 'poster') {
              art.posterPath ??= path;
            } else {
              art.backdropPath ??= path;
            }
          }
        }
      }
    }

    final videoCountByDir = <String, int>{};
    for (final video in videos) {
      videoCountByDir[video.dir] = (videoCountByDir[video.dir] ?? 0) + 1;
    }

    final movies = <MediaItem>[];
    final groups = <String, _SeriesGroup>{};

    for (final video in videos) {
      final ref = parseEpisodeInfo(video.stem);
      final count = videoCountByDir[video.dir] ?? 1;
      final artwork = _artworkFor(video, artworkByDir);
      final subtitles = <SubtitleTrack>[
        for (final match in _matchSidecar(
          video,
          ref,
          _sidecarCandidates(
            subtitlesByDir,
            video.dir,
            'subtitles',
            legacySubs: true,
          ),
          count,
        ))
          SubtitleTrack(
            id: 'local_sub_${_hash(match.file.path)}',
            lang: match.lang,
            label: match.label,
            format: match.file.ext,
            storageKey: '',
            localPath: match.file.path,
          ),
      ];
      final audioTracks = <AudioTrack>[
        for (final match in _matchSidecar(
          video,
          ref,
          _sidecarCandidates(audioByDir, video.dir, 'audio'),
          count,
        ))
          AudioTrack(
            id: 'local_audio_${_hash(match.file.path)}',
            lang: match.lang,
            label: match.label,
            format: match.file.ext,
            storageKey: '',
            localPath: match.file.path,
          ),
      ];

      if (ref == null) {
        movies.add(_movieFrom(video, subtitles, audioTracks, artwork));
        continue;
      }

      final title = _seriesTitle(video, ref);
      final key = title.toLowerCase();
      final group = groups.putIfAbsent(
        key,
        () => _SeriesGroup(title: title),
      );
      group.episodes.add(
        _EpisodeVideo(
          video: video,
          ref: ref,
          subtitles: subtitles,
          audioTracks: audioTracks,
        ),
      );
      group.artwork ??= artwork;
    }

    final items = <MediaItem>[
      ...movies,
      for (final group in groups.values) _seriesFrom(group),
    ];
    final merged = <MediaItem>[
      for (final item in items) _applyOverride(item, overrides[item.id]),
    ];
    merged.sort(
      (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
    );
    return merged;
  }

  /// Overlays the editable fields of [override] onto [base], preserving every
  /// file-system field (paths, episodes, source id) from the real scan.
  MediaItem _applyOverride(MediaItem base, MediaItem? override) {
    if (override == null) {
      return base;
    }
    final posterOverridden =
        override.posterKey != null || override.posterUrl != null;
    final backdropOverridden =
        override.backdropKey != null || override.backdropUrl != null;
    return base.copyWith(
      libraryId: override.libraryId,
      title: override.title,
      originalTitle: override.originalTitle,
      overview: override.overview,
      year: override.year,
      rating: override.rating,
      genres: override.genres,
      posterKey: posterOverridden ? override.posterKey : base.posterKey,
      posterUrl: posterOverridden ? override.posterUrl : base.posterUrl,
      backdropKey: backdropOverridden ? override.backdropKey : base.backdropKey,
      backdropUrl: backdropOverridden ? override.backdropUrl : base.backdropUrl,
    );
  }

  MediaItem _movieFrom(
    _VideoFile video,
    List<SubtitleTrack> subtitles,
    List<AudioTrack> audioTracks,
    _Artwork? artwork,
  ) {
    final cleaned = cleanMediaTitle(video.stem);
    final title = cleaned.isEmpty
        ? (video.stem.isEmpty ? video.name : video.stem)
        : cleaned;
    return MediaItem(
      id: 'local_${_hash(video.path)}',
      libraryId: 'movies',
      type: 'movie',
      title: title,
      originalTitle: null,
      overview: '',
      year: _extractYear(video.stem),
      rating: null,
      genres: const <String>[],
      tmdbId: null,
      anilistId: null,
      posterKey: artwork?.posterPath,
      backdropKey: artwork?.backdropPath,
      storageKey: null,
      fileName: video.name,
      sizeBytes: video.size,
      subtitles: subtitles,
      audioTracks: audioTracks,
      episodes: const <EpisodeItem>[],
      addedAt: video.modified.toUtc().toIso8601String(),
      sourceType: MediaSourceType.local,
      localFilePath: video.path,
      sourceId: sourceId,
    );
  }

  MediaItem _seriesFrom(_SeriesGroup group) {
    group.episodes.sort((a, b) {
      final season = a.ref.season.compareTo(b.ref.season);
      return season != 0
          ? season
          : a.ref.episode.compareTo(b.ref.episode);
    });

    final episodes = <EpisodeItem>[
      for (final entry in group.episodes) _episodeFrom(entry),
    ];

    var newest = group.episodes.first.video.modified;
    for (final entry in group.episodes) {
      if (entry.video.modified.isAfter(newest)) {
        newest = entry.video.modified;
      }
    }

    return MediaItem(
      id: 'local_series_${_hash(group.title.toLowerCase())}',
      libraryId: 'series',
      type: 'series',
      title: group.title,
      originalTitle: null,
      overview: '',
      year: _extractYear(group.episodes.first.video.stem),
      rating: null,
      genres: const <String>[],
      tmdbId: null,
      anilistId: null,
      posterKey: group.artwork?.posterPath,
      backdropKey: group.artwork?.backdropPath,
      storageKey: null,
      fileName: null,
      sizeBytes: null,
      subtitles: const <SubtitleTrack>[],
      episodes: episodes,
      addedAt: newest.toUtc().toIso8601String(),
      sourceType: MediaSourceType.local,
      localFilePath: episodes.first.localFilePath,
      sourceId: sourceId,
    );
  }

  EpisodeItem _episodeFrom(_EpisodeVideo entry) {
    final episodeTitle = cleanMediaTitle(
      entry.video.stem.substring(entry.ref.matchEnd),
    );
    return EpisodeItem(
      id: 'local_ep_${_hash(entry.video.path)}',
      seasonNumber: entry.ref.season,
      episodeNumber: entry.ref.episode,
      title: episodeTitle,
      overview: '',
      storageKey: '',
      fileName: entry.video.name,
      sizeBytes: entry.video.size,
      durationSec: null,
      subtitles: entry.subtitles,
      audioTracks: entry.audioTracks,
      addedAt: entry.video.modified.toUtc().toIso8601String(),
      localFilePath: entry.video.path,
    );
  }

  String _seriesTitle(_VideoFile video, EpisodeRef ref) {
    final cleaned = cleanMediaTitle(video.stem.substring(0, ref.matchStart));
    if (cleaned.isNotEmpty) {
      return cleaned;
    }
    final dirName = cleanMediaTitle(_basename(video.dir));
    if (dirName.isNotEmpty) {
      return dirName;
    }
    return video.stem;
  }

  /// Collects sidecar candidates for [dir], plus an optional nested
  /// `subtitles/` / `audio/` subfolder (and the legacy `subs/` folder for
  /// subtitles).
  List<_SubFile> _sidecarCandidates(
    Map<String, List<_SubFile>> byDir,
    String dir,
    String subfolder, {
    bool legacySubs = false,
  }) {
    final out = <_SubFile>[];
    void add(String key) {
      final list = byDir[key];
      if (list != null) {
        out.addAll(list);
      }
    }

    add(dir);
    add('$dir/$subfolder');
    if (legacySubs) {
      add('$dir/subs');
    }
    return out;
  }

  /// Matches sidecar files (subtitles or audio) to [video].
  ///
  /// Recognises an episode prefix (`e02_` / `e02.`), the full video stem, or —
  /// when the folder holds a single video — treats the whole stem as the
  /// language token. This supports both flat sidecars and the nested
  /// `subtitles/` and `audio/` folders used by the v2.0.0 layout.
  List<_MatchedSidecar> _matchSidecar(
    _VideoFile video,
    EpisodeRef? ref,
    List<_SubFile> candidates,
    int videoCountInDir,
  ) {
    final matched = <_MatchedSidecar>[];
    final seen = <String>{};
    final videoStem = video.stem.toLowerCase();
    final episodePrefix = ref == null
        ? null
        : 'e${ref.episode.toString().padLeft(2, '0')}';
    for (final file in candidates) {
      if (!seen.add(file.path)) {
        continue;
      }
      final stem = file.stem.toLowerCase();
      final String? suffix;
      if (episodePrefix != null && stem.startsWith('${episodePrefix}_')) {
        suffix = stem.substring(episodePrefix.length + 1);
      } else if (episodePrefix != null && stem.startsWith('$episodePrefix.')) {
        suffix = stem.substring(episodePrefix.length + 1);
      } else if (stem == videoStem) {
        suffix = '';
      } else if (stem.startsWith('$videoStem.')) {
        suffix = stem.substring(videoStem.length + 1);
      } else if (videoCountInDir <= 1) {
        suffix = stem;
      } else {
        continue;
      }
      final language = _describeLanguage(suffix);
      matched.add(
        _MatchedSidecar(
          file: file,
          lang: language.$1,
          label: language.$2,
        ),
      );
    }
    return matched;
  }

  /// Resolves the `poster.*` / `backdrop.*` artwork for [video].
  ///
  /// Movies keep artwork in their own folder; series/anime keep it in the
  /// series root, i.e. the parent of the `season-<NN>` directory.
  _Artwork? _artworkFor(_VideoFile video, Map<String, _Artwork> byDir) {
    final direct = byDir[video.dir];
    if (direct != null && direct.hasAny) {
      return direct;
    }
    final parent = _dirname(video.dir);
    if (parent.isNotEmpty && parent != video.dir) {
      final up = byDir[parent];
      if (up != null && up.hasAny) {
        return up;
      }
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // Public pure helpers (unit-testable)
  // ---------------------------------------------------------------------------

  /// Parses a season/episode marker from [stem].
  ///
  /// Supports `S01E02`, `1x02` and `Episode 02` (which implies season 1).
  /// Returns `null` for a standalone (movie) file.
  static EpisodeRef? parseEpisodeInfo(String stem) {
    final seasonEpisode = RegExp(r'[sS](\d{1,2})[ ._-]?[eE](\d{1,3})');
    final match = seasonEpisode.firstMatch(stem);
    if (match != null) {
      return EpisodeRef(
        season: int.tryParse(match.group(1)!) ?? 1,
        episode: int.tryParse(match.group(2)!) ?? 1,
        matchStart: match.start,
        matchEnd: match.end,
      );
    }

    final cross = RegExp(r'(\d{1,2})[xX](\d{1,3})');
    for (final candidate in cross.allMatches(stem)) {
      // Reject resolution-like matches such as `1920x1080`.
      final before = candidate.start > 0 ? stem[candidate.start - 1] : null;
      final after = candidate.end < stem.length ? stem[candidate.end] : null;
      if (_isDigit(before) || _isDigit(after)) {
        continue;
      }
      return EpisodeRef(
        season: int.tryParse(candidate.group(1)!) ?? 1,
        episode: int.tryParse(candidate.group(2)!) ?? 1,
        matchStart: candidate.start,
        matchEnd: candidate.end,
      );
    }

    final episodeWord = RegExp(
      r'[eE]pisode[ ._-]?(\d{1,3})',
      caseSensitive: false,
    );
    final wordMatch = episodeWord.firstMatch(stem);
    if (wordMatch != null) {
      return EpisodeRef(
        season: 1,
        episode: int.tryParse(wordMatch.group(1)!) ?? 1,
        matchStart: wordMatch.start,
        matchEnd: wordMatch.end,
      );
    }

    return null;
  }

  /// Derives a clean display title from a raw file stem by removing bracketed
  /// groups, separators, release noise, years and episode markers.
  static String cleanMediaTitle(String raw) {
    var text = raw
        .replaceAll(RegExp(r'\[[^\]]*\]'), ' ')
        .replaceAll(RegExp(r'\([^)]*\)'), ' ')
        .replaceAll(RegExp(r'\{[^}]*\}'), ' ')
        .replaceAll('.', ' ')
        .replaceAll('_', ' ');

    final tokens = <String>[];
    for (final rawToken in text.split(RegExp(r'\s+'))) {
      final token = rawToken
          .replaceAll(RegExp(r'^[^A-Za-z0-9]+'), '')
          .replaceAll(RegExp(r'[^A-Za-z0-9]+$'), '');
      if (token.isEmpty) {
        continue;
      }
      if (_isNoiseToken(token)) {
        continue;
      }
      tokens.add(token);
    }

    text = tokens.join(' ').trim();
    return text;
  }

  static bool _isNoiseToken(String token) {
    final lower = token.toLowerCase();
    if (_noiseTokens.contains(lower)) {
      return true;
    }
    if (RegExp(r'^(19|20)\d{2}$').hasMatch(lower)) {
      return true;
    }
    if (parseEpisodeInfo(token) != null) {
      return true;
    }
    if (RegExp(r'^[eE]\d{1,3}$').hasMatch(token)) {
      return true;
    }
    return false;
  }

  static int? _extractYear(String stem) {
    for (final match in RegExp(r'\d{4}').allMatches(stem)) {
      final value = int.tryParse(match.group(0)!);
      if (value == null || value < 1900 || value > 2099) {
        continue;
      }
      final before = match.start > 0 ? stem[match.start - 1] : null;
      final after = match.end < stem.length ? stem[match.end] : null;
      if (_isDigit(before) || _isDigit(after)) {
        continue;
      }
      if (before == 'x' || before == 'X' || after == 'x' || after == 'X') {
        continue;
      }
      return value;
    }
    return null;
  }

  static (String, String) _describeLanguage(String suffix) {
    if (suffix.isEmpty) {
      return ('und', 'Unknown');
    }
    final lower = suffix.toLowerCase();
    final code = _languageCode[lower];
    if (code != null) {
      return (code, _languageLabel[code] ?? code.toUpperCase());
    }
    if (RegExp(r'^[a-z]{2,3}$').hasMatch(lower)) {
      return (lower, lower.toUpperCase());
    }
    return ('und', 'Unknown');
  }

  static bool _isDigit(String? value) {
    if (value == null || value.length != 1) {
      return false;
    }
    final code = value.codeUnitAt(0);
    return code >= 0x30 && code <= 0x39;
  }

  static String _hash(String value) {
    return sha256.convert(utf8.encode(value)).toString();
  }

  // ---------------------------------------------------------------------------
  // Path helpers (no `path` package dependency)
  // ---------------------------------------------------------------------------

  static String _normalize(String path) => path.replaceAll('\\', '/');

  static String _basename(String path) {
    final normalized = _normalize(path);
    final index = normalized.lastIndexOf('/');
    return index < 0 ? normalized : normalized.substring(index + 1);
  }

  static String _dirname(String path) {
    final normalized = _normalize(path);
    final index = normalized.lastIndexOf('/');
    return index < 0 ? '' : normalized.substring(0, index);
  }

  static String _extension(String path) {
    final name = _basename(path);
    final index = name.lastIndexOf('.');
    return index < 0 ? '' : name.substring(index + 1).toLowerCase();
  }

  static String _stem(String path) {
    final name = _basename(path);
    final index = name.lastIndexOf('.');
    return index < 0 ? name : name.substring(0, index);
  }
}

class _VideoFile {
  const _VideoFile({
    required this.path,
    required this.name,
    required this.stem,
    required this.dir,
    required this.ext,
    required this.size,
    required this.modified,
  });

  final String path;
  final String name;
  final String stem;
  final String dir;
  final String ext;
  final int size;
  final DateTime modified;
}

class _SubFile {
  const _SubFile({
    required this.path,
    required this.name,
    required this.stem,
    required this.dir,
    required this.ext,
  });

  final String path;
  final String name;
  final String stem;
  final String dir;
  final String ext;
}

class _SeriesGroup {
  _SeriesGroup({required this.title});

  final String title;
  final List<_EpisodeVideo> episodes = <_EpisodeVideo>[];
  _Artwork? artwork;
}

class _EpisodeVideo {
  const _EpisodeVideo({
    required this.video,
    required this.ref,
    required this.subtitles,
    required this.audioTracks,
  });

  final _VideoFile video;
  final EpisodeRef ref;
  final List<SubtitleTrack> subtitles;
  final List<AudioTrack> audioTracks;
}

/// Sidecar `poster.*` / `backdrop.*` artwork discovered in a folder.
class _Artwork {
  _Artwork();

  String? posterPath;
  String? backdropPath;

  bool get hasAny => posterPath != null || backdropPath != null;
}

/// A sidecar file matched to a video with its resolved language metadata.
class _MatchedSidecar {
  const _MatchedSidecar({
    required this.file,
    required this.lang,
    required this.label,
  });

  final _SubFile file;
  final String lang;
  final String label;
}
