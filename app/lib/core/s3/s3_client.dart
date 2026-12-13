import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../config/s3_config.dart';
import 'sigv4_signer.dart';

/// A listed S3 object: its key and byte size.
class S3ObjectInfo {
  const S3ObjectInfo(this.key, this.size);

  /// Full object key.
  final String key;

  /// Object size in bytes as reported by `ListObjectsV2`.
  final int size;
}

/// Error thrown when S3 returns a non-success response.
class S3Exception implements Exception {
  S3Exception(this.statusCode, this.message, [this.body = '']);

  /// HTTP status code returned by the server.
  final int statusCode;

  /// Short description of what failed.
  final String message;

  /// Raw response body (XML/JSON) for diagnostics. May be empty.
  final String body;

  @override
  String toString() {
    final suffix = body.isEmpty ? '' : ' — $body';
    return 'S3Exception($statusCode): $message$suffix';
  }
}

/// Minimal S3 client (path-style) built on `package:http` and a pure-Dart
/// SigV4 signer.
///
/// A single [http.Client] is reused for every request and must be released with
/// [dispose].
class S3Client {
  S3Client({
    required this.config,
    http.Client? httpClient,
    DateTime Function()? clock,
  })  : _signer = SigV4Signer(
          endpoint: config.endpoint,
          bucket: config.bucket,
          region: config.region,
          accessKeyId: config.accessKeyId,
          secretAccessKey: config.secretAccessKey,
          clock: clock,
        ),
        _http = httpClient ?? http.Client();

  /// Configuration used by this client.
  final S3Config config;

  final SigV4Signer _signer;
  final http.Client _http;

  /// Releases the underlying HTTP client.
  void dispose() {
    _http.close();
  }

  // ---------------------------------------------------------------------------
  // Public S3 operations
  // ---------------------------------------------------------------------------

  /// Downloads [key], returning `null` when the object does not exist (404).
  Future<Uint8List?> getObject(String key) async {
    final uri = _signer.buildUri(key);
    final response = await _send(
      'GET',
      uri,
      headers: _signedHeaders(method: 'GET', key: key),
    );
    if (response.statusCode == 404) {
      return null;
    }
    _ensureSuccess(response, key);
    return response.bodyBytes;
  }

  /// Downloads [key] and decodes it as UTF-8, or `null` when missing.
  Future<String?> getJsonString(String key) async {
    final bytes = await getObject(key);
    if (bytes == null) {
      return null;
    }
    return utf8.decode(bytes);
  }

  /// Uploads [bytes] to [key] in a single request.
  Future<void> putObject(
    String key,
    Uint8List bytes, {
    String contentType = 'application/octet-stream',
  }) async {
    final uri = _signer.buildUri(key);
    final payloadHash = SigV4Signer.hashPayload(bytes);
    final response = await _send(
      'PUT',
      uri,
      headers: _signedHeaders(
        method: 'PUT',
        key: key,
        payloadHash: payloadHash,
        headers: <String, String>{'content-type': contentType},
      ),
      body: bytes,
    );
    _ensureSuccess(response, key);
  }

  /// Returns `true` when [key] exists (HTTP 200) and `false` when it does not
  /// (HTTP 404).
  Future<bool> headObject(String key) async {
    final uri = _signer.buildUri(key);
    final response = await _send(
      'HEAD',
      uri,
      headers: _signedHeaders(method: 'HEAD', key: key),
    );
    if (response.statusCode == 200) {
      return true;
    }
    if (response.statusCode == 404) {
      return false;
    }
    throw _exceptionFor(response, key);
  }

  /// Deletes [key]. A missing object (404) is treated as success.
  Future<void> deleteObject(String key) async {
    final uri = _signer.buildUri(key);
    final response = await _send(
      'DELETE',
      uri,
      headers: _signedHeaders(method: 'DELETE', key: key),
    );
    final status = response.statusCode;
    if (status == 200 || status == 204 || status == 404) {
      return;
    }
    throw _exceptionFor(response, key);
  }

  /// Generates a presigned `GET` URL for [key].
  Uri presignGetUrl(
    String key, {
    Duration expires = const Duration(hours: 2),
  }) {
    return _signer.presignGetUrl(key, expires: expires);
  }

  /// Lists the object keys under [prefix] using `ListObjectsV2`.
  ///
  /// Follows `NextContinuationToken` pagination and returns every key. XML is
  /// parsed with lightweight regular expressions (no XML package).
  Future<List<String>> listObjectKeys(String prefix) async {
    final keys = <String>[];
    String? continuationToken;

    do {
      final query = <String, String>{
        'list-type': '2',
        'prefix': prefix,
        if (continuationToken != null && continuationToken.isNotEmpty)
          'continuation-token': continuationToken,
      };
      final uri = _signer.buildUri('', query: query);
      final response = await _send(
        'GET',
        uri,
        headers: _signedHeaders(method: 'GET', key: '', query: query),
      );
      _ensureSuccess(response, prefix);

      final body = utf8.decode(response.bodyBytes);
      keys.addAll(parseListKeys(body));

      if (!parseIsTruncated(body)) {
        break;
      }
      continuationToken = parseContinuationToken(body);
    } while (continuationToken != null && continuationToken.isNotEmpty);

    return keys;
  }

  /// Lists objects under [prefix] together with their byte sizes using
  /// `ListObjectsV2`.
  ///
  /// Follows `NextContinuationToken` pagination and returns every object. This
  /// backs per-endpoint usage calculations.
  Future<List<S3ObjectInfo>> listObjectsWithSize(String prefix) async {
    final objects = <S3ObjectInfo>[];
    String? continuationToken;

    do {
      final query = <String, String>{
        'list-type': '2',
        'prefix': prefix,
        if (continuationToken != null && continuationToken.isNotEmpty)
          'continuation-token': continuationToken,
      };
      final uri = _signer.buildUri('', query: query);
      final response = await _send(
        'GET',
        uri,
        headers: _signedHeaders(method: 'GET', key: '', query: query),
      );
      _ensureSuccess(response, prefix);

      final body = utf8.decode(response.bodyBytes);
      objects.addAll(parseObjectSizes(body));

      if (!parseIsTruncated(body)) {
        break;
      }
      continuationToken = parseContinuationToken(body);
    } while (continuationToken != null && continuationToken.isNotEmpty);

    return objects;
  }

  /// Sums the byte size of every object under [prefix].
  Future<int> totalObjectBytes(String prefix) async {
    final objects = await listObjectsWithSize(prefix);
    var total = 0;
    for (final object in objects) {
      total += object.size;
    }
    return total;
  }

  /// Streams [key] straight to [destination] without buffering the whole object
  /// in memory.
  ///
  /// Returns the number of bytes written, or `-1` when the object is missing
  /// (HTTP 404). A presigned GET URL is reused so no re-signing is needed for
  /// large downloads.
  Future<int> downloadToFile(
    String key,
    File destination, {
    void Function(int received, int? total)? onProgress,
  }) async {
    final uri = presignGetUrl(key);
    final request = http.Request('GET', uri);
    final streamed = await _http.send(request);
    if (streamed.statusCode == 404) {
      return -1;
    }
    if (streamed.statusCode != 200) {
      final body = await streamed.stream.bytesToString();
      throw S3Exception(streamed.statusCode, 'Download for "$key" failed', body);
    }

    final total = streamed.contentLength;
    final sink = destination.openWrite();
    var received = 0;
    try {
      await for (final chunk in streamed.stream) {
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call(received, total);
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
    return received;
  }

  // ---------------------------------------------------------------------------
  // Lightweight XML parsing helpers (ListObjectsV2)
  // ---------------------------------------------------------------------------

  /// Extracts every `<Key>…</Key>` value from a `ListObjectsV2` response.
  static List<String> parseListKeys(String xml) {
    final keys = <String>[];
    for (final match in RegExp(r'<Key>([\s\S]*?)</Key>').allMatches(xml)) {
      keys.add(_xmlUnescape(match.group(1) ?? ''));
    }
    return keys;
  }

  /// Parses every `<Contents>` block into a key/size pair.
  ///
  /// Sizes default to `0` when the `<Size>` element is missing.
  static List<S3ObjectInfo> parseObjectSizes(String xml) {
    final objects = <S3ObjectInfo>[];
    for (final block in RegExp(
      r'<Contents>([\s\S]*?)</Contents>',
    ).allMatches(xml)) {
      final content = block.group(1) ?? '';
      final keyMatch = RegExp(r'<Key>([\s\S]*?)</Key>').firstMatch(content);
      if (keyMatch == null) {
        continue;
      }
      final key = _xmlUnescape(keyMatch.group(1) ?? '');
      final sizeMatch = RegExp(r'<Size>(\d+)</Size>').firstMatch(content);
      final size = int.tryParse(sizeMatch?.group(1) ?? '') ?? 0;
      objects.add(S3ObjectInfo(key, size));
    }
    return objects;
  }

  /// Reads `<IsTruncated>true|false</IsTruncated>`; defaults to `false`.
  static bool parseIsTruncated(String xml) {
    final match = RegExp(
      r'<IsTruncated>\s*(true|false)\s*</IsTruncated>',
      caseSensitive: false,
    ).firstMatch(xml);
    return match?.group(1)?.toLowerCase() == 'true';
  }

  /// Reads `<NextContinuationToken>…</NextContinuationToken>`, if present.
  static String? parseContinuationToken(String xml) {
    final match = RegExp(
      r'<NextContinuationToken>([\s\S]*?)</NextContinuationToken>',
    ).firstMatch(xml);
    final token = match?.group(1);
    if (token == null) {
      return null;
    }
    return _xmlUnescape(token);
  }

  static String _xmlUnescape(String value) {
    return value
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&amp;', '&');
  }

  /// Uploads [file] to [key], switching to S3 multipart upload for files larger
  /// than [partSizeBytes].
  ///
  /// Large files are streamed from disk in chunks via [RandomAccessFile], so the
  /// whole file is never held in memory.
  Future<void> uploadFileMultipart(
    String key,
    File file, {
    String contentType = 'application/octet-stream',
    int partSizeBytes = 16 * 1024 * 1024,
    void Function(int sentBytes, int totalBytes)? onProgress,
  }) async {
    if (partSizeBytes <= 0) {
      throw ArgumentError.value(
        partSizeBytes,
        'partSizeBytes',
        'must be greater than zero',
      );
    }

    final totalBytes = await file.length();

    if (totalBytes <= partSizeBytes) {
      final bytes = await file.readAsBytes();
      await putObject(key, bytes, contentType: contentType);
      onProgress?.call(totalBytes, totalBytes);
      return;
    }

    final uploadId = await _initiateMultipart(key, contentType);
    final etags = <String>[];
    var sentBytes = 0;
    RandomAccessFile? handle;

    try {
      handle = await file.open();
      var partNumber = 1;
      while (sentBytes < totalBytes) {
        final remaining = totalBytes - sentBytes;
        final length =
            remaining < partSizeBytes ? remaining : partSizeBytes;
        await handle.setPosition(sentBytes);
        final chunk = await handle.read(length);
        if (chunk.isEmpty) {
          break;
        }
        final etag = await _uploadPart(key, uploadId, partNumber, chunk);
        etags.add(etag);
        sentBytes += chunk.length;
        onProgress?.call(sentBytes, totalBytes);
        partNumber++;
      }
      await _completeMultipart(key, uploadId, etags);
    } catch (_) {
      await _abortMultipart(key, uploadId);
      rethrow;
    } finally {
      await handle?.close();
    }
  }

  // ---------------------------------------------------------------------------
  // Multipart internals
  // ---------------------------------------------------------------------------

  Future<String> _initiateMultipart(String key, String contentType) async {
    final query = <String, String>{'uploads': ''};
    final uri = _signer.buildUri(key, query: query);
    final response = await _send(
      'POST',
      uri,
      headers: _signedHeaders(
        method: 'POST',
        key: key,
        query: query,
        headers: <String, String>{'content-type': contentType},
      ),
    );
    _ensureSuccess(response, key);

    final match =
        RegExp(r'<UploadId>([^<]+)</UploadId>').firstMatch(response.body);
    if (match == null) {
      throw S3Exception(
        response.statusCode,
        'InitiateMultipartUpload did not return an UploadId',
        response.body,
      );
    }
    return match.group(1)!;
  }

  Future<String> _uploadPart(
    String key,
    String uploadId,
    int partNumber,
    Uint8List chunk,
  ) async {
    final query = <String, String>{
      'partNumber': '$partNumber',
      'uploadId': uploadId,
    };
    final uri = _signer.buildUri(key, query: query);
    final payloadHash = SigV4Signer.hashPayload(chunk);
    final response = await _send(
      'PUT',
      uri,
      headers: _signedHeaders(
        method: 'PUT',
        key: key,
        query: query,
        payloadHash: payloadHash,
      ),
      body: chunk,
    );
    _ensureSuccess(response, key);

    final etag = _headerValue(response, 'etag');
    if (etag == null || etag.isEmpty) {
      throw S3Exception(
        response.statusCode,
        'UploadPart $partNumber returned no ETag',
        response.body,
      );
    }
    return _normalizeEtag(etag);
  }

  Future<void> _completeMultipart(
    String key,
    String uploadId,
    List<String> etags,
  ) async {
    final xml = StringBuffer('<CompleteMultipartUpload>');
    for (var index = 0; index < etags.length; index++) {
      xml
        ..write('<Part><PartNumber>${index + 1}</PartNumber><ETag>')
        ..write(_escapeXml(etags[index]))
        ..write('</ETag></Part>');
    }
    xml.write('</CompleteMultipartUpload>');

    final payload = Uint8List.fromList(utf8.encode(xml.toString()));
    final query = <String, String>{'uploadId': uploadId};
    final uri = _signer.buildUri(key, query: query);
    final payloadHash = SigV4Signer.hashPayload(payload);
    final response = await _send(
      'POST',
      uri,
      headers: _signedHeaders(
        method: 'POST',
        key: key,
        query: query,
        payloadHash: payloadHash,
        headers: <String, String>{'content-type': 'application/xml'},
      ),
      body: payload,
    );
    _ensureSuccess(response, key);
  }

  /// Best-effort `AbortMultipartUpload`; never masks the original failure.
  Future<void> _abortMultipart(String key, String uploadId) async {
    try {
      final query = <String, String>{'uploadId': uploadId};
      final uri = _signer.buildUri(key, query: query);
      await _send(
        'DELETE',
        uri,
        headers: _signedHeaders(method: 'DELETE', key: key, query: query),
      );
    } catch (_) {
      // Ignore cleanup errors and let the caller rethrow the real failure.
    }
  }

  // ---------------------------------------------------------------------------
  // Request helpers
  // ---------------------------------------------------------------------------

  Map<String, String> _signedHeaders({
    required String method,
    required String key,
    String? payloadHash,
    Map<String, String>? query,
    Map<String, String>? headers,
  }) {
    final signed = _signer.signHeaders(
      method: method,
      key: key,
      payloadHash: payloadHash,
      query: query,
      headers: headers,
    );
    // `package:http` / `dart:io` sets the Host header automatically; sending it
    // manually can be rejected, and the value is already covered by the
    // signature.
    signed.remove('host');
    return signed;
  }

  Future<http.Response> _send(
    String method,
    Uri uri, {
    Map<String, String>? headers,
    Uint8List? body,
  }) async {
    final request = http.Request(method, uri);
    if (headers != null) {
      request.headers.addAll(headers);
    }
    if (body != null) {
      request.bodyBytes = body;
    }
    final streamed = await _http.send(request);
    return http.Response.fromStream(streamed);
  }

  void _ensureSuccess(http.Response response, String key) {
    final status = response.statusCode;
    if (status < 200 || status >= 300) {
      throw _exceptionFor(response, key);
    }
  }

  S3Exception _exceptionFor(http.Response response, String key) {
    return S3Exception(
      response.statusCode,
      'Request for "$key" failed',
      _bodyText(response),
    );
  }

  static String _bodyText(http.Response response) {
    try {
      return utf8.decode(response.bodyBytes);
    } catch (_) {
      return '<${response.bodyBytes.length} bytes of non-UTF-8 data>';
    }
  }

  static String? _headerValue(http.Response response, String name) {
    final direct = response.headers[name];
    if (direct != null) {
      return direct;
    }
    for (final entry in response.headers.entries) {
      if (entry.key.toLowerCase() == name) {
        return entry.value;
      }
    }
    return null;
  }

  static String _normalizeEtag(String etag) {
    final trimmed = etag.trim();
    if (trimmed.startsWith('"') && trimmed.endsWith('"')) {
      return trimmed;
    }
    return '"$trimmed"';
  }

  static String _escapeXml(String value) {
    return value
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;');
  }
}
