/// Immutable representation of the user's S3 (Garage-compatible) connection
/// settings.
///
/// The [endpoint] is normalized on construction: surrounding whitespace and any
/// trailing slashes are removed so that URL building can safely append
/// `/<bucket>/<key>`.
class S3Config {
  S3Config({
    required String endpoint,
    required this.bucket,
    this.region = defaultRegion,
    required this.accessKeyId,
    required this.secretAccessKey,
    this.tmdbReadToken,
  }) : endpoint = normalizeEndpoint(endpoint);

  /// Default region used by Garage deployments.
  static const String defaultRegion = 'garage';

  /// Base URL of the S3 server, without a trailing slash.
  ///
  /// Example: `https://my-oci-s3.duckdns.org`
  final String endpoint;

  /// Name of the bucket that stores Medea's objects.
  final String bucket;

  /// SigV4 region. Garage ignores the value semantically but still signs it.
  final String region;

  /// S3 access key id.
  final String accessKeyId;

  /// S3 secret access key. Never log or persist this in plain text.
  final String secretAccessKey;

  /// Optional TMDB read token, reserved for Phase 2.
  final String? tmdbReadToken;

  /// Whether this configuration is complete enough to attempt a connection.
  bool get isValid {
    final hasScheme =
        endpoint.startsWith('http://') || endpoint.startsWith('https://');
    return hasScheme &&
        bucket.trim().isNotEmpty &&
        region.trim().isNotEmpty &&
        accessKeyId.trim().isNotEmpty &&
        secretAccessKey.isNotEmpty;
  }

  /// Trims whitespace and strips trailing slashes from an endpoint.
  static String normalizeEndpoint(String raw) {
    var value = raw.trim();
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    return value;
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'endpoint': endpoint,
      'bucket': bucket,
      'region': region,
      'accessKeyId': accessKeyId,
      'secretAccessKey': secretAccessKey,
      'tmdbReadToken': tmdbReadToken,
    };
  }

  factory S3Config.fromJson(Map<String, dynamic> json) {
    final token = json['tmdbReadToken'] as String?;
    return S3Config(
      endpoint: json['endpoint'] as String? ?? '',
      bucket: json['bucket'] as String? ?? '',
      region: json['region'] as String? ?? defaultRegion,
      accessKeyId: json['accessKeyId'] as String? ?? '',
      secretAccessKey: json['secretAccessKey'] as String? ?? '',
      tmdbReadToken: (token == null || token.isEmpty) ? null : token,
    );
  }

  S3Config copyWith({
    String? endpoint,
    String? bucket,
    String? region,
    String? accessKeyId,
    String? secretAccessKey,
    String? tmdbReadToken,
  }) {
    return S3Config(
      endpoint: endpoint ?? this.endpoint,
      bucket: bucket ?? this.bucket,
      region: region ?? this.region,
      accessKeyId: accessKeyId ?? this.accessKeyId,
      secretAccessKey: secretAccessKey ?? this.secretAccessKey,
      tmdbReadToken: tmdbReadToken ?? this.tmdbReadToken,
    );
  }

  @override
  String toString() {
    return 'S3Config(endpoint: $endpoint, bucket: $bucket, region: $region, '
        'accessKeyId: $accessKeyId, secretAccessKey: ***, '
        'tmdbReadToken: ${tmdbReadToken == null ? 'null' : '***'})';
  }
}
