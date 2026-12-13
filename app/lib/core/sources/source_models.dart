import 'package:flutter/foundation.dart';

import '../config/s3_config.dart';
import '../server/medea_server_config.dart';

/// Where a catalog item's media actually lives.
///
/// The enum is intentionally open-ended so a future `medeaServer` source can be
/// added in Phase 6B without touching serialization call sites.
enum MediaSourceType {
  /// A file scanned from a local folder on this device.
  local,

  /// A file stored in the user's raw Garage S3 bucket and signed on-device.
  rawS3,

  /// A file served by a Medea Hub Server, with presigned URLs minted by the
  /// server so the client never holds S3 credentials.
  medeaServer,
}

/// Serializes [MediaSourceType] to its stable string form.
String mediaSourceTypeToJson(MediaSourceType type) => switch (type) {
  MediaSourceType.local => 'local',
  MediaSourceType.rawS3 => 'rawS3',
  MediaSourceType.medeaServer => 'medeaServer',
};

/// Parses a [MediaSourceType], defaulting to [MediaSourceType.rawS3] for
/// unknown or missing values (so v1.0 catalogs keep working).
MediaSourceType mediaSourceTypeFromJson(Object? value) {
  return switch (value) {
    'local' => MediaSourceType.local,
    'medeaServer' => MediaSourceType.medeaServer,
    _ => MediaSourceType.rawS3,
  };
}

/// Configuration for the zero-setup local media source: one or more folders on
/// disk that are scanned recursively for video files.
@immutable
class LocalSourceConfig {
  const LocalSourceConfig({this.directories = const <String>[]});

  /// Absolute (or platform-readable) directory paths to scan.
  final List<String> directories;

  /// Whether at least one folder has been configured.
  bool get isConfigured => directories.isNotEmpty;

  LocalSourceConfig copyWith({List<String>? directories}) {
    return LocalSourceConfig(directories: directories ?? this.directories);
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{'directories': directories};
  }

  factory LocalSourceConfig.fromJson(Map<String, dynamic> json) {
    final raw = json['directories'];
    final directories = raw is List
        ? raw
            .map((element) => element.toString())
            .where((path) => path.trim().isNotEmpty)
            .toList(growable: false)
        : const <String>[];
    return LocalSourceConfig(directories: directories);
  }
}

/// The three kinds of media source a device can connect to.
enum SourceKind {
  medeaServer,
  rawS3,
  local,
}

/// Stable string form used as the JSON discriminant for [MediaSourceEntry].
String sourceKindToJson(SourceKind kind) => switch (kind) {
  SourceKind.medeaServer => 'medeaServer',
  SourceKind.rawS3 => 'rawS3',
  SourceKind.local => 'local',
};

/// Parses a [SourceKind], defaulting to [SourceKind.rawS3] for unknown values.
SourceKind sourceKindFromJson(Object? value) => switch (value) {
  'medeaServer' => SourceKind.medeaServer,
  'local' => SourceKind.local,
  _ => SourceKind.rawS3,
};

/// Base class for one entry in the unlimited multi-source registry.
///
/// Each concrete source carries a stable [id] (used as `sourceId` on catalog
/// items), a human-readable [label], and an [enabled] toggle so a source can be
/// temporarily switched off without losing its credentials.
@immutable
abstract class MediaSourceEntry {
  const MediaSourceEntry({
    required this.id,
    required this.label,
    this.enabled = true,
  });

  /// Stable identifier, unique across the registry.
  final String id;

  /// Display name shown in Settings and status cards.
  final String label;

  /// Whether the source participates in catalog aggregation.
  final bool enabled;

  /// Optional per-endpoint storage quota in bytes. `null` means unlimited.
  int? get maxStorageBytes;

  /// Which concrete type this entry is.
  SourceKind get kind;

  /// A short one-line subtitle for status cards (URL, path, bucket).
  String get subtitle;

  /// Serializes this entry, including any secrets, for secure storage.
  Map<String, dynamic> toJson();

  /// Serializes the non-secret fields for the plain-text prefs mirror.
  Map<String, dynamic> toMirrorJson();
}

/// A connected Medea Hub Server account.
@immutable
class MedeaServerSource extends MediaSourceEntry {
  const MedeaServerSource({
    required super.id,
    required super.label,
    required this.serverUrl,
    required this.username,
    required this.role,
    required this.token,
    this.userId,
    this.maxStorageBytes,
    super.enabled,
  });

  /// Base URL of the server (normalized, no trailing slash or `/api`).
  final String serverUrl;
  final String username;
  final String role;

  /// JWT bearer token issued at login.
  final String token;
  final String? userId;

  /// Optional per-endpoint storage quota in bytes. `null` means unlimited.
  @override
  final int? maxStorageBytes;

  @override
  SourceKind get kind => SourceKind.medeaServer;

  /// Whether the signed-in account has admin privileges.
  bool get isAdmin => role == 'admin';

  /// Whether this entry has enough to talk to the server.
  bool get isValid =>
      serverUrl.isNotEmpty && token.isNotEmpty && username.isNotEmpty;

  @override
  String get subtitle => serverUrl;

  /// Builds the legacy [MedeaServerConfig] used by [MedeaServerClient].
  MedeaServerConfig toServerConfig() => MedeaServerConfig(
    serverUrl: serverUrl,
    username: username,
    role: role,
    token: token,
    userId: userId,
  );

  MedeaServerSource copyWith({
    String? id,
    String? label,
    String? serverUrl,
    String? username,
    String? role,
    String? token,
    String? userId,
    Object? maxStorageBytes = _unsetSourceValue,
    bool? enabled,
  }) {
    return MedeaServerSource(
      id: id ?? this.id,
      label: label ?? this.label,
      serverUrl: serverUrl ?? this.serverUrl,
      username: username ?? this.username,
      role: role ?? this.role,
      token: token ?? this.token,
      userId: userId ?? this.userId,
      maxStorageBytes: identical(maxStorageBytes, _unsetSourceValue)
          ? this.maxStorageBytes
          : maxStorageBytes as int?,
      enabled: enabled ?? this.enabled,
    );
  }

  @override
  Map<String, dynamic> toJson() => <String, dynamic>{
    'kind': sourceKindToJson(kind),
    'id': id,
    'label': label,
    'serverUrl': serverUrl,
    'username': username,
    'role': role,
    'token': token,
    'userId': userId,
    'maxStorageBytes': maxStorageBytes,
    'enabled': enabled,
  };

  @override
  Map<String, dynamic> toMirrorJson() => <String, dynamic>{
    'kind': sourceKindToJson(kind),
    'id': id,
    'label': label,
    'serverUrl': serverUrl,
    'username': username,
    'role': role,
    'maxStorageBytes': maxStorageBytes,
    'enabled': enabled,
  };

  factory MedeaServerSource.fromJson(Map<String, dynamic> json) {
    final userId = json['userId']?.toString();
    return MedeaServerSource(
      id: json['id']?.toString() ?? '',
      label: json['label']?.toString() ?? '',
      serverUrl: json['serverUrl']?.toString() ?? '',
      username: json['username']?.toString() ?? '',
      role: json['role']?.toString() ?? 'user',
      token: json['token']?.toString() ?? '',
      userId: (userId == null || userId.isEmpty) ? null : userId,
      maxStorageBytes: _asInt(json['maxStorageBytes']),
      enabled: json['enabled'] != false,
    );
  }
}

/// A raw (on-device signed) Garage S3 bucket connection.
@immutable
class RawS3Source extends MediaSourceEntry {
  const RawS3Source({
    required super.id,
    required super.label,
    required this.s3Config,
    this.activeProfileId,
    this.maxStorageBytes,
    this.allowDelete = false,
    super.enabled,
  });

  final S3Config s3Config;

  /// Currently selected profile for this bucket, if any.
  final String? activeProfileId;

  /// Optional per-endpoint storage quota in bytes. `null` means unlimited.
  @override
  final int? maxStorageBytes;

  /// Whether the user has explicitly enabled destructive operations (deleting
  /// catalog items and their S3 objects) for this bucket. Off by default so a
  /// mis-shared or read-only bucket is never mutated accidentally.
  final bool allowDelete;

  @override
  SourceKind get kind => SourceKind.rawS3;

  @override
  String get subtitle => '${s3Config.endpoint} / ${s3Config.bucket}';

  RawS3Source copyWith({
    String? id,
    String? label,
    S3Config? s3Config,
    Object? activeProfileId = _unsetSourceValue,
    Object? maxStorageBytes = _unsetSourceValue,
    bool? allowDelete,
    bool? enabled,
  }) {
    return RawS3Source(
      id: id ?? this.id,
      label: label ?? this.label,
      s3Config: s3Config ?? this.s3Config,
      activeProfileId: identical(activeProfileId, _unsetSourceValue)
          ? this.activeProfileId
          : activeProfileId as String?,
      maxStorageBytes: identical(maxStorageBytes, _unsetSourceValue)
          ? this.maxStorageBytes
          : maxStorageBytes as int?,
      allowDelete: allowDelete ?? this.allowDelete,
      enabled: enabled ?? this.enabled,
    );
  }

  @override
  Map<String, dynamic> toJson() => <String, dynamic>{
    'kind': sourceKindToJson(kind),
    'id': id,
    'label': label,
    's3Config': s3Config.toJson(),
    'activeProfileId': activeProfileId,
    'maxStorageBytes': maxStorageBytes,
    'allowDelete': allowDelete,
    'enabled': enabled,
  };

  @override
  Map<String, dynamic> toMirrorJson() => <String, dynamic>{
    'kind': sourceKindToJson(kind),
    'id': id,
    'label': label,
    'endpoint': s3Config.endpoint,
    'bucket': s3Config.bucket,
    'activeProfileId': activeProfileId,
    'maxStorageBytes': maxStorageBytes,
    'allowDelete': allowDelete,
    'enabled': enabled,
  };

  factory RawS3Source.fromJson(Map<String, dynamic> json) {
    final rawConfig = json['s3Config'];
    final config = rawConfig is Map
        ? S3Config.fromJson(Map<String, dynamic>.from(rawConfig))
        : S3Config(
            endpoint: '',
            bucket: '',
            accessKeyId: '',
            secretAccessKey: '',
          );
    final profile = json['activeProfileId']?.toString();
    return RawS3Source(
      id: json['id']?.toString() ?? '',
      label: json['label']?.toString() ?? '',
      s3Config: config,
      activeProfileId: (profile == null || profile.isEmpty) ? null : profile,
      maxStorageBytes: _asInt(json['maxStorageBytes']),
      allowDelete: json['allowDelete'] == true,
      enabled: json['enabled'] != false,
    );
  }
}

/// A single local folder scanned for playable media.
@immutable
class LocalFolderSource extends MediaSourceEntry {
  const LocalFolderSource({
    required super.id,
    required super.label,
    required this.directoryPath,
    this.maxStorageBytes,
    super.enabled,
  });

  final String directoryPath;

  /// Optional per-endpoint storage quota in bytes. `null` means unlimited.
  @override
  final int? maxStorageBytes;

  @override
  SourceKind get kind => SourceKind.local;

  @override
  String get subtitle => directoryPath;

  LocalFolderSource copyWith({
    String? id,
    String? label,
    String? directoryPath,
    Object? maxStorageBytes = _unsetSourceValue,
    bool? enabled,
  }) {
    return LocalFolderSource(
      id: id ?? this.id,
      label: label ?? this.label,
      directoryPath: directoryPath ?? this.directoryPath,
      maxStorageBytes: identical(maxStorageBytes, _unsetSourceValue)
          ? this.maxStorageBytes
          : maxStorageBytes as int?,
      enabled: enabled ?? this.enabled,
    );
  }

  @override
  Map<String, dynamic> toJson() => <String, dynamic>{
    'kind': sourceKindToJson(kind),
    'id': id,
    'label': label,
    'directoryPath': directoryPath,
    'maxStorageBytes': maxStorageBytes,
    'enabled': enabled,
  };

  @override
  Map<String, dynamic> toMirrorJson() => toJson();

  factory LocalFolderSource.fromJson(Map<String, dynamic> json) {
    return LocalFolderSource(
      id: json['id']?.toString() ?? '',
      label: json['label']?.toString() ?? '',
      directoryPath: json['directoryPath']?.toString() ?? '',
      maxStorageBytes: _asInt(json['maxStorageBytes']),
      enabled: json['enabled'] != false,
    );
  }
}

/// Parses any serialized source entry, dispatching on its `kind` discriminant.
MediaSourceEntry mediaSourceEntryFromJson(Map<String, dynamic> json) {
  return switch (sourceKindFromJson(json['kind'])) {
    SourceKind.medeaServer => MedeaServerSource.fromJson(json),
    SourceKind.local => LocalFolderSource.fromJson(json),
    SourceKind.rawS3 => RawS3Source.fromJson(json),
  };
}

/// Sentinel used by [RawS3Source.copyWith] to clear a nullable field.
const Object _unsetSourceValue = Object();

int? _asInt(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  return int.tryParse(value?.toString() ?? '');
}
