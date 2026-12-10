import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Pure-Dart implementation of AWS Signature Version 4 for S3 path-style
/// requests.
///
/// Path-style addressing is used exclusively:
/// `<endpoint>/<bucket>/<encodedKey>`.
class SigV4Signer {
  SigV4Signer({
    required String endpoint,
    required this.bucket,
    required this.region,
    required this.accessKeyId,
    required this.secretAccessKey,
    this.service = 's3',
    DateTime Function()? clock,
  })  : endpoint = _normalizeEndpoint(endpoint),
        _endpointUri = Uri.parse(_normalizeEndpoint(endpoint)),
        _clock = clock ?? _utcNow;

  /// Base endpoint without a trailing slash.
  final String endpoint;

  /// Bucket used for path-style addressing.
  final String bucket;

  /// SigV4 region.
  final String region;

  /// Access key id.
  final String accessKeyId;

  /// Secret access key.
  final String secretAccessKey;

  /// AWS service name. Always `s3` for this app.
  final String service;

  /// Placeholder payload hash for presigned URLs.
  static const String unsignedPayload = 'UNSIGNED-PAYLOAD';

  /// SHA-256 of the empty payload, used for bodyless requests.
  static final String emptyPayloadHash = hashPayload(const <int>[]);

  final Uri _endpointUri;
  final DateTime Function() _clock;

  static DateTime _utcNow() => DateTime.now().toUtc();

  static String _normalizeEndpoint(String raw) {
    var value = raw.trim();
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    return value;
  }

  /// Lowercase hex SHA-256 of [bytes].
  static String hashPayload(List<int> bytes) {
    return sha256.convert(bytes).toString();
  }

  /// RFC 3986 percent-encoding.
  ///
  /// Only `A-Z`, `a-z`, `0-9`, `-`, `_`, `.` and `~` are left untouched. When
  /// [encodeSlash] is `false`, `/` is preserved so object keys can be encoded
  /// as a single string while still keeping path separators intact.
  static String uriEncode(String input, {bool encodeSlash = true}) {
    final bytes = utf8.encode(input);
    final buffer = StringBuffer();
    for (final byte in bytes) {
      final isUnreserved = (byte >= 0x41 && byte <= 0x5A) ||
          (byte >= 0x61 && byte <= 0x7A) ||
          (byte >= 0x30 && byte <= 0x39) ||
          byte == 0x2D || // -
          byte == 0x5F || // _
          byte == 0x2E || // .
          byte == 0x7E; // ~
      if (isUnreserved) {
        buffer.writeCharCode(byte);
      } else if (byte == 0x2F && !encodeSlash) {
        buffer.writeCharCode(byte);
      } else {
        buffer.write('%');
        buffer.write(byte.toRadixString(16).toUpperCase().padLeft(2, '0'));
      }
    }
    return buffer.toString();
  }

  /// Formats [timestamp] as an `YYYYMMDDTHHMMSSZ` SigV4 date.
  static String formatAmzDate(DateTime timestamp) {
    final utc = timestamp.toUtc();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${utc.year.toString().padLeft(4, '0')}'
        '${two(utc.month)}${two(utc.day)}'
        'T${two(utc.hour)}${two(utc.minute)}${two(utc.second)}Z';
  }

  /// Builds a canonical query string: sorted by encoded key, then value.
  static String canonicalQueryString(Map<String, String> query) {
    final pairs = query.entries
        .map((entry) => MapEntry(uriEncode(entry.key), uriEncode(entry.value)))
        .toList();
    pairs.sort((a, b) {
      final byKey = a.key.compareTo(b.key);
      return byKey != 0 ? byKey : a.value.compareTo(b.value);
    });
    return pairs.map((pair) => '${pair.key}=${pair.value}').join('&');
  }

  /// Host header value including a non-default port when present.
  String get hostHeader {
    final uri = _endpointUri;
    var authority = uri.authority;
    final at = authority.lastIndexOf('@');
    if (at >= 0) {
      authority = authority.substring(at + 1);
    }
    // `dart:io` omits an explicit default port from the Host header; mirror
    // that so the signed value matches what is actually sent on the wire.
    if (uri.hasPort) {
      final defaultPort = uri.scheme == 'https'
          ? 443
          : (uri.scheme == 'http' ? 80 : null);
      final suffix = defaultPort == null ? null : ':$defaultPort';
      if (suffix != null && authority.endsWith(suffix)) {
        authority = authority.substring(0, authority.length - suffix.length);
      }
    }
    return authority;
  }

  String get _pathPrefix {
    final path = _endpointUri.path;
    if (path.isEmpty || path == '/') {
      return '';
    }
    return path.replaceAll(RegExp(r'/+$'), '');
  }

  /// Canonical URI for [key]: `/prefix/bucket/encodedKey`.
  String canonicalUri(String key) {
    final encodedBucket = uriEncode(bucket);
    final encodedKey = uriEncode(key, encodeSlash: false);
    return '$_pathPrefix/$encodedBucket/$encodedKey';
  }

  /// Builds the full request [Uri] for [key] with an optional query map.
  ///
  /// Query parameters are emitted in canonical (sorted) order so the URL and
  /// the signature always agree.
  Uri buildUri(String key, {Map<String, String>? query}) {
    final scheme = _endpointUri.scheme;
    final path = canonicalUri(key);
    final queryString = (query == null || query.isEmpty)
        ? ''
        : '?${canonicalQueryString(query)}';
    return Uri.parse('$scheme://$hostHeader$path$queryString');
  }

  static String _normalizeHeaderValue(String value) {
    return value.trim().replaceAll(RegExp(r'\s+'), ' ');
  }

  /// Builds the SigV4 canonical request.
  ///
  /// `host` is always included. Header names in [headers] are lowercased and
  /// sorted for the signed-headers list.
  String canonicalRequest({
    required String method,
    required String key,
    required String payloadHash,
    Map<String, String>? query,
    Map<String, String>? headers,
  }) {
    final normalizedHeaders = <String, String>{'host': hostHeader};
    if (headers != null) {
      headers.forEach((name, value) {
        normalizedHeaders[name.toLowerCase()] = value;
      });
    }

    final headerNames = normalizedHeaders.keys.toList()..sort();
    final canonicalHeaders = StringBuffer();
    for (final name in headerNames) {
      canonicalHeaders
        ..write(name)
        ..write(':')
        ..write(_normalizeHeaderValue(normalizedHeaders[name]!))
        ..write('\n');
    }

    final signedHeaders = headerNames.join(';');
    final canonicalQuery = canonicalQueryString(query ?? const <String, String>{});

    return <String>[
      method.toUpperCase(),
      canonicalUri(key),
      canonicalQuery,
      canonicalHeaders.toString(),
      signedHeaders,
      payloadHash,
    ].join('\n');
  }

  List<int> _signingKey(String dateStamp) {
    final kDate = Hmac(sha256, utf8.encode('AWS4$secretAccessKey'))
        .convert(utf8.encode(dateStamp))
        .bytes;
    final kRegion =
        Hmac(sha256, kDate).convert(utf8.encode(region)).bytes;
    final kService =
        Hmac(sha256, kRegion).convert(utf8.encode(service)).bytes;
    return Hmac(sha256, kService).convert(utf8.encode('aws4_request')).bytes;
  }

  /// Signs a request and returns the headers that must be sent.
  ///
  /// The returned map contains `host`, `x-amz-date`, `x-amz-content-sha256`
  /// and `authorization`, plus any caller-supplied [headers].
  Map<String, String> signHeaders({
    required String method,
    required String key,
    String? payloadHash,
    Map<String, String>? query,
    Map<String, String>? headers,
    DateTime? timestamp,
  }) {
    final now = (timestamp ?? _clock()).toUtc();
    final amzDate = formatAmzDate(now);
    final dateStamp = amzDate.substring(0, 8);
    final contentHash = payloadHash ?? emptyPayloadHash;
    final scope = '$dateStamp/$region/$service/aws4_request';

    final signedHeaderValues = <String, String>{
      'host': hostHeader,
      'x-amz-content-sha256': contentHash,
      'x-amz-date': amzDate,
    };
    if (headers != null) {
      headers.forEach((name, value) {
        signedHeaderValues[name.toLowerCase()] = value;
      });
    }

    final request = canonicalRequest(
      method: method,
      key: key,
      payloadHash: contentHash,
      query: query,
      headers: signedHeaderValues,
    );

    final stringToSign = 'AWS4-HMAC-SHA256\n'
        '$amzDate\n'
        '$scope\n'
        '${sha256.convert(utf8.encode(request))}';

    final signature = Hmac(sha256, _signingKey(dateStamp))
        .convert(utf8.encode(stringToSign))
        .toString();

    final signedHeaders = (signedHeaderValues.keys.toList()..sort()).join(';');
    final authorization = 'AWS4-HMAC-SHA256 '
        'Credential=$accessKeyId/$scope, '
        'SignedHeaders=$signedHeaders, '
        'Signature=$signature';

    return <String, String>{
      'host': hostHeader,
      'x-amz-date': amzDate,
      'x-amz-content-sha256': contentHash,
      'authorization': authorization,
      ...?headers,
    };
  }

  /// Generates a SigV4 query-string presigned `GET` URL for [key].
  ///
  /// The payload hash is [unsignedPayload] and only `host` is signed, which is
  /// exactly what `libmpv` needs to stream the object directly.
  Uri presignGetUrl(
    String key, {
    Duration expires = const Duration(hours: 2),
    DateTime? timestamp,
    Map<String, String>? query,
  }) {
    final now = (timestamp ?? _clock()).toUtc();
    final amzDate = formatAmzDate(now);
    final dateStamp = amzDate.substring(0, 8);
    final scope = '$dateStamp/$region/$service/aws4_request';
    final expiresSeconds = expires.inSeconds.clamp(1, 604800);

    final params = <String, String>{
      'X-Amz-Algorithm': 'AWS4-HMAC-SHA256',
      'X-Amz-Credential': '$accessKeyId/$scope',
      'X-Amz-Date': amzDate,
      'X-Amz-Expires': '$expiresSeconds',
      'X-Amz-SignedHeaders': 'host',
      ...?query,
    };

    final request = canonicalRequest(
      method: 'GET',
      key: key,
      payloadHash: unsignedPayload,
      query: params,
    );

    final stringToSign = 'AWS4-HMAC-SHA256\n'
        '$amzDate\n'
        '$scope\n'
        '${sha256.convert(utf8.encode(request))}';

    final signature = Hmac(sha256, _signingKey(dateStamp))
        .convert(utf8.encode(stringToSign))
        .toString();

    final finalQuery = <String, String>{
      ...params,
      'X-Amz-Signature': signature,
    };

    final scheme = _endpointUri.scheme;
    final path = canonicalUri(key);
    return Uri.parse(
      '$scheme://$hostHeader$path?${canonicalQueryString(finalQuery)}',
    );
  }
}
