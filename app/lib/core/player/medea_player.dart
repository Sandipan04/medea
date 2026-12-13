import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

/// Thin wrapper around `media_kit`'s [Player] and [VideoController].
///
/// The wrapper keeps `features/watch` decoupled from `media_kit` internals and
/// configures a bounded cache plus hardware decoding suitable for low-RAM,
/// low-CPU devices.
class MedeaPlayer {
  MedeaPlayer() {
    _player = Player(
      configuration: const PlayerConfiguration(bufferSize: 64 * 1024 * 1024),
    );
    _videoController = VideoController(
      _player,
      configuration: VideoControllerConfiguration(
        enableHardwareAcceleration: true,
        hwdec: _hwdec,
      ),
    );
    unawaited(_configureNative());
  }

  /// `libmpv` hardware decoder for the current platform.
  ///
  /// On Linux we force VAAPI because `auto-safe` probes every GPU (including a
  /// discrete card at BusId `0x1`) which can stall or select the wrong device.
  /// `vaapi-copy` avoids the fragile zero-copy render path; use `vaapi` only
  /// when H/W rendering is known to be active.
  static String get _hwdec => Platform.isLinux ? 'vaapi-copy' : 'auto-safe';

  /// VAAPI render node used on Linux.
  static const String _linuxVaapiDevice = '/dev/dri/renderD128';

  late final Player _player;
  late final VideoController _videoController;

  /// Underlying `media_kit` player, exposed for advanced controls.
  Player get player => _player;

  /// Controller to pass to a `Video` widget.
  VideoController get controller => _videoController;

  /// Snapshot of the current player state.
  PlayerState get state => _player.state;

  // ---------------------------------------------------------------------------
  // Streams
  // ---------------------------------------------------------------------------

  Stream<Duration> get position => _player.stream.position;
  Stream<Duration> get duration => _player.stream.duration;
  Stream<bool> get playing => _player.stream.playing;
  Stream<bool> get buffering => _player.stream.buffering;
  Stream<Tracks> get tracks => _player.stream.tracks;
  Stream<Track> get track => _player.stream.track;
  Stream<double> get volume => _player.stream.volume;
  Stream<double> get rate => _player.stream.rate;

  // ---------------------------------------------------------------------------
  // Playback
  // ---------------------------------------------------------------------------

  /// Opens a presigned video [presignedVideoUrl], optionally starting at
  /// [startAt].
  Future<void> openStream(Uri presignedVideoUrl, {Duration? startAt}) async {
    // `VideoController` initialization can reset `hwdec` (and probe every GPU),
    // so re-apply the codec properties immediately before opening the media.
    final platform = _player.platform;
    if (platform is NativePlayer) {
      try {
        await _applyCodecProperties(platform);
      } catch (error) {
        debugPrint('MedeaPlayer: failed to re-apply libmpv properties: $error');
      }
    }
    await _player.open(Media(presignedVideoUrl.toString(), start: startAt));
  }

  Future<void> play() => _player.play();

  Future<void> pause() => _player.pause();

  Future<void> playOrPause() => _player.playOrPause();

  Future<void> seek(Duration position) => _player.seek(position);

  Future<void> setVolume(double volume) => _player.setVolume(volume);

  Future<void> setRate(double rate) => _player.setRate(rate);

  Future<void> selectAudioTrack(AudioTrack track) =>
      _player.setAudioTrack(track);

  Future<void> selectSubtitleTrack(SubtitleTrack track) =>
      _player.setSubtitleTrack(track);

  /// Loads an external subtitle file from a presigned URL.
  Future<void> selectExternalSubtitle({
    required Uri presignedSubUrl,
    required String label,
    required String lang,
  }) {
    return _player.setSubtitleTrack(
      SubtitleTrack.uri(
        presignedSubUrl.toString(),
        title: label,
        language: lang,
      ),
    );
  }

  /// Loads a subtitle file already present on the local filesystem.
  Future<void> selectLocalSubtitle({
    required String path,
    required String label,
    required String lang,
  }) {
    return _player.setSubtitleTrack(
      SubtitleTrack.uri(path, title: label, language: lang),
    );
  }

  /// Attaches an external audio track from a presigned URL.
  Future<void> selectExternalAudio({
    required Uri presignedAudioUrl,
    required String label,
    required String lang,
  }) {
    return _player.setAudioTrack(
      AudioTrack.uri(
        presignedAudioUrl.toString(),
        title: label,
        language: lang,
      ),
    );
  }

  /// Attaches an external audio track already present on the local filesystem.
  Future<void> selectLocalAudio({
    required String path,
    required String label,
    required String lang,
  }) {
    return _player.setAudioTrack(
      AudioTrack.uri(path, title: label, language: lang),
    );
  }

  /// Releases the underlying player and its resources.
  Future<void> dispose() => _player.dispose();

  // ---------------------------------------------------------------------------
  // Native libmpv tuning
  // ---------------------------------------------------------------------------

  Future<void> _configureNative() async {
    final platform = _player.platform;
    if (platform is! NativePlayer) {
      return;
    }
    try {
      await _applyCodecProperties(platform);
      await platform.setProperty('demuxer-max-bytes', '64MiB');
      await platform.setProperty('demuxer-max-back-bytes', '16MiB');
      // Prevent mpv from probing HTTP paths for sidecar subtitle files.
      await platform.setProperty('sub-auto', 'no');
      if (Platform.isLinux) {
        // Software texture output: cheap frame scaling, and skip unused scripts
        // (the embedded UI already provides on-screen controls).
        await platform.setProperty('sws-scaler', 'fast-bilinear');
        await platform.setProperty('osc', 'no');
        await platform.setProperty('load-scripts', 'no');
      }
    } catch (error) {
      debugPrint('MedeaPlayer: failed to configure libmpv: $error');
    }
  }

  /// Applies the platform's hardware-decoding properties to [platform].
  Future<void> _applyCodecProperties(NativePlayer platform) async {
    await platform.setProperty('hwdec', _hwdec);
    if (Platform.isLinux) {
      await platform.setProperty('vaapi-device', _linuxVaapiDevice);
    }
  }
}
