/// Immutable connection settings for a Medea Hub Server.
///
/// Held in `flutter_secure_storage` alongside (but separate from) [S3Config]
/// so a device can keep a Raw S3 profile and a server connection independently.
class MedeaServerConfig {
  MedeaServerConfig({
    required String serverUrl,
    required this.username,
    required this.role,
    required this.token,
    this.userId,
  }) : serverUrl = normalizeServerUrl(serverUrl);

  /// Base URL of the server without a trailing slash, e.g.
  /// `https://media.example.com`. A `/api` suffix is stripped so callers can
  /// append endpoint paths directly.
  final String serverUrl;

  /// Username of the signed-in account.
  final String username;

  /// Role reported by the server (`admin` or `user`).
  final String role;

  /// JWT bearer token issued at login.
  final String token;

  /// Stable user id assigned by the server, when known.
  final String? userId;

  /// Whether this configuration has enough to talk to the server.
  bool get isValid =>
      serverUrl.isNotEmpty && token.isNotEmpty && username.isNotEmpty;

  /// Whether the signed-in account has admin privileges.
  bool get isAdmin => role == 'admin';

  /// Trims whitespace, adds a scheme when missing, strips trailing slashes and
  /// a trailing `/api` segment.
  static String normalizeServerUrl(String raw) {
    var value = raw.trim();
    if (value.isEmpty) {
      return '';
    }
    if (!value.startsWith('http://') && !value.startsWith('https://')) {
      value = 'https://$value';
    }
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    if (value.endsWith('/api')) {
      value = value.substring(0, value.length - 4);
    }
    return value;
  }

  MedeaServerConfig copyWith({
    String? serverUrl,
    String? username,
    String? role,
    String? token,
    String? userId,
  }) {
    return MedeaServerConfig(
      serverUrl: serverUrl ?? this.serverUrl,
      username: username ?? this.username,
      role: role ?? this.role,
      token: token ?? this.token,
      userId: userId ?? this.userId,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'serverUrl': serverUrl,
      'username': username,
      'role': role,
      'token': token,
      'userId': userId,
    };
  }

  factory MedeaServerConfig.fromJson(Map<String, dynamic> json) {
    final userId = json['userId']?.toString();
    return MedeaServerConfig(
      serverUrl: json['serverUrl']?.toString() ?? '',
      username: json['username']?.toString() ?? '',
      role: json['role']?.toString() ?? 'user',
      token: json['token']?.toString() ?? '',
      userId: (userId == null || userId.isEmpty) ? null : userId,
    );
  }

  @override
  String toString() {
    return 'MedeaServerConfig(serverUrl: $serverUrl, username: $username, '
        'role: $role, token: ***)';
  }
}
