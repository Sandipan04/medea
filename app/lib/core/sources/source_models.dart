import 'package:flutter/foundation.dart';

/// Where a catalog item's media actually lives.
///
/// The enum is intentionally open-ended so a future `medeaServer` source can be
/// added in Phase 6B without touching serialization call sites.
enum MediaSourceType {
  /// A file scanned from a local folder on this device.
  local,

  /// A file stored in the user's raw Garage S3 bucket.
  rawS3,
}

/// Serializes [MediaSourceType] to its stable string form.
String mediaSourceTypeToJson(MediaSourceType type) => switch (type) {
  MediaSourceType.local => 'local',
  MediaSourceType.rawS3 => 'rawS3',
};

/// Parses a [MediaSourceType], defaulting to [MediaSourceType.rawS3] for
/// unknown or missing values (so v1.0 catalogs keep working).
MediaSourceType mediaSourceTypeFromJson(Object? value) {
  return switch (value) {
    'local' => MediaSourceType.local,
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
