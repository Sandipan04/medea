import 'package:flutter_test/flutter_test.dart';
import 'package:medea/core/s3/sigv4_signer.dart';

void main() {
  SigV4Signer buildSigner({
    String endpoint = 'https://example.com',
    String bucket = 'my-bucket',
  }) {
    return SigV4Signer(
      endpoint: endpoint,
      bucket: bucket,
      region: 'garage',
      accessKeyId: 'AKIDEXAMPLE',
      secretAccessKey: 'wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY',
    );
  }

  group('RFC 3986 path encoding', () {
    test('encodes spaces and parentheses', () {
      expect(
        SigV4Signer.uriEncode('my file (1).mkv'),
        'my%20file%20%281%29.mkv',
      );
    });

    test('encodes every reserved punctuation character', () {
      expect(SigV4Signer.uriEncode("!*'()"), '%21%2A%27%28%29');
      expect(SigV4Signer.uriEncode('%'), '%25');
      expect(SigV4Signer.uriEncode('a+b&c=d?e#f'), 'a%2Bb%26c%3Dd%3Fe%23f');
    });

    test('preserves unreserved characters', () {
      expect(SigV4Signer.uriEncode('AZaz09-_.~'), 'AZaz09-_.~');
    });

    test('encodes unicode as UTF-8 percent triplets', () {
      expect(
        SigV4Signer.uriEncode('café/日本語.mkv', encodeSlash: false),
        'caf%C3%A9/%E6%97%A5%E6%9C%AC%E8%AA%9E.mkv',
      );
    });

    test('preserves nested slashes when encodeSlash is false', () {
      expect(
        SigV4Signer.uriEncode('a/b/c d.txt', encodeSlash: false),
        'a/b/c%20d.txt',
      );
      expect(SigV4Signer.uriEncode('a/b'), 'a%2Fb');
    });

    test('buildUri keeps path-style addressing and encoding', () {
      final signer = buildSigner(endpoint: 'https://example.com/');
      final uri = signer.buildUri('folder/a b (1).mkv');
      expect(
        uri.toString(),
        'https://example.com/my-bucket/folder/a%20b%20%281%29.mkv',
      );
    });

    test('canonical query sorts by encoded key and encodes values', () {
      expect(
        SigV4Signer.canonicalQueryString(
          <String, String>{'b': '2', 'a': '1', 'uploads': ''},
        ),
        'a=1&b=2&uploads=',
      );
      expect(
        SigV4Signer.canonicalQueryString(<String, String>{'a': 'x y'}),
        'a=x%20y',
      );
    });

    test('host header omits default ports and keeps custom ones', () {
      expect(
        buildSigner(endpoint: 'https://example.com:443').hostHeader,
        'example.com',
      );
      expect(
        buildSigner(endpoint: 'https://example.com:8443').hostHeader,
        'example.com:8443',
      );
      expect(
        buildSigner(endpoint: 'http://example.com:80').hostHeader,
        'example.com',
      );
    });
  });

  group('SigV4 canonical request and signature', () {
    final fixed = DateTime.utc(2026, 1, 1, 0, 0, 0);
    final signer = buildSigner();
    final payloadBytes = <int>[123, 34, 112, 105, 110, 103, 34, 58, 49, 125];
    final payloadHash = SigV4Signer.hashPayload(payloadBytes);

    test('builds the expected canonical request', () {
      final canonical = signer.canonicalRequest(
        method: 'PUT',
        key: 'meta/test.json',
        payloadHash: payloadHash,
        headers: <String, String>{
          'x-amz-content-sha256': payloadHash,
          'x-amz-date': '20260101T000000Z',
        },
      );

      final expected = <String>[
        'PUT',
        '/my-bucket/meta/test.json',
        '',
        'host:example.com\n'
            'x-amz-content-sha256:$payloadHash\n'
            'x-amz-date:20260101T000000Z\n',
        'host;x-amz-content-sha256;x-amz-date',
        payloadHash,
      ].join('\n');

      expect(canonical, expected);
    });

    test('signHeaders is deterministic for a fixed timestamp', () {
      final first = signer.signHeaders(
        method: 'PUT',
        key: 'meta/test.json',
        payloadHash: payloadHash,
        timestamp: fixed,
      );
      final second = signer.signHeaders(
        method: 'PUT',
        key: 'meta/test.json',
        payloadHash: payloadHash,
        timestamp: fixed,
      );

      expect(first['x-amz-date'], '20260101T000000Z');
      expect(first['x-amz-content-sha256'], payloadHash);
      expect(first['host'], 'example.com');
      expect(
        first['authorization'],
        startsWith(
          'AWS4-HMAC-SHA256 '
          'Credential=AKIDEXAMPLE/20260101/garage/s3/aws4_request, '
          'SignedHeaders=host;x-amz-content-sha256;x-amz-date, '
          'Signature=',
        ),
      );

      final signature = first['authorization']!.split('Signature=').last;
      expect(RegExp(r'^[0-9a-f]{64}$').hasMatch(signature), isTrue);
      // Independently verified against a Python HMAC-SHA256 reference.
      expect(
        signature,
        'bbfd1e2385b4f8930c5ad79d671b8b8d7aed871c0ef3f17574894a8f2932ccb3',
      );
      expect(second['authorization'], first['authorization']);
    });

    test('signature changes when the object key changes', () {
      final a = signer.signHeaders(
        method: 'GET',
        key: 'a.txt',
        timestamp: fixed,
      );
      final b = signer.signHeaders(
        method: 'GET',
        key: 'b.txt',
        timestamp: fixed,
      );
      expect(a['authorization'], isNot(equals(b['authorization'])));
    });
  });

  group('Presigned GET URL', () {
    final fixed = DateTime.utc(2026, 1, 1, 0, 0, 0);
    final signer = buildSigner();

    test('contains all required SigV4 query parameters', () {
      final uri = signer.presignGetUrl(
        'folder/movie.mkv',
        expires: const Duration(minutes: 30),
        timestamp: fixed,
      );

      expect(uri.scheme, 'https');
      expect(uri.host, 'example.com');
      expect(uri.path, '/my-bucket/folder/movie.mkv');

      final query = uri.queryParameters;
      expect(query['X-Amz-Algorithm'], 'AWS4-HMAC-SHA256');
      expect(
        query['X-Amz-Credential'],
        'AKIDEXAMPLE/20260101/garage/s3/aws4_request',
      );
      expect(query['X-Amz-Date'], '20260101T000000Z');
      expect(query['X-Amz-Expires'], '1800');
      expect(query['X-Amz-SignedHeaders'], 'host');
      expect(query['X-Amz-Signature'], isNotNull);
      expect(query['X-Amz-Signature']!.length, 64);
      // Independently verified against a Python HMAC-SHA256 reference.
      expect(
        query['X-Amz-Signature'],
        'b609260966fe1fae8f2249c4305782d4626a58c64ca547e07d31ad1ad5e2b0f3',
      );
      expect(query.containsKey('X-Amz-Signature'), isTrue);
    });

    test('is deterministic for a fixed timestamp', () {
      final first = signer.presignGetUrl(
        'folder/movie.mkv',
        timestamp: fixed,
      );
      final second = signer.presignGetUrl(
        'folder/movie.mkv',
        timestamp: fixed,
      );
      expect(first.toString(), second.toString());
    });

    test('defaults to a two hour expiry', () {
      final uri = signer.presignGetUrl('movie.mkv', timestamp: fixed);
      expect(uri.queryParameters['X-Amz-Expires'], '${2 * 60 * 60}');
    });
  });
}
