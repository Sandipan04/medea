import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

/// Sentinel used by [UserProfile.copyWith] to clear a nullable field.
const Object _unset = Object();

/// Object key of the profile store inside the bucket.
const String profilesObjectKey = 'meta/profiles.json';

/// A single user profile that separates watch history between people sharing a
/// bucket, while keeping the raw S3 credentials shared at the install level.
@immutable
class UserProfile {
  const UserProfile({
    required this.id,
    required this.name,
    this.pinHash,
    required this.createdAt,
  });

  /// Stable identifier, used in per-profile object keys.
  final String id;

  /// Display name shown in the profile switcher.
  final String name;

  /// Optional SHA-256 hex digest of the 4-digit PIN. `null` means no PIN.
  final String? pinHash;

  /// ISO-8601 timestamp of when the profile was created.
  final String createdAt;

  /// Whether this profile is protected by a PIN.
  bool get hasPin => (pinHash ?? '').isNotEmpty;

  UserProfile copyWith({
    String? id,
    String? name,
    Object? pinHash = _unset,
    String? createdAt,
  }) {
    return UserProfile(
      id: id ?? this.id,
      name: name ?? this.name,
      pinHash: identical(pinHash, _unset)
          ? this.pinHash
          : pinHash as String?,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'name': name,
      'pinHash': pinHash,
      'createdAt': createdAt,
    };
  }

  factory UserProfile.fromJson(Map<String, dynamic> json) {
    final pin = json['pinHash']?.toString();
    return UserProfile(
      id: json['id']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      pinHash: (pin == null || pin.isEmpty) ? null : pin,
      createdAt: json['createdAt']?.toString() ?? '',
    );
  }
}

/// The set of [UserProfile]s persisted at [profilesObjectKey].
@immutable
class ProfileStore {
  const ProfileStore({
    this.version = 1,
    this.profiles = const <UserProfile>[],
    this.updatedAt = '',
  });

  factory ProfileStore.empty() => const ProfileStore();

  final int version;
  final List<UserProfile> profiles;

  /// ISO-8601 timestamp of the last write.
  final String updatedAt;

  /// Returns the profile with [id], or `null` when absent.
  UserProfile? byId(String id) {
    for (final profile in profiles) {
      if (profile.id == id) {
        return profile;
      }
    }
    return null;
  }

  /// Returns a new store with [profile] added or replacing an existing id.
  ProfileStore withProfile(UserProfile profile) {
    final next = <UserProfile>[
      for (final existing in profiles)
        if (existing.id != profile.id) existing,
      profile,
    ];
    return ProfileStore(
      version: version,
      profiles: next,
      updatedAt: updatedAt,
    );
  }

  ProfileStore copyWith({
    int? version,
    List<UserProfile>? profiles,
    String? updatedAt,
  }) {
    return ProfileStore(
      version: version ?? this.version,
      profiles: profiles ?? this.profiles,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'version': version,
      'profiles': profiles.map((profile) => profile.toJson()).toList(),
      'updatedAt': updatedAt,
    };
  }

  factory ProfileStore.fromJson(Map<String, dynamic> json) {
    final raw = json['profiles'];
    final profiles = raw is List
        ? raw
            .whereType<Map>()
            .map((element) => UserProfile.fromJson(
                  Map<String, dynamic>.from(element),
                ))
            .toList(growable: false)
        : const <UserProfile>[];
    return ProfileStore(
      version: _asInt(json['version']) ?? 1,
      profiles: profiles,
      updatedAt: json['updatedAt']?.toString() ?? '',
    );
  }
}

int? _asInt(Object? value) {
  if (value == null) {
    return null;
  }
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  return int.tryParse(value.toString());
}

/// Returns the lowercase SHA-256 hex digest of [pin].
String hashPin(String pin) {
  return sha256.convert(utf8.encode(pin)).toString();
}

/// Whether [pin] unlocks [profile].
///
/// A profile without a PIN is always unlocked; otherwise the SHA-256 digest of
/// [pin] must match the stored [UserProfile.pinHash].
bool verifyPin(UserProfile profile, String pin) {
  final stored = profile.pinHash;
  if (stored == null || stored.isEmpty) {
    return true;
  }
  return hashPin(pin) == stored;
}

/// Prefix under which every device file for [profileId] is stored.
String profileDevicesPrefix(String profileId) {
  return 'meta/users/$profileId/devices/';
}

/// Object key of the progress document written by one device for one profile.
String deviceProgressKey(String profileId, String deviceId) {
  return '${profileDevicesPrefix(profileId)}$deviceId.json';
}

/// A client-side workspace: which sources are visible and whose local watch
/// history is active.
///
/// Distinct from a server account (Medea Server login credentials attached to a
/// source) and from the bucket-level [UserProfile] used to separate raw S3
/// progress device files. A [ClientProfile] lives only on this device.
@immutable
class ClientProfile {
  const ClientProfile({
    required this.id,
    required this.name,
    this.pinHash,
    this.allowedSourceIds = const <String>[],
    required this.createdAt,
  });

  /// Stable identifier used in object/file keys and local progress filenames.
  final String id;

  /// Display name shown in the switcher.
  final String name;

  /// Optional SHA-256 hex digest of the 4-digit PIN. `null` means no PIN.
  final String? pinHash;

  /// Registry source ids this profile may see. Empty means *all* sources.
  final List<String> allowedSourceIds;

  /// ISO-8601 timestamp of when the profile was created.
  final String createdAt;

  /// Whether this profile is protected by a PIN.
  bool get hasPin => (pinHash ?? '').isNotEmpty;

  /// Whether this profile sees every source.
  bool get allowsAllSources => allowedSourceIds.isEmpty;

  /// Whether [sourceId] is visible to this profile.
  bool allowsSource(String sourceId) {
    return allowedSourceIds.isEmpty || allowedSourceIds.contains(sourceId);
  }

  /// The allowed source ids, or `null` when the profile allows every source.
  List<String>? get sourceFilter =>
      allowedSourceIds.isEmpty ? null : allowedSourceIds;

  ClientProfile copyWith({
    String? id,
    String? name,
    Object? pinHash = _unset,
    List<String>? allowedSourceIds,
    String? createdAt,
  }) {
    return ClientProfile(
      id: id ?? this.id,
      name: name ?? this.name,
      pinHash: identical(pinHash, _unset)
          ? this.pinHash
          : pinHash as String?,
      allowedSourceIds: allowedSourceIds ?? this.allowedSourceIds,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'name': name,
      'pinHash': pinHash,
      'allowedSourceIds': allowedSourceIds,
      'createdAt': createdAt,
    };
  }

  factory ClientProfile.fromJson(Map<String, dynamic> json) {
    final pin = json['pinHash']?.toString();
    final rawSources = json['allowedSourceIds'];
    return ClientProfile(
      id: json['id']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      pinHash: (pin == null || pin.isEmpty) ? null : pin,
      allowedSourceIds: rawSources is List
          ? rawSources.map((value) => value.toString()).toList(growable: false)
          : const <String>[],
      createdAt: json['createdAt']?.toString() ?? '',
    );
  }
}

/// The set of [ClientProfile]s persisted locally by the client.
@immutable
class ClientProfileStore {
  const ClientProfileStore({
    this.version = 1,
    this.profiles = const <ClientProfile>[],
    this.updatedAt = '',
  });

  factory ClientProfileStore.empty() => const ClientProfileStore();

  final int version;
  final List<ClientProfile> profiles;

  /// ISO-8601 timestamp of the last write.
  final String updatedAt;

  /// Returns the profile with [id], or `null` when absent.
  ClientProfile? byId(String id) {
    for (final profile in profiles) {
      if (profile.id == id) {
        return profile;
      }
    }
    return null;
  }

  /// Returns a new store with [profile] added or replacing an existing id.
  ClientProfileStore withProfile(ClientProfile profile) {
    final next = <ClientProfile>[
      for (final existing in profiles)
        if (existing.id != profile.id) existing,
      profile,
    ];
    return ClientProfileStore(
      version: version,
      profiles: next,
      updatedAt: updatedAt,
    );
  }

  /// Returns a new store without the profile [id].
  ClientProfileStore withoutProfile(String id) {
    return ClientProfileStore(
      version: version,
      profiles: <ClientProfile>[
        for (final existing in profiles)
          if (existing.id != id) existing,
      ],
      updatedAt: updatedAt,
    );
  }

  ClientProfileStore copyWith({
    int? version,
    List<ClientProfile>? profiles,
    String? updatedAt,
  }) {
    return ClientProfileStore(
      version: version ?? this.version,
      profiles: profiles ?? this.profiles,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'version': version,
      'profiles': profiles.map((profile) => profile.toJson()).toList(),
      'updatedAt': updatedAt,
    };
  }

  factory ClientProfileStore.fromJson(Map<String, dynamic> json) {
    final raw = json['profiles'];
    final profiles = raw is List
        ? raw
            .whereType<Map>()
            .map((element) => ClientProfile.fromJson(
                  Map<String, dynamic>.from(element),
                ))
            .toList(growable: false)
        : const <ClientProfile>[];
    return ClientProfileStore(
      version: _asInt(json['version']) ?? 1,
      profiles: profiles,
      updatedAt: json['updatedAt']?.toString() ?? '',
    );
  }
}

/// Verifies [pin] against a [ClientProfile]'s optional PIN.
bool verifyClientPin(ClientProfile profile, String pin) {
  final stored = profile.pinHash;
  if (stored == null || stored.isEmpty) {
    return true;
  }
  return hashPin(pin) == stored;
}
