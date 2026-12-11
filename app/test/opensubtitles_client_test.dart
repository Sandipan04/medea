import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:medea/core/metadata/opensubtitles_client.dart';

http.Response _jsonResponse(Object payload, {int status = 200}) {
  return http.Response.bytes(
    utf8.encode(jsonEncode(payload)),
    status,
    headers: <String, String>{
      'content-type': 'application/json; charset=utf-8',
    },
  );
}

void main() {
  group('OpenSubtitlesClient.searchSubtitles', () {
    test('parses results and sends the required headers and query', () async {
      final client = OpenSubtitlesClient(
        apiKey: 'test-key',
        httpClient: MockClient((request) async {
          expect(request.method, 'GET');
          expect(request.url.host, 'api.opensubtitles.com');
          expect(request.url.path, endsWith('/subtitles'));
          expect(request.headers['Api-Key'], 'test-key');
          expect(request.headers['User-Agent'], 'Medea v1.1.0');
          expect(request.headers['Accept'], 'application/json');

          final query = request.url.queryParameters;
          expect(query['query'], 'Severance');
          expect(query['languages'], 'en');
          expect(query['season_number'], '1');
          expect(query['episode_number'], '2');

          return _jsonResponse(<String, dynamic>{
            'total_count': 2,
            'data': <dynamic>[
              <String, dynamic>{
                'id': 'abc',
                'attributes': <String, dynamic>{
                  'language': 'en',
                  'download_count': 4210,
                  'hearing_impaired': false,
                  'fps': 23.976,
                  'files': <dynamic>[
                    <String, dynamic>{
                      'file_id': 101,
                      'file_name': 'Severance.S01E02.en.srt',
                    },
                  ],
                },
              },
              <String, dynamic>{
                'id': 'def',
                'attributes': <String, dynamic>{
                  'language': 'en',
                  'download_count': 77,
                  'hearing_impaired': true,
                  'fps': null,
                  'files': <dynamic>[
                    <String, dynamic>{
                      'file_id': 202,
                      'file_name': 'Severance.S01E02.en.SDH.ass',
                    },
                  ],
                },
              },
            ],
          });
        }),
      );

      final results = await client.searchSubtitles(
        query: 'Severance',
        language: 'en',
        season: 1,
        episode: 2,
      );

      expect(results, hasLength(2));
      final first = results.first;
      expect(first.fileId, 101);
      expect(first.fileName, 'Severance.S01E02.en.srt');
      expect(first.language, 'en');
      expect(first.downloadCount, 4210);
      expect(first.hearingImpaired, isFalse);
      expect(first.fps, closeTo(23.976, 1e-9));

      final second = results.last;
      expect(second.fileId, 202);
      expect(second.hearingImpaired, isTrue);
      expect(second.fps, isNull);

      client.dispose();
    });

    test('skips malformed entries without a usable file id', () async {
      final client = OpenSubtitlesClient(
        apiKey: 'test-key',
        httpClient: MockClient((request) async {
          return _jsonResponse(<String, dynamic>{
            'data': <dynamic>[
              <String, dynamic>{'attributes': null},
              <String, dynamic>{
                'attributes': <String, dynamic>{
                  'language': 'en',
                  'files': <dynamic>[],
                },
              },
              <String, dynamic>{
                'attributes': <String, dynamic>{
                  'language': 'fr',
                  'files': <dynamic>[
                    <String, dynamic>{'file_id': 9, 'file_name': 'ok.vtt'},
                  ],
                },
              },
            ],
          });
        }),
      );

      final results = await client.searchSubtitles(query: 'anything');
      expect(results, hasLength(1));
      expect(results.single.fileId, 9);
      expect(results.single.language, 'fr');
      client.dispose();
    });

    test('throws a helpful error without an API key', () async {
      final client = OpenSubtitlesClient(apiKey: '');
      expect(client.hasApiKey, isFalse);

      await expectLater(
        client.searchSubtitles(query: 'Dune'),
        throwsA(
          isA<OpenSubtitlesException>().having(
            (error) => error.message,
            'message',
            contains('API key'),
          ),
        ),
      );
      client.dispose();
    });

    test('surfaces API failures as OpenSubtitlesException', () async {
      final client = OpenSubtitlesClient(
        apiKey: 'test-key',
        httpClient: MockClient(
          (request) async => _jsonResponse(<String, dynamic>{}, status: 401),
        ),
      );

      await expectLater(
        client.searchSubtitles(query: 'Dune'),
        throwsA(
          isA<OpenSubtitlesException>().having(
            (error) => error.statusCode,
            'statusCode',
            401,
          ),
        ),
      );
      client.dispose();
    });
  });

  group('OpenSubtitlesClient.downloadSubtitle', () {
    test('requests a link then writes the subtitle bytes to disk', () async {
      late Map<String, dynamic> requestedBody;
      final client = OpenSubtitlesClient(
        apiKey: 'test-key',
        httpClient: MockClient((request) async {
          if (request.method == 'POST' &&
              request.url.path.endsWith('/download')) {
            expect(request.headers['Api-Key'], 'test-key');
            expect(request.headers['User-Agent'], 'Medea v1.1.0');
            expect(
              request.headers['Content-Type'],
              contains('application/json'),
            );
            requestedBody =
                jsonDecode(request.body) as Map<String, dynamic>;
            return _jsonResponse(<String, dynamic>{
              'link': 'https://files.example.com/subtitle.srt',
              'file_name': 'subtitle.srt',
            });
          }

          expect(request.method, 'GET');
          expect(request.url.toString(), 'https://files.example.com/subtitle.srt');
          return http.Response.bytes(
            utf8.encode('1\n00:00:01,000 --> 00:00:02,000\nHello\n'),
            200,
          );
        }),
      );

      final tempDir = await Directory.systemTemp.createTemp('medea_subs_');
      final savePath = '${tempDir.path}/nested/item.srt';
      try {
        await client.downloadSubtitle(fileId: 123, savePath: savePath);

        expect(requestedBody['file_id'], 123);
        final saved = File(savePath);
        expect(await saved.exists(), isTrue);
        expect(
          utf8.decode(await saved.readAsBytes()),
          contains('Hello'),
        );
      } finally {
        await tempDir.delete(recursive: true);
        client.dispose();
      }
    });

    test('throws when the download response has no link', () async {
      final client = OpenSubtitlesClient(
        apiKey: 'test-key',
        httpClient: MockClient(
          (request) async => _jsonResponse(<String, dynamic>{'file_name': 'x.srt'}),
        ),
      );

      await expectLater(
        client.downloadSubtitle(fileId: 1, savePath: '/tmp/never.srt'),
        throwsA(
          isA<OpenSubtitlesException>().having(
            (error) => error.message,
            'message',
            contains('link'),
          ),
        ),
      );
      client.dispose();
    });

    test('refuses to download without an API key', () async {
      final client = OpenSubtitlesClient(apiKey: '');
      await expectLater(
        client.downloadSubtitle(fileId: 1, savePath: '/tmp/never.srt'),
        throwsA(isA<OpenSubtitlesException>()),
      );
      client.dispose();
    });
  });
}
