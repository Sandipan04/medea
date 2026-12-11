import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

/// A single subtitle search hit from the OpenSubtitles REST API.
class RemoteSubtitleResult {
  const RemoteSubtitleResult({
    required this.fileId,
    required this.fileName,
    required this.language,
    required this.downloadCount,
    this.hearingImpaired = false,
    this.fps,
  });

  /// OpenSubtitles file id, passed back to the `/download` endpoint.
  final int fileId;

  /// Original subtitle file name, including its extension.
  final String fileName;

  /// ISO language code reported by OpenSubtitles, e.g. `en`.
  final String language;

  /// How many times the subtitle has been downloaded.
  final int downloadCount;

  /// Whether the subtitle is tagged as hearing impaired (SDH).
  final bool hearingImpaired;

  /// Frame rate the subtitle was authored for, when known.
  final double? fps;
}

/// Error thrown when OpenSubtitles rejects a request or returns malformed data.
class OpenSubtitlesException implements Exception {
  OpenSubtitlesException(this.message, {this.statusCode});

  /// Message suitable for showing directly to the user.
  final String message;

  /// HTTP status code, when the failure came from the API.
  final int? statusCode;

  @override
  String toString() =>
      'OpenSubtitlesException${statusCode == null ? '' : '($statusCode)'}: '
      '$message';
}

/// Lightweight client for the OpenSubtitles REST API v1.
///
/// Only the two calls Medea needs are implemented: search for subtitles and
/// download the bytes for a chosen result. A free API key is required; grab one
/// from opensubtitles.com/consumers and paste it into Medea's settings.
class OpenSubtitlesClient {
  OpenSubtitlesClient({required String apiKey, http.Client? httpClient})
    : _apiKey = apiKey.trim(),
      _http = httpClient ?? http.Client();

  /// OpenSubtitles REST API v1 base URL.
  static const String apiBase = 'https://api.opensubtitles.com/api/v1';

  /// User agent advertised to the API, as required by OpenSubtitles.
  static const String userAgent = 'Medea v1.1.0';

  final String _apiKey;
  final http.Client _http;

  /// Whether a usable API key was supplied.
  bool get hasApiKey => _apiKey.isNotEmpty;

  /// Releases the underlying HTTP client.
  void dispose() {
    _http.close();
  }

  Map<String, String> get _jsonHeaders => <String, String>{
    'Api-Key': _apiKey,
    'User-Agent': userAgent,
    'Accept': 'application/json',
  };

  /// Searches for subtitles matching [query].
  ///
  /// [language] is an ISO code such as `en`. When [season] and [episode] are
  /// provided they are forwarded so the API narrows results to a single episode.
  ///
  /// Throws [OpenSubtitlesException] when no API key is configured or the API
  /// returns a non-success response.
  Future<List<RemoteSubtitleResult>> searchSubtitles({
    required String query,
    String language = 'en',
    int? season,
    int? episode,
  }) async {
    if (!hasApiKey) {
      throw OpenSubtitlesException(
        'A free OpenSubtitles API key is required. Add one in Settings to '
        'enable in-app subtitle downloads.',
      );
    }

    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      return const <RemoteSubtitleResult>[];
    }

    final params = <String, String>{
      'query': trimmed,
      'languages': language,
    };
    if (season != null) {
      params['season_number'] = season.toString();
    }
    if (episode != null) {
      params['episode_number'] = episode.toString();
    }

    final uri = Uri.parse('$apiBase/subtitles').replace(
      queryParameters: params,
    );

    final response = await _http.get(uri, headers: _jsonHeaders);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw OpenSubtitlesException(
        'Subtitle search failed for "$trimmed".',
        statusCode: response.statusCode,
      );
    }

    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is! Map) {
      return const <RemoteSubtitleResult>[];
    }
    final data = decoded['data'];
    if (data is! List) {
      return const <RemoteSubtitleResult>[];
    }

    final results = <RemoteSubtitleResult>[];
    for (final entry in data) {
      if (entry is! Map) {
        continue;
      }
      final result = _mapResult(Map<String, dynamic>.from(entry));
      if (result != null) {
        results.add(result);
      }
    }
    return results;
  }

  /// Downloads the subtitle identified by [fileId] and saves it to [savePath].
  ///
  /// The `/download` call exchanges the file id for a short-lived direct link,
  /// which is then fetched and written to disk. Missing parent directories are
  /// created automatically.
  Future<void> downloadSubtitle({
    required int fileId,
    required String savePath,
  }) async {
    if (!hasApiKey) {
      throw OpenSubtitlesException(
        'A free OpenSubtitles API key is required to download subtitles.',
      );
    }

    final response = await _http.post(
      Uri.parse('$apiBase/download'),
      headers: <String, String>{
        ..._jsonHeaders,
        'Content-Type': 'application/json',
      },
      body: jsonEncode(<String, int>{'file_id': fileId}),
    );

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw OpenSubtitlesException(
        'Could not request the subtitle download.',
        statusCode: response.statusCode,
      );
    }

    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is! Map || decoded['link'] is! String) {
      throw OpenSubtitlesException(
        'The subtitle download response did not contain a link.',
      );
    }
    final link = decoded['link'] as String;

    final fileResponse = await _http.get(Uri.parse(link));
    if (fileResponse.statusCode < 200 || fileResponse.statusCode >= 300) {
      throw OpenSubtitlesException(
        'Could not fetch the subtitle file.',
        statusCode: fileResponse.statusCode,
      );
    }

    final target = File(savePath);
    final parent = target.parent;
    if (!await parent.exists()) {
      await parent.create(recursive: true);
    }
    await target.writeAsBytes(fileResponse.bodyBytes, flush: true);
  }

  RemoteSubtitleResult? _mapResult(Map<String, dynamic> json) {
    final attributes = json['attributes'];
    if (attributes is! Map) {
      return null;
    }
    final attrs = Map<String, dynamic>.from(attributes);

    final files = attrs['files'];
    if (files is! List || files.isEmpty || files.first is! Map) {
      return null;
    }
    final file = Map<String, dynamic>.from(files.first as Map);

    final fileId = _toInt(file['file_id']);
    if (fileId == null) {
      return null;
    }

    return RemoteSubtitleResult(
      fileId: fileId,
      fileName: file['file_name']?.toString() ??
          '$fileId.${_defaultExtension(attrs['format'])}',
      language: attrs['language']?.toString() ?? '',
      downloadCount: _toInt(attrs['download_count']) ?? 0,
      hearingImpaired: attrs['hearing_impaired'] == true,
      fps: _toDouble(attrs['fps']),
    );
  }

  static String _defaultExtension(Object? format) {
    final value = format?.toString().toLowerCase() ?? '';
    return value.isEmpty ? 'srt' : value;
  }

  static int? _toInt(Object? value) {
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.toInt();
    }
    return int.tryParse(value?.toString() ?? '');
  }

  static double? _toDouble(Object? value) {
    if (value == null) {
      return null;
    }
    if (value is double) {
      return value;
    }
    if (value is num) {
      return value.toDouble();
    }
    return double.tryParse(value.toString());
  }
}
