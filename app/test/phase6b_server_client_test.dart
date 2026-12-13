import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:medea/core/catalog/catalog_models.dart';
import 'package:medea/core/server/medea_server_client.dart';
import 'package:medea/core/server/medea_server_config.dart';
import 'package:medea/core/sources/source_models.dart';

/// Builds a response with a JSON body and the given status code.
http.Response _json(Object body, int status) {
  return http.Response(
    jsonEncode(body),
    status,
    headers: const <String, String>{'content-type': 'application/json'},
  );
}

/// A connected client whose config points at a fixed test server.
MedeaServerClient _connectedClient(http.Client httpClient) {
  return MedeaServerClient(
    config: MedeaServerConfig(
      serverUrl: 'https://hub.example.com',
      username: 'alice',
      role: 'admin',
      token: 'test-token',
      userId: 'u1',
    ),
    httpClient: httpClient,
  );
}

void main() {
  group('checkHealth', () {
    test('reports ok and needsSetup from /api/health', () async {
      late Uri requested;
      final client = MedeaServerClient(
        httpClient: MockClient((request) async {
          requested = request.url;
          return _json(<String, dynamic>{'status': 'ok', 'needsSetup': true}, 200);
        }),
      );

      final health = await client.checkHealth('https://hub.example.com');

      expect(health.ok, isTrue);
      expect(health.needsSetup, isTrue);
      expect(requested.path, '/api/health');
      client.dispose();
    });

    test('throws MedeaServerException on a non-200 status', () async {
      final client = MedeaServerClient(
        httpClient: MockClient(
          (_) async => _json(<String, dynamic>{'error': 'boom'}, 500),
        ),
      );

      await expectLater(
        client.checkHealth('https://hub.example.com'),
        throwsA(
          isA<MedeaServerException>()
              .having((e) => e.statusCode, 'statusCode', 500)
              .having((e) => e.message, 'message', 'boom'),
        ),
      );
      client.dispose();
    });
  });

  group('login', () {
    test('parses token and user and stores the connection', () async {
      final client = MedeaServerClient(
        httpClient: MockClient((request) async {
          expect(request.method, 'POST');
          expect(request.url.path, '/api/auth/login');
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['username'], 'alice');
          expect(body['password'], 'secret123');
          return _json(<String, dynamic>{
            'token': 'jwt.token.value',
            'user': <String, dynamic>{
              'id': 'u1',
              'username': 'alice',
              'role': 'admin',
              'createdAt': '2026-01-01T00:00:00Z',
            },
          }, 200);
        }),
      );

      final config = await client.login(
        'https://hub.example.com/',
        'alice',
        'secret123',
      );

      expect(config.token, 'jwt.token.value');
      expect(config.username, 'alice');
      expect(config.role, 'admin');
      expect(config.userId, 'u1');
      expect(config.serverUrl, 'https://hub.example.com');
      expect(client.isConnected, isTrue);
      expect(client.config?.token, 'jwt.token.value');
      client.dispose();
    });

    test('surfaces a 401 as a MedeaServerException', () async {
      final client = MedeaServerClient(
        httpClient: MockClient(
          (_) async => _json(
            <String, dynamic>{'error': 'invalid credentials'},
            401,
          ),
        ),
      );

      await expectLater(
        client.login('https://hub.example.com', 'alice', 'wrong'),
        throwsA(
          isA<MedeaServerException>()
              .having((e) => e.statusCode, 'statusCode', 401)
              .having((e) => e.message, 'message', 'invalid credentials'),
        ),
      );
      expect(client.isConnected, isFalse);
      client.dispose();
    });
  });

  group('setupAdmin', () {
    test('creates the admin then logs in for a token', () async {
      final calls = <String>[];
      final client = MedeaServerClient(
        httpClient: MockClient((request) async {
          calls.add(request.url.path);
          if (request.url.path == '/api/auth/setup') {
            return _json(<String, dynamic>{
              'id': 'admin-1',
              'username': 'root',
              'role': 'admin',
              'createdAt': '2026-01-01T00:00:00Z',
            }, 201);
          }
          if (request.url.path == '/api/auth/login') {
            return _json(<String, dynamic>{
              'token': 'fresh-token',
              'user': <String, dynamic>{
                'id': 'admin-1',
                'username': 'root',
                'role': 'admin',
              },
            }, 200);
          }
          return _json(<String, dynamic>{'error': 'unexpected'}, 404);
        }),
      );

      final config = await client.setupAdmin(
        'https://hub.example.com',
        'root',
        'password123',
      );

      expect(calls, <String>['/api/auth/setup', '/api/auth/login']);
      expect(config.token, 'fresh-token');
      expect(config.role, 'admin');
      expect(config.username, 'root');
      client.dispose();
    });

    test('surfaces 409 (users already exist) as an exception', () async {
      final client = MedeaServerClient(
        httpClient: MockClient(
          (_) async =>
              _json(<String, dynamic>{'error': 'setup already complete'}, 409),
        ),
      );

      await expectLater(
        client.setupAdmin('https://hub.example.com', 'root', 'password123'),
        throwsA(
          isA<MedeaServerException>()
              .having((e) => e.statusCode, 'statusCode', 409),
        ),
      );
      client.dispose();
    });
  });

  group('fetchCatalog', () {
    test('parses items, tags them medeaServer and keeps storage/image data',
        () async {
      final client = _connectedClient(
        MockClient((request) async {
          expect(request.url.path, '/api/catalog');
          expect(
            request.headers['Authorization'],
            'Bearer test-token',
          );
          return _json(<String, dynamic>{
            'version': 1,
            'updatedAt': '2026-01-01T00:00:00Z',
            'libraries': <Object>[
              <String, dynamic>{
                'id': 'series',
                'name': 'Series',
                'type': 'series',
                'sortOrder': 1,
              },
            ],
            'items': <Object>[
              <String, dynamic>{
                'id': 'show-1',
                'libraryId': 'series',
                'type': 'series',
                'title': 'Example Show',
                'storageId': 'node-1',
                'posterKey': 'assets/posters/show-1.jpg',
                'posterUrl': 'https://s3.example.com/presigned/poster',
                'backdropUrl': 'https://s3.example.com/presigned/backdrop',
                'episodes': <Object>[
                  <String, dynamic>{
                    'id': 'ep-1',
                    'seasonNumber': 1,
                    'episodeNumber': 1,
                    'title': 'Pilot',
                    'storageKey': 'videos/show-1/s01e01.mkv',
                  },
                ],
              },
            ],
          }, 200);
        }),
      );

      final catalog = await client.fetchCatalog();

      expect(catalog.items, hasLength(1));
      final item = catalog.items.first;
      expect(item.id, 'show-1');
      expect(item.sourceType, MediaSourceType.medeaServer);
      expect(item.storageId, 'node-1');
      expect(item.posterKey, 'assets/posters/show-1.jpg');
      expect(item.posterUrl, 'https://s3.example.com/presigned/poster');
      expect(item.backdropUrl, 'https://s3.example.com/presigned/backdrop');
      expect(item.episodes, hasLength(1));
      expect(item.episodes.first.storageKey, 'videos/show-1/s01e01.mkv');
      client.dispose();
    });
  });

  group('getStreamUrl', () {
    test('requests a presigned URL and returns it as a Uri', () async {
      final client = _connectedClient(
        MockClient((request) async {
          expect(request.url.path, '/api/stream-url');
          expect(request.url.queryParameters['storageId'], 'node-1');
          expect(request.url.queryParameters['key'], 'videos/movie.mp4');
          return _json(<String, dynamic>{
            'url': 'https://s3.example.com/bucket/videos/movie.mp4?X-Amz-Signature=abc',
            'expiresIn': 3600,
          }, 200);
        }),
      );

      final uri = await client.getStreamUrl('node-1', 'videos/movie.mp4');

      expect(uri.isScheme('https'), isTrue);
      expect(uri.host, 's3.example.com');
      expect(uri.queryParameters['X-Amz-Signature'], 'abc');
      client.dispose();
    });

    test('throws MedeaServerException on 403 (non-admin/forbidden)', () async {
      final client = _connectedClient(
        MockClient(
          (_) async => _json(
            <String, dynamic>{'error': 'admin required'},
            403,
          ),
        ),
      );

      await expectLater(
        client.getStreamUrl('node-1', 'videos/movie.mp4'),
        throwsA(
          isA<MedeaServerException>()
              .having((e) => e.statusCode, 'statusCode', 403),
        ),
      );
      client.dispose();
    });
  });

  group('progress sync', () {
    test('fetchProgress parses the entries map', () async {
      final client = _connectedClient(
        MockClient((request) async {
          expect(request.url.path, '/api/progress');
          return _json(<String, dynamic>{
            'version': 1,
            'entries': <String, dynamic>{
              'movie-1': <String, dynamic>{
                'itemId': 'movie-1',
                'positionSec': 120,
                'durationSec': 6000,
                'completed': false,
                'updatedAt': '2026-01-02T00:00:00Z',
              },
            },
          }, 200);
        }),
      );

      final store = await client.fetchProgress();

      expect(store.entries, hasLength(1));
      final entry = store.entries['movie-1']!;
      expect(entry.positionSec, 120);
      expect(entry.durationSec, 6000);
      expect(entry.completed, isFalse);
      client.dispose();
    });

    test('upsertProgress POSTs the correct body shape', () async {
      late Map<String, dynamic> sentBody;
      final client = _connectedClient(
        MockClient((request) async {
          expect(request.method, 'POST');
          expect(request.url.path, '/api/progress');
          expect(request.headers['Authorization'], 'Bearer test-token');
          sentBody = jsonDecode(request.body) as Map<String, dynamic>;
          return _json(<String, dynamic>{'applied': 1, 'total': 1}, 200);
        }),
      );

      await client.upsertProgress(
        const WatchProgress(
          itemId: 'movie-1',
          positionSec: 300,
          durationSec: 7200,
          completed: false,
          updatedAt: '2026-01-03T10:00:00Z',
        ),
      );

      expect(sentBody['itemId'], 'movie-1');
      expect(sentBody['positionSec'], 300);
      expect(sentBody['durationSec'], 7200);
      expect(sentBody['completed'], isFalse);
      expect(sentBody['updatedAt'], '2026-01-03T10:00:00Z');
      client.dispose();
    });

    test('upsertProgressBatch POSTs a JSON array', () async {
      late List<dynamic> sentBody;
      final client = _connectedClient(
        MockClient((request) async {
          sentBody = jsonDecode(request.body) as List<dynamic>;
          return _json(<String, dynamic>{'applied': 2, 'total': 2}, 200);
        }),
      );

      await client.upsertProgressBatch(<WatchProgress>[
        const WatchProgress(
          itemId: 'ep-1',
          positionSec: 10,
          durationSec: 100,
          completed: false,
          updatedAt: '2026-01-03T10:00:00Z',
        ),
        const WatchProgress(
          itemId: 'ep-2',
          positionSec: 20,
          durationSec: 200,
          completed: true,
          updatedAt: '2026-01-03T10:05:00Z',
        ),
      ]);

      expect(sentBody, hasLength(2));
      expect((sentBody.first as Map<String, dynamic>)['itemId'], 'ep-1');
      expect((sentBody.last as Map<String, dynamic>)['itemId'], 'ep-2');
      client.dispose();
    });

    test('upsertProgressBatch is a no-op for an empty batch', () async {
      var called = false;
      final client = _connectedClient(
        MockClient((_) async {
          called = true;
          return _json(<String, dynamic>{}, 200);
        }),
      );

      await client.upsertProgressBatch(const <WatchProgress>[]);
      expect(called, isFalse);
      client.dispose();
    });

    test('throws when not connected', () async {
      final client = MedeaServerClient(
        httpClient: MockClient(
          (_) async => _json(<String, dynamic>{}, 200),
        ),
      );

      await expectLater(
        client.fetchProgress(),
        throwsA(isA<MedeaServerException>()),
      );
      client.dispose();
    });
  });

  group('MedeaServerConfig', () {
    test('normalizes URLs by adding a scheme and stripping /api', () {
      expect(
        MedeaServerConfig.normalizeServerUrl('hub.example.com/'),
        'https://hub.example.com',
      );
      expect(
        MedeaServerConfig.normalizeServerUrl('https://hub.example.com/api/'),
        'https://hub.example.com',
      );
      expect(
        MedeaServerConfig.normalizeServerUrl('http://localhost:8080'),
        'http://localhost:8080',
      );
    });

    test('round-trips through JSON and reports admin', () {
      final config = MedeaServerConfig(
        serverUrl: 'https://hub.example.com',
        username: 'alice',
        role: 'admin',
        token: 't',
        userId: 'u1',
      );
      final restored = MedeaServerConfig.fromJson(config.toJson());

      expect(restored.serverUrl, config.serverUrl);
      expect(restored.username, 'alice');
      expect(restored.token, 't');
      expect(restored.userId, 'u1');
      expect(restored.isAdmin, isTrue);
      expect(restored.isValid, isTrue);
    });
  });

  group('createStorage', () {
    test('sends the storage type and parses the returned node', () async {
      late Map<String, dynamic> sent;
      final client = _connectedClient(
        MockClient((request) async {
          expect(request.method, 'POST');
          expect(request.url.path, '/api/admin/storages');
          sent = jsonDecode(request.body) as Map<String, dynamic>;
          return _json(<String, dynamic>{
            'storage': <String, dynamic>{
              'id': 'node-local',
              'name': 'Local Disk',
              'type': 'local',
              'endpoint': '/var/lib/medea/media',
              'bucket': 'Local Disk',
              'region': 'local',
              'pathStyle': true,
            },
          }, 201);
        }),
      );

      final node = await client.createStorage(
        name: 'Local Disk',
        type: 'local',
        endpoint: '/var/lib/medea/media',
      );

      expect(sent['type'], 'local');
      expect(sent['endpoint'], '/var/lib/medea/media');
      expect(node.type, 'local');
      expect(node.id, 'node-local');
      client.dispose();
    });

    test('sends azure_blob credentials and container', () async {
      late Map<String, dynamic> sent;
      final client = _connectedClient(
        MockClient((request) async {
          sent = jsonDecode(request.body) as Map<String, dynamic>;
          return _json(<String, dynamic>{
            'storage': <String, dynamic>{
              'id': 'node-az',
              'name': 'Azure',
              'type': 'azure_blob',
              'endpoint': 'https://acct.blob.core.windows.net',
              'bucket': 'media',
              'region': 'azure',
              'pathStyle': false,
            },
          }, 201);
        }),
      );

      final node = await client.createStorage(
        name: 'Azure',
        type: 'azure_blob',
        endpoint: 'https://acct.blob.core.windows.net',
        bucket: 'media',
        region: 'azure',
        accessKey: 'acct',
        secretKey: 'c2VjcmV0',
        pathStyle: false,
      );

      expect(sent['type'], 'azure_blob');
      expect(sent['bucket'], 'media');
      expect(sent['accessKey'], 'acct');
      expect(sent['secretKey'], 'c2VjcmV0');
      expect(node.type, 'azure_blob');
      client.dispose();
    });
  });

  group('presignUpload', () {
    test('parses driver-mandated upload headers', () async {
      final client = _connectedClient(
        MockClient((request) async {
          expect(request.url.path, '/api/uploads/presign');
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['storageId'], 'node-az');
          expect(body['key'], 'movies/Film/file.mkv');
          return _json(<String, dynamic>{
            'url':
                'https://acct.blob.core.windows.net/media/movies/Film/file.mkv?sig=abc',
            'method': 'PUT',
            'headers': <String, dynamic>{'x-ms-blob-type': 'BlockBlob'},
          }, 200);
        }),
      );

      final presigned = await client.presignUpload(
        storageId: 'node-az',
        key: 'movies/Film/file.mkv',
      );

      expect(presigned.method, 'PUT');
      expect(presigned.headers['x-ms-blob-type'], 'BlockBlob');
      client.dispose();
    });
  });

  group('uploadFileToPresignedUrl', () {
    test('sends custom headers and body on the PUT', () async {
      final dir = await Directory.systemTemp.createTemp('medea_presign_test');
      addTearDown(() async {
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      });
      final file = File('${dir.path}/upload.bin');
      await file.writeAsBytes(<int>[1, 2, 3, 4, 5]);

      Map<String, String>? receivedHeaders;
      var receivedLength = -1;
      final client = MedeaServerClient(
        httpClient: MockClient((request) async {
          expect(request.method, 'PUT');
          receivedHeaders = request.headers;
          receivedLength = request.bodyBytes.length;
          return http.Response('', 200);
        }),
      );

      await client.uploadFileToPresignedUrl(
        Uri.parse('https://acct.blob.core.windows.net/media/x.bin?sig=abc'),
        file,
        contentType: 'video/x-matroska',
        headers: <String, String>{'x-ms-blob-type': 'BlockBlob'},
      );

      expect(receivedHeaders!['x-ms-blob-type'], 'BlockBlob');
      expect(receivedHeaders!['content-type'], 'video/x-matroska');
      expect(receivedLength, 5);
      client.dispose();
    });
  });

  group('updateUserStorageAccess', () {
    test('PUTs restrict flag and storage ids to the per-user endpoint',
        () async {
      Uri? requested;
      Map<String, dynamic>? sent;
      final client = _connectedClient(
        MockClient((request) async {
          requested = request.url;
          sent = jsonDecode(request.body) as Map<String, dynamic>;
          expect(request.method, 'PUT');
          return http.Response('', 204);
        }),
      );

      await client.updateUserStorageAccess(
        'u2',
        restrictStorages: true,
        storageIds: <String>['node-1', 'node-2'],
      );

      expect(requested!.path, '/api/admin/users/u2/storages');
      expect(sent!['restrictStorages'], isTrue);
      expect(sent!['storageIds'], <String>['node-1', 'node-2']);
      client.dispose();
    });
  });

  group('ServerUser parsing', () {
    test('reads restrictStorages and storageIds', () async {
      final client = _connectedClient(
        MockClient((request) async {
          expect(request.url.path, '/api/admin/users');
          return _json(<String, dynamic>{
            'users': <Object>[
              <String, dynamic>{
                'id': 'u2',
                'username': 'bob',
                'role': 'user',
                'restrictStorages': true,
                'storageIds': <String>['node-1'],
              },
              <String, dynamic>{
                'id': 'u1',
                'username': 'alice',
                'role': 'admin',
              },
            ],
          }, 200);
        }),
      );

      final users = await client.listUsers();

      expect(users, hasLength(2));
      expect(users.first.restrictStorages, isTrue);
      expect(users.first.storageIds, <String>['node-1']);
      expect(users.last.restrictStorages, isFalse);
      expect(users.last.storageIds, isEmpty);
      client.dispose();
    });
  });
}
