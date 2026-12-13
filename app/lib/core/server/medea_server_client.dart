import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../catalog/catalog_models.dart';
import '../metadata/metadata_models.dart';
import '../sources/source_models.dart';
import 'medea_server_config.dart';

/// Error raised when a Medea Hub Server request fails or returns an unexpected
/// payload.
class MedeaServerException implements Exception {
  MedeaServerException(this.message, {this.statusCode});

  /// Human-readable description of the failure.
  final String message;

  /// HTTP status code when the failure came from a response.
  final int? statusCode;

  @override
  String toString() {
    final code = statusCode == null ? '' : ' ($statusCode)';
    return 'MedeaServerException$code: $message';
  }
}

/// Result of probing `/api/health`.
class ServerHealth {
  const ServerHealth({required this.ok, required this.needsSetup});

  /// Whether the server reported itself healthy.
  final bool ok;

  /// Whether the server has no users yet and therefore needs first-run setup.
  final bool needsSetup;
}

/// A single storage node's usage counters as reported by
/// `GET /api/storages/stats`.
class ServerStorageStat {
  const ServerStorageStat({
    required this.storageId,
    required this.name,
    required this.type,
    this.usedBytes = 0,
    this.maxStorageBytes,
    this.itemCount = 0,
    this.episodeCount = 0,
  });

  final String storageId;
  final String name;
  final String type;
  final int usedBytes;
  final int? maxStorageBytes;
  final int itemCount;
  final int episodeCount;

  factory ServerStorageStat.fromJson(Map<String, dynamic> json) {
    final max = _asInt(json['maxStorageBytes']);
    return ServerStorageStat(
      storageId: json['storageId']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      type: json['type']?.toString() ?? '',
      usedBytes: _asInt(json['usedBytes']) ?? 0,
      maxStorageBytes: (max == null || max <= 0) ? null : max,
      itemCount: _asInt(json['itemCount']) ?? 0,
      episodeCount: _asInt(json['episodeCount']) ?? 0,
    );
  }
}

/// Result of a presigned upload request.
class PresignedUpload {
  const PresignedUpload({
    required this.url,
    required this.method,
    this.headers = const <String, String>{},
  });

  final Uri url;
  final String method;

  /// Extra headers the client must send with the upload. Azure Blob, for
  /// example, requires `x-ms-blob-type: BlockBlob` on a `PUT`.
  final Map<String, String> headers;
}

/// A storage node registered on the server, as returned by
/// `GET /api/admin/storages` (the secret key is never returned).
class ServerStorageNode {
  const ServerStorageNode({
    required this.id,
    required this.name,
    this.type = 's3',
    this.endpoint = '',
    this.bucket = '',
    this.region = 'garage',
    this.accessKey = '',
    this.pathStyle = true,
    this.maxStorageBytes,
    this.createdAt,
  });

  final String id;
  final String name;
  final String type;
  final String endpoint;
  final String bucket;
  final String region;
  final String accessKey;
  final bool pathStyle;
  final int? maxStorageBytes;
  final String? createdAt;

  factory ServerStorageNode.fromJson(Map<String, dynamic> json) {
    final max = _asInt(json['maxStorageBytes']);
    return ServerStorageNode(
      id: json['id']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      type: json['type']?.toString() ?? 's3',
      endpoint: json['endpoint']?.toString() ?? '',
      bucket: json['bucket']?.toString() ?? '',
      region: json['region']?.toString() ?? 'garage',
      accessKey: json['accessKey']?.toString() ?? '',
      pathStyle: json['pathStyle'] != false,
      maxStorageBytes: (max == null || max <= 0) ? null : max,
      createdAt: json['createdAt']?.toString(),
    );
  }
}

/// An account registered on the server, as returned by
/// `GET /api/admin/users`.
class ServerUser {
  const ServerUser({
    required this.id,
    required this.username,
    required this.role,
    this.createdAt,
    this.restrictStorages = false,
    this.storageIds = const <String>[],
  });

  final String id;
  final String username;
  final String role;
  final String? createdAt;

  /// Whether this account is limited to [storageIds] rather than every storage
  /// node. Only meaningful for non-admin users.
  final bool restrictStorages;

  /// Storage node ids this account may reach when [restrictStorages] is true.
  final List<String> storageIds;

  /// Whether this account has admin privileges.
  bool get isAdmin => role == 'admin';

  factory ServerUser.fromJson(Map<String, dynamic> json) => ServerUser(
    id: json['id']?.toString() ?? '',
    username: json['username']?.toString() ?? '',
    role: json['role']?.toString() ?? 'user',
    createdAt: json['createdAt']?.toString(),
    restrictStorages: json['restrictStorages'] == true,
    storageIds: <String>[
      for (final id in (json['storageIds'] as List?) ?? const <dynamic>[])
        if (id != null) id.toString(),
    ],
  );
}

/// Thin client for the Medea Hub Server REST API.
///
/// The client talks to a single server at a time. It starts unauthenticated so
/// [checkHealth], [login] and [setupAdmin] can run before a token exists; once a
/// [MedeaServerConfig] is set, the authenticated endpoints ([fetchCatalog],
/// [getStreamUrl], [fetchProgress], [upsertProgress]) attach the bearer token.
///
/// All media bytes flow directly between the device and S3/Garage — this client
/// only ever exchanges JSON and presigned URLs.
class MedeaServerClient {
  MedeaServerClient({this.config, http.Client? httpClient})
      : _http = httpClient ?? http.Client();

  final http.Client _http;

  /// The active connection, or `null` before login.
  MedeaServerConfig? config;

  /// Whether a usable token is present.
  bool get isConnected => config?.isValid ?? false;

  /// Replaces the active connection (e.g. after a successful login).
  void updateConfig(MedeaServerConfig value) {
    config = value;
  }

  /// Clears the connection (sign-out).
  void clearConfig() {
    config = null;
  }

  /// Releases the underlying HTTP client.
  void dispose() {
    _http.close();
  }

  // ---------------------------------------------------------------------------
  // Auth
  // ---------------------------------------------------------------------------

  /// Probes `GET /api/health`, returning whether the server is up and whether it
  /// still needs first-run setup.
  Future<ServerHealth> checkHealth(String serverUrl) async {
    final response = await _http.get(_uri(serverUrl, '/api/health'));
    if (response.statusCode != 200) {
      throw _errorFrom(response, 'Health check failed');
    }
    final json = _decodeObject(response);
    return ServerHealth(
      ok: json['status']?.toString() == 'ok',
      needsSetup: json['needsSetup'] == true,
    );
  }

  /// Creates the initial admin account, then signs in and returns the resulting
  /// connection.
  ///
  /// `/api/auth/setup` returns the created user but no token, so this method
  /// performs a follow-up [login].
  Future<MedeaServerConfig> setupAdmin(
    String serverUrl,
    String username,
    String password,
  ) async {
    final response = await _http.post(
      _uri(serverUrl, '/api/auth/setup'),
      headers: _jsonHeaders(),
      body: jsonEncode(<String, dynamic>{
        'username': username,
        'password': password,
      }),
    );
    if (response.statusCode != 201) {
      throw _errorFrom(response, 'Admin setup failed');
    }
    return login(serverUrl, username, password);
  }

  /// Signs in and returns the resulting connection (also stored internally).
  Future<MedeaServerConfig> login(
    String serverUrl,
    String username,
    String password,
  ) async {
    final response = await _http.post(
      _uri(serverUrl, '/api/auth/login'),
      headers: _jsonHeaders(),
      body: jsonEncode(<String, dynamic>{
        'username': username,
        'password': password,
      }),
    );
    if (response.statusCode != 200) {
      throw _errorFrom(response, 'Login failed');
    }
    final json = _decodeObject(response);
    final token = json['token']?.toString() ?? '';
    if (token.isEmpty) {
      throw MedeaServerException('Login response did not include a token.');
    }
    final user = json['user'];
    final userMap = user is Map ? Map<String, dynamic>.from(user) : null;
    final role = userMap?['role']?.toString() ?? 'user';
    final resolvedName =
        userMap?['username']?.toString() ?? username;
    final userId = userMap?['id']?.toString();

    final connection = MedeaServerConfig(
      serverUrl: serverUrl,
      username: resolvedName,
      role: role,
      token: token,
      userId: (userId == null || userId.isEmpty) ? null : userId,
    );
    config = connection;
    return connection;
  }

  // ---------------------------------------------------------------------------
  // Catalog
  // ---------------------------------------------------------------------------

  /// Fetches `/api/catalog` and normalizes it for the client.
  ///
  /// Every item is tagged [MediaSourceType.medeaServer] (the server reports its
  /// own storage as `rawS3`) and carries its `storageId`, `posterUrl` and
  /// `backdropUrl` so playback and images resolve through the server.
  Future<MediaCatalog> fetchCatalog({String? sourceId}) async {
    final response = await _getAuth('/api/catalog');
    final json = _decodeObject(response);
    final catalog = MediaCatalog.fromJson(json);
    final tagged = catalog.items
        .map(
          (item) => item.copyWith(
            sourceType: MediaSourceType.medeaServer,
            sourceId: sourceId ?? item.sourceId,
          ),
        )
        .toList(growable: false);
    return catalog.copyWith(items: tagged);
  }

  /// Searches the server-side metadata proxy at `/api/metadata/search`.
  ///
  /// The server fans out to its own TMDB/AniList integrations; the client falls
  /// back to the global [IntegrationsConfig] only when this throws. Results are
  /// mapped defensively because the proxy shape may evolve.
  Future<List<MetadataSearchResult>> metadataSearch(
    String query, {
    required bool isTv,
    String? language,
    String? sourceId,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      return const <MetadataSearchResult>[];
    }
    final response = await _getAuth(
      '/api/metadata/search',
      queryParameters: <String, String>{
        'query': trimmed,
        'type': isTv ? 'tv' : 'movie',
        if (language != null && language.isNotEmpty) 'language': language,
      },
    );
    final json = _decodeObject(response);
    final raw = json['results'] ?? json['items'];
    if (raw is! List) {
      return const <MetadataSearchResult>[];
    }
    final results = <MetadataSearchResult>[];
    for (final element in raw) {
      if (element is! Map) {
        continue;
      }
      final mapped = _metadataResultFromJson(
        Map<String, dynamic>.from(element),
      );
      if (mapped != null) {
        results.add(mapped);
      }
    }
    return results;
  }

  /// Creates or replaces a catalog item through `POST /api/catalog/items`.
  ///
  /// Only admin accounts may edit metadata; the server enforces the role and
  /// rejects the request otherwise.
  Future<void> saveCatalogItem(MediaItem item, {String? sourceId}) async {
    final cfg = _requireConfig();
    final response = await _http.post(
      _uri(cfg.serverUrl, '/api/catalog/items'),
      headers: _authHeaders(json: true),
      body: jsonEncode(item.toJson()),
    );
    if (response.statusCode != 200 && response.statusCode != 201) {
      throw _errorFrom(response, 'Failed to save catalog item');
    }
  }

  MetadataSearchResult? _metadataResultFromJson(Map<String, dynamic> json) {
    final title = json['title']?.toString() ?? '';
    if (title.isEmpty) {
      return null;
    }
    final genres = json['genres'];
    return MetadataSearchResult(
      source: json['source']?.toString() ?? 'tmdb',
      externalId: _asInt(json['externalId'] ?? json['id']) ?? 0,
      title: title,
      originalTitle: json['originalTitle']?.toString(),
      overview: json['overview']?.toString() ?? '',
      year: _asInt(json['year']),
      rating: _asDouble(json['rating'] ?? json['voteAverage']),
      genres: genres is List
          ? genres.map((entry) => entry.toString()).toList(growable: false)
          : const <String>[],
      posterUrl: json['posterUrl']?.toString(),
      backdropUrl: json['backdropUrl']?.toString(),
    );
  }

  // ---------------------------------------------------------------------------
  // Streaming
  // ---------------------------------------------------------------------------

  /// Asks the server to mint a short-lived presigned `GET` URL for
  /// [objectKey] on [storageId].
  Future<Uri> getStreamUrl(String storageId, String objectKey) async {
    final query = <String, String>{
      'storageId': storageId,
      'key': objectKey,
    };
    final response = await _getAuth(
      '/api/stream-url',
      queryParameters: query,
    );
    final json = _decodeObject(response);
    final url = json['url']?.toString() ?? '';
    if (url.isEmpty) {
      throw MedeaServerException('Stream URL response did not include a URL.');
    }
    return Uri.parse(url);
  }

  /// Loads per-storage usage from `GET /api/storages/stats`.
  Future<List<ServerStorageStat>> fetchStorageStats() async {
    final response = await _getAuth('/api/storages/stats');
    final json = _decodeObject(response);
    final raw = json['storages'];
    if (raw is! List) {
      return const <ServerStorageStat>[];
    }
    return <ServerStorageStat>[
      for (final element in raw)
        if (element is Map)
          ServerStorageStat.fromJson(Map<String, dynamic>.from(element)),
    ];
  }

  /// Asks the server for a presigned PUT URL so the client (an admin) can upload
  /// an object straight to the backing bucket without holding credentials.
  Future<PresignedUpload> presignUpload({
    required String storageId,
    required String key,
    String contentType = 'application/octet-stream',
  }) async {
    final cfg = _requireConfig();
    final response = await _http.post(
      _uri(cfg.serverUrl, '/api/uploads/presign'),
      headers: _authHeaders(json: true),
      body: jsonEncode(<String, dynamic>{
        'storageId': storageId,
        'key': key,
        'contentType': contentType,
      }),
    );
    if (response.statusCode != 200) {
      throw _errorFrom(response, 'Failed to presign upload');
    }
    final json = _decodeObject(response);
    final url = json['url']?.toString() ?? '';
    if (url.isEmpty) {
      throw MedeaServerException('Presign response did not include a URL.');
    }
    final headers = <String, String>{};
    final rawHeaders = json['headers'];
    if (rawHeaders is Map) {
      rawHeaders.forEach((key, value) {
        if (key != null && value != null) {
          headers[key.toString()] = value.toString();
        }
      });
    }
    return PresignedUpload(
      url: Uri.parse(url),
      method: json['method']?.toString() ?? 'PUT',
      headers: headers,
    );
  }

  /// Streams [file] to a presigned [url] without buffering it in memory.
  ///
  /// [headers] carries any driver-mandated extras (for example Azure Blob's
  /// `x-ms-blob-type: BlockBlob`) returned by [presignUpload].
  Future<void> uploadFileToPresignedUrl(
    Uri url,
    File file, {
    String contentType = 'application/octet-stream',
    Map<String, String> headers = const <String, String>{},
    void Function(int sentBytes, int totalBytes)? onProgress,
  }) async {
    final total = await file.length();
    final request = http.StreamedRequest('PUT', url);
    request.headers['content-type'] = contentType;
    request.headers.addAll(headers);
    request.contentLength = total;
    final reader = file.openRead();
    var sent = 0;
    request.sink
        .addStream(
          reader.map((chunk) {
            sent += chunk.length;
            onProgress?.call(sent, total);
            return chunk;
          }),
        )
        .whenComplete(() {
      // Finalizing the request does not close the sink, so the body stream
      // would never end without this. `whenComplete` runs once `addStream`
      // finishes, which is when closing the sink is permitted.
      request.sink.close();
    });
    final streamed = await _http.send(request).then((response) async {
      await response.stream.drain<void>();
      return response;
    });
    if (streamed.statusCode < 200 || streamed.statusCode >= 300) {
      throw MedeaServerException(
        'Upload to presigned URL failed',
        statusCode: streamed.statusCode,
      );
    }
  }

  /// Deletes a catalog item from the server (admin only). When [deleteFiles] is
  /// true the server also removes the item's objects from its storage node.
  Future<void> deleteCatalogItem(String itemId, {bool deleteFiles = false}) async {
    final cfg = _requireConfig();
    final response = await _http.delete(
      _uri(
        cfg.serverUrl,
        '/api/catalog/items/$itemId',
        queryParameters: deleteFiles
            ? <String, String>{'deleteFiles': 'true'}
            : null,
      ),
      headers: _authHeaders(),
    );
    if (response.statusCode != 200 && response.statusCode != 204) {
      throw _errorFrom(response, 'Failed to delete catalog item');
    }
  }

  /// Deletes a single episode (admin only). When [deleteFiles] is true the
  /// server also removes the episode's file and sidecar subtitles/audio.
  Future<void> deleteEpisode(String episodeId, {bool deleteFiles = false}) async {
    final cfg = _requireConfig();
    final response = await _http.delete(
      _uri(
        cfg.serverUrl,
        '/api/catalog/episodes/$episodeId',
        queryParameters: deleteFiles
            ? <String, String>{'deleteFiles': 'true'}
            : null,
      ),
      headers: _authHeaders(),
    );
    if (response.statusCode != 200 && response.statusCode != 204) {
      throw _errorFrom(response, 'Failed to delete episode');
    }
  }

  // ---------------------------------------------------------------------------
  // Admin: storage nodes
  // ---------------------------------------------------------------------------

  /// Lists every storage node registered on the server.
  Future<List<ServerStorageNode>> listStorages() async {
    final response = await _getAuth('/api/admin/storages');
    final json = _decodeObject(response);
    final raw = json['storages'];
    if (raw is! List) {
      return const <ServerStorageNode>[];
    }
    return <ServerStorageNode>[
      for (final element in raw)
        if (element is Map)
          ServerStorageNode.fromJson(Map<String, dynamic>.from(element)),
    ];
  }

  /// Creates (or updates, when [id] is provided) a storage node.
  Future<ServerStorageNode> createStorage({
    String? id,
    required String name,
    required String endpoint,
    String type = 's3',
    String bucket = '',
    String region = 'garage',
    String accessKey = '',
    String secretKey = '',
    bool pathStyle = true,
    int? maxStorageBytes,
  }) async {
    final cfg = _requireConfig();
    final response = await _http.post(
      _uri(cfg.serverUrl, '/api/admin/storages'),
      headers: _authHeaders(json: true),
      body: jsonEncode(<String, dynamic>{
        if (id != null && id.isNotEmpty) 'id': id,
        'name': name,
        'type': type,
        'endpoint': endpoint,
        'bucket': bucket,
        'region': region,
        'accessKey': accessKey,
        'secretKey': secretKey,
        'pathStyle': pathStyle,
        if (maxStorageBytes != null && maxStorageBytes > 0)
          'maxStorageBytes': maxStorageBytes,
      }),
    );
    if (response.statusCode != 200 && response.statusCode != 201) {
      throw _errorFrom(response, 'Failed to save storage node');
    }
    final json = _decodeObject(response);
    final storage = json['storage'];
    if (storage is Map) {
      return ServerStorageNode.fromJson(Map<String, dynamic>.from(storage));
    }
    return ServerStorageNode(
      id: id ?? '',
      name: name,
      type: type,
      endpoint: endpoint,
      bucket: bucket,
      region: region,
      accessKey: accessKey,
      pathStyle: pathStyle,
      maxStorageBytes: maxStorageBytes,
    );
  }

  /// Deletes the storage node with [storageId].
  Future<void> deleteStorage(String storageId) async {
    final cfg = _requireConfig();
    final response = await _http.delete(
      _uri(
        cfg.serverUrl,
        '/api/admin/storages',
        queryParameters: <String, String>{'id': storageId},
      ),
      headers: _authHeaders(),
    );
    if (response.statusCode != 200 && response.statusCode != 204) {
      throw _errorFrom(response, 'Failed to delete storage node');
    }
  }

  // ---------------------------------------------------------------------------
  // Admin: users
  // ---------------------------------------------------------------------------

  /// Lists every account registered on the server.
  Future<List<ServerUser>> listUsers() async {
    final response = await _getAuth('/api/admin/users');
    final json = _decodeObject(response);
    final raw = json['users'];
    if (raw is! List) {
      return const <ServerUser>[];
    }
    return <ServerUser>[
      for (final element in raw)
        if (element is Map)
          ServerUser.fromJson(Map<String, dynamic>.from(element)),
    ];
  }

  /// Creates a user account with the given [role] (`user` or `admin`).
  Future<ServerUser> createUser({
    required String username,
    required String password,
    String role = 'user',
  }) async {
    final cfg = _requireConfig();
    final response = await _http.post(
      _uri(cfg.serverUrl, '/api/admin/users'),
      headers: _authHeaders(json: true),
      body: jsonEncode(<String, dynamic>{
        'username': username,
        'password': password,
        'role': role,
      }),
    );
    if (response.statusCode != 200 && response.statusCode != 201) {
      throw _errorFrom(response, 'Failed to create user');
    }
    return ServerUser.fromJson(_decodeObject(response));
  }

  /// Updates which storage nodes a non-admin user may access.
  ///
  /// Sends `PUT /api/admin/users/{id}/storages` with
  /// `{restrictStorages, storageIds}`. When [restrictStorages] is false the
  /// user may reach every storage node; otherwise only [storageIds] are
  /// allowed (an empty list intentionally grants none).
  Future<void> updateUserStorageAccess(
    String userId, {
    required bool restrictStorages,
    required List<String> storageIds,
  }) async {
    final cfg = _requireConfig();
    final response = await _http.put(
      _uri(cfg.serverUrl, '/api/admin/users/$userId/storages'),
      headers: _authHeaders(json: true),
      body: jsonEncode(<String, dynamic>{
        'restrictStorages': restrictStorages,
        'storageIds': storageIds,
      }),
    );
    if (response.statusCode != 200 && response.statusCode != 204) {
      throw _errorFrom(response, 'Failed to update storage access');
    }
  }

  /// Deletes the account with [userId].
  Future<void> deleteUser(String userId) async {
    final cfg = _requireConfig();
    final response = await _http.delete(
      _uri(
        cfg.serverUrl,
        '/api/admin/users',
        queryParameters: <String, String>{'id': userId},
      ),
      headers: _authHeaders(),
    );
    if (response.statusCode != 200 && response.statusCode != 204) {
      throw _errorFrom(response, 'Failed to delete user');
    }
  }

  // ---------------------------------------------------------------------------
  // Progress
  // ---------------------------------------------------------------------------

  /// Loads the signed-in user's watch progress map.
  Future<ProgressStore> fetchProgress() async {
    final response = await _getAuth('/api/progress');
    return ProgressStore.fromJson(_decodeObject(response));
  }

  /// Pushes a single progress update. The server applies Last-Write-Wins per
  /// `(user, item)` using the entry's `updatedAt` timestamp.
  Future<void> upsertProgress(WatchProgress progress) async {
    await _postProgress(progress.toJson());
  }

  /// Pushes several progress updates in one request.
  Future<void> upsertProgressBatch(Iterable<WatchProgress> progress) async {
    final list = progress.map((entry) => entry.toJson()).toList();
    if (list.isEmpty) {
      return;
    }
    await _postProgress(list);
  }

  Future<void> _postProgress(Object body) async {
    final cfg = _requireConfig();
    final response = await _http.post(
      _uri(cfg.serverUrl, '/api/progress'),
      headers: _authHeaders(json: true),
      body: jsonEncode(body),
    );
    if (response.statusCode != 200) {
      throw _errorFrom(response, 'Failed to save progress');
    }
  }

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  MedeaServerConfig _requireConfig() {
    final cfg = config;
    if (cfg == null || !cfg.isValid) {
      throw MedeaServerException('Not connected to a Medea server.');
    }
    return cfg;
  }

  Future<http.Response> _getAuth(
    String path, {
    Map<String, String>? queryParameters,
  }) async {
    final cfg = _requireConfig();
    final response = await _http.get(
      _uri(cfg.serverUrl, path, queryParameters: queryParameters),
      headers: _authHeaders(),
    );
    if (response.statusCode != 200) {
      throw _errorFrom(response, 'Request failed');
    }
    return response;
  }

  Map<String, String> _authHeaders({bool json = false}) {
    final cfg = _requireConfig();
    return <String, String>{
      'Authorization': 'Bearer ${cfg.token}',
      if (json) 'Content-Type': 'application/json',
    };
  }

  static Map<String, String> _jsonHeaders() {
    return <String, String>{'Content-Type': 'application/json'};
  }

  Uri _uri(
    String serverUrl,
    String path, {
    Map<String, String>? queryParameters,
  }) {
    final base = MedeaServerConfig.normalizeServerUrl(serverUrl);
    final uri = Uri.parse('$base$path');
    if (queryParameters == null || queryParameters.isEmpty) {
      return uri;
    }
    return uri.replace(queryParameters: queryParameters);
  }

  Map<String, dynamic> _decodeObject(http.Response response) {
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(response.bodyBytes));
    } catch (error) {
      throw MedeaServerException(
        'Server returned a malformed response.',
        statusCode: response.statusCode,
      );
    }
    if (decoded is! Map) {
      throw MedeaServerException(
        'Server returned an unexpected response shape.',
        statusCode: response.statusCode,
      );
    }
    return Map<String, dynamic>.from(decoded);
  }

  MedeaServerException _errorFrom(http.Response response, String fallback) {
    var message = fallback;
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map && decoded['error'] != null) {
        message = decoded['error'].toString();
      }
    } catch (_) {
      // Non-JSON error body; keep the fallback message.
    }
    return MedeaServerException(message, statusCode: response.statusCode);
  }
}

/// Coerces [value] to an [int] when possible.
int? _asInt(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  return int.tryParse(value?.toString() ?? '');
}

/// Coerces [value] to a [double] when possible.
double? _asDouble(Object? value) {
  if (value is num) {
    return value.toDouble();
  }
  return double.tryParse(value?.toString() ?? '');
}
