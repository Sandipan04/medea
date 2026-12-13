import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path_provider/path_provider.dart';
import 'package:screen_brightness/screen_brightness.dart';
import 'package:volume_controller/volume_controller.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../core/catalog/catalog_models.dart' as catalog;
import '../../core/catalog/progress_controller.dart';
import '../../core/metadata/opensubtitles_client.dart';
import '../../core/player/medea_player.dart';
import '../../core/player/playback_target.dart';
import '../../core/s3/s3_client.dart';
import '../../core/server/medea_server_client.dart';
import '../../core/sources/source_models.dart';
import '../../core/sources/source_registry.dart';

/// Orientation behaviour chosen from the player overlay.
///
/// `auto` follows the device sensors, while `landscape` and `portrait` pin the
/// screen to the corresponding orientation.
enum _OrientationMode { auto, landscape, portrait }

/// Distraction-free theatre player for a single [PlaybackTarget].
///
/// Generates a short-to-medium lived presigned `GET` URL, resumes from saved
/// progress, exposes audio/subtitle/speed controls, and syncs progress back to
/// `meta/progress.json`.
class WatchScreen extends StatefulWidget {
  const WatchScreen({
    super.key,
    required this.target,
    required this.s3,
    required this.progressController,
    this.serverClient,
    this.runtime,
    this.openSubtitlesApiKey,
  });

  final PlaybackTarget target;
  final S3Client? s3;
  final ProgressController progressController;

  /// Optional Medea Hub Server client used to mint presigned URLs for
  /// [MediaSourceType.medeaServer] targets.
  final MedeaServerClient? serverClient;

  /// Optional live source registry. Needed to download external subtitle/audio
  /// tracks that live on a different source than the playing video.
  final SourceRuntime? runtime;

  /// Optional OpenSubtitles API key enabling in-app subtitle downloads.
  final String? openSubtitlesApiKey;

  @override
  State<WatchScreen> createState() => _WatchScreenState();
}

class _WatchScreenState extends State<WatchScreen> {
  static const Duration _presignLifetime = Duration(hours: 6);
  static const List<double> _speeds = <double>[0.75, 1.0, 1.25, 1.5, 2.0];

  late final MedeaPlayer _player;
  late final VideoController _videoController;
  final List<StreamSubscription<dynamic>> _subscriptions =
      <StreamSubscription<dynamic>>[];

  final ValueNotifier<Duration> _position = ValueNotifier<Duration>(
    Duration.zero,
  );
  final ValueNotifier<Duration> _duration = ValueNotifier<Duration>(
    Duration.zero,
  );
  final ValueNotifier<bool> _playing = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _buffering = ValueNotifier<bool>(true);
  final ValueNotifier<double> _volume = ValueNotifier<double>(100);
  final ValueNotifier<double> _rate = ValueNotifier<double>(1.0);
  final ValueNotifier<double?> _scrubMillis = ValueNotifier<double?>(null);
  final ValueNotifier<bool> _controlsVisible = ValueNotifier<bool>(true);
  final ValueNotifier<_GestureFeedback?> _feedback =
      ValueNotifier<_GestureFeedback?>(null);
  final ValueNotifier<Duration?> _seekDragPreview = ValueNotifier<Duration?>(
    null,
  );

  Timer? _controlsTimer;
  Timer? _feedbackTimer;
  Offset _lastDoubleTapLocal = Offset.zero;
  bool _volumeDragging = false;
  bool _brightnessDragging = false;
  double _brightness = 0.5;
  StreamSubscription<double>? _systemVolumeSub;
  _OrientationMode _orientationMode = _OrientationMode.auto;

  bool _seekDragging = false;
  Duration _dragStartPosition = Duration.zero;
  double _dragPixels = 0;

  Duration _lastProgressPosition = Duration.zero;
  bool _wasPlaying = false;
  bool _muted = false;
  double _volumeBeforeMute = 100;
  bool _disposed = false;
  String? _errorMessage;
  Uri? _presignedUrl;

  /// Files downloaded into `temp_tracks/` for cross-source external tracks,
  /// keyed by their owning-source identity so a re-selection reuses the copy.
  final Map<String, String> _tempTrackPaths = <String, String>{};

  @override
  void initState() {
    super.initState();
    _player = MedeaPlayer();
    _videoController = _player.controller;
    _bindStreams();
    unawaited(_enableWakelock());
    _applyMobileChrome();
    if (_isMobile) {
      unawaited(_primeBrightness());
      unawaited(_initMobileAudio());
    }
    unawaited(_startPlayback());
  }

  bool get _isMobile => Platform.isAndroid || Platform.isIOS;

  Future<void> _enableWakelock() async {
    try {
      await WakelockPlus.enable();
    } catch (_) {
      // No platform channel (desktop / widget tests): ignore.
    }
  }

  /// Reads the current application brightness so the left-half gesture starts
  /// from the live value. Falls back to 50% when the channel is unavailable.
  Future<void> _primeBrightness() async {
    try {
      final value = await ScreenBrightness.instance.application;
      if (!_disposed) {
        // Some platforms report -1 when no application override is set yet.
        _brightness = value > 0 ? value.clamp(0.05, 1.0).toDouble() : 0.5;
      }
    } catch (_) {
      _brightness = 0.5;
    }
  }

  Future<void> _setBrightness(double value) async {
    try {
      await ScreenBrightness.instance.setApplicationScreenBrightness(value);
    } catch (_) {
      // Never break playback if the brightness channel fails.
    }
  }

  /// Prepares mobile audio: the internal mpv volume is pinned to unity so the
  /// system media volume is the only attenuation stage, and the global volume is
  /// mirrored into `_volume` for the HUD and bottom bar.
  Future<void> _initMobileAudio() async {
    try {
      // Hide Android's native volume slider; the VLC-style HUD replaces it.
      VolumeController.instance.showSystemUI = false;
      final current = await VolumeController.instance.getVolume();
      if (!_disposed) {
        final percent = (current * 100).clamp(0.0, 100.0).toDouble();
        _volume.value = percent;
        _muted = percent <= 0;
        _volumeBeforeMute = percent <= 0 ? 100 : percent;
      }
    } catch (_) {
      // Platform channel unavailable (desktop / tests): keep the default.
    }

    // Keep the HUD in sync when hardware volume buttons are pressed.
    try {
      _systemVolumeSub = VolumeController.instance.addListener((value) {
        if (_disposed) {
          return;
        }
        final percent = (value * 100).clamp(0.0, 100.0).toDouble();
        _volume.value = percent;
        _muted = percent <= 0;
        if (percent > 0) {
          _volumeBeforeMute = percent;
        }
      }, fetchInitialVolume: true);
    } catch (_) {
      // Channel unavailable; ignore.
    }

    // Pin mpv to 100% so system volume is not applied twice.
    try {
      await _player.setVolume(100.0);
    } catch (_) {
      // Ignore; playback still works at the default level.
    }
  }

  /// Sets the effective output volume to [percent] (0..100).
  ///
  /// On mobile this drives the global media volume via `volume_controller`;
  /// elsewhere it drives the mpv volume directly.
  Future<void> _setVolumePercent(double percent) async {
    final clamped = percent.clamp(0.0, 100.0).toDouble();
    _volume.value = clamped;
    _muted = clamped <= 0;
    if (clamped > 0) {
      _volumeBeforeMute = clamped;
    }
    if (_isMobile) {
      try {
        VolumeController.instance.showSystemUI = false;
        await VolumeController.instance.setVolume(clamped / 100);
      } catch (_) {
        // Channel unavailable; ignore.
      }
    } else {
      await _player.setVolume(clamped);
    }
  }

  /// Applies the current orientation mode and immersive system UI for mobile
  /// playback. Orientation is no longer forced to landscape here; the user can
  /// cycle it from the overlay (auto → landscape → portrait).
  void _applyMobileChrome() {
    if (!_isMobile) {
      return;
    }
    _applyOrientationMode(_orientationMode);
    unawaited(
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky),
    );
  }

  /// Applies [mode] via `SystemChrome.setPreferredOrientations`.
  void _applyOrientationMode(_OrientationMode mode) {
    final orientations = switch (mode) {
      _OrientationMode.auto => DeviceOrientation.values,
      _OrientationMode.landscape => <DeviceOrientation>[
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ],
      _OrientationMode.portrait => <DeviceOrientation>[
        DeviceOrientation.portraitUp,
      ],
    };
    unawaited(SystemChrome.setPreferredOrientations(orientations));
  }

  /// Cycles Auto → Landscape → Portrait → Auto and flashes a VLC-style badge.
  void _cycleOrientation() {
    if (!_isMobile) {
      return;
    }
    final next = switch (_orientationMode) {
      _OrientationMode.auto => _OrientationMode.landscape,
      _OrientationMode.landscape => _OrientationMode.portrait,
      _OrientationMode.portrait => _OrientationMode.auto,
    };
    setState(() => _orientationMode = next);
    _applyOrientationMode(next);
    _flashFeedback(
      _GestureFeedback(
        _orientationLabel(next),
        Alignment.center,
        _orientationIcon(next),
      ),
    );
  }

  static IconData _orientationIcon(_OrientationMode mode) {
    return switch (mode) {
      _OrientationMode.auto => Icons.screen_rotation,
      _OrientationMode.landscape => Icons.stay_current_landscape,
      _OrientationMode.portrait => Icons.stay_current_portrait,
    };
  }

  static String _orientationLabel(_OrientationMode mode) {
    return switch (mode) {
      _OrientationMode.auto => 'Auto Rotate',
      _OrientationMode.landscape => 'Landscape Locked',
      _OrientationMode.portrait => 'Portrait Locked',
    };
  }

  /// Restores free orientation and edge-to-edge UI when leaving the player.
  void _restoreMobileChrome() {
    if (!_isMobile) {
      return;
    }
    unawaited(SystemChrome.setPreferredOrientations(DeviceOrientation.values));
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
  }

  void _bindStreams() {
    _subscriptions.add(_player.position.listen(_onPosition));
    _subscriptions.add(
      _player.duration.listen((value) {
        if (!_disposed) {
          _duration.value = value;
        }
      }),
    );
    _subscriptions.add(_player.playing.listen(_onPlaying));
    _subscriptions.add(
      _player.buffering.listen((value) {
        if (!_disposed) {
          _buffering.value = value;
        }
      }),
    );
    _subscriptions.add(
      _player.volume.listen((value) {
        if (_disposed) {
          return;
        }
        // On mobile the HUD reflects global media volume, not the (pinned)
        // mpv volume, so ignore the player's own volume stream there.
        if (!_isMobile) {
          _volume.value = value;
        }
      }),
    );
    _subscriptions.add(
      _player.rate.listen((value) {
        if (!_disposed) {
          _rate.value = value;
        }
      }),
    );
  }

  Future<void> _startPlayback() async {
    if (!widget.target.hasVideo) {
      setState(() => _errorMessage = 'This title has no video file.');
      return;
    }

    final resume = widget.progressController.resumePositionFor(
      widget.target.itemId,
    );

    final Uri uri;
    if (widget.target.sourceType == MediaSourceType.local) {
      uri = Uri.file(widget.target.localFilePath!);
    } else if (widget.target.sourceType == MediaSourceType.medeaServer) {
      final client = widget.serverClient;
      if (client == null) {
        setState(() => _errorMessage = 'Medea server is not connected.');
        return;
      }
      final storageId = widget.target.storageId;
      if (storageId == null || storageId.isEmpty) {
        setState(() => _errorMessage = 'This title has no storage node.');
        return;
      }
      final key = widget.target.storageKey;
      if (key == null || key.isEmpty) {
        setState(() => _errorMessage = 'This title has no video file.');
        return;
      }
      try {
        uri = await client.getStreamUrl(storageId, key);
      } on MedeaServerException catch (error) {
        if (!mounted) {
          return;
        }
        setState(
          () => _errorMessage = 'Could not fetch stream URL: ${error.message}',
        );
        return;
      }
      _presignedUrl = uri;
    } else {
      final client = widget.s3;
      if (client == null) {
        setState(() => _errorMessage = 'Cloud storage is not connected.');
        return;
      }
      uri = client.presignGetUrl(
        widget.target.storageKey!,
        expires: _presignLifetime,
      );
      _presignedUrl = uri;
    }

    try {
      await _player.openStream(uri, startAt: resume);
      if (widget.target.externalAudio.isNotEmpty) {
        unawaited(_selectExternalAudio(widget.target.externalAudio.first));
      }
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _errorMessage = 'Could not start playback: $error');
    }
  }

  // ---------------------------------------------------------------------------
  // Progress sync
  // ---------------------------------------------------------------------------

  void _onPosition(Duration position) {
    if (_disposed) {
      return;
    }
    _position.value = position;

    final duration = _duration.value;
    if (duration.inSeconds <= 0) {
      return;
    }
    // Coalesce UI updates; the controller applies the 15s remote throttle.
    if ((position - _lastProgressPosition).inSeconds.abs() < 5) {
      return;
    }
    _lastProgressPosition = position;
    unawaited(
      widget.progressController.updateProgress(
        itemId: widget.target.itemId,
        positionSec: position.inSeconds,
        durationSec: duration.inSeconds,
      ),
    );
  }

  void _onPlaying(bool playing) {
    if (_disposed) {
      return;
    }
    _playing.value = playing;
    if (!playing && _wasPlaying) {
      unawaited(_syncProgress(force: true));
    }
    if (playing) {
      _scheduleControlsHide();
    } else {
      _controlsTimer?.cancel();
      _controlsVisible.value = true;
    }
    _wasPlaying = playing;
  }

  // ---------------------------------------------------------------------------
  // Overlay controls + touch gestures
  // ---------------------------------------------------------------------------

  void _toggleControls() {
    final next = !_controlsVisible.value;
    _controlsVisible.value = next;
    if (next) {
      _scheduleControlsHide();
    } else {
      _controlsTimer?.cancel();
    }
  }

  /// Auto-hides the overlay 3.5s after interaction while playing.
  void _scheduleControlsHide() {
    _controlsTimer?.cancel();
    if (!_playing.value) {
      return;
    }
    _controlsTimer = Timer(const Duration(milliseconds: 3500), () {
      if (_disposed) {
        return;
      }
      if (_playing.value) {
        _controlsVisible.value = false;
      }
    });
  }

  void _flashFeedback(_GestureFeedback feedback) {
    _feedback.value = feedback;
    _feedbackTimer?.cancel();
    _feedbackTimer = Timer(const Duration(milliseconds: 800), () {
      if (!_disposed) {
        _feedback.value = null;
      }
    });
  }

  void _handleDoubleTap(double width) {
    final dx = _lastDoubleTapLocal.dx;
    if (dx < width / 3) {
      _seekRelative(const Duration(seconds: -10));
      _flashFeedback(
        const _GestureFeedback('-10s', Alignment.centerLeft, Icons.replay_10),
      );
    } else if (dx > width * 2 / 3) {
      _seekRelative(const Duration(seconds: 10));
      _flashFeedback(
        const _GestureFeedback('+10s', Alignment.centerRight, Icons.forward_10),
      );
    } else {
      _togglePlay();
    }
  }

  /// Right half adjusts volume; on mobile the left half adjusts application
  /// brightness instead.
  void _onVerticalDragStart(DragStartDetails details, double width) {
    final onLeftHalf = details.localPosition.dx < width / 2;
    if (_isMobile && onLeftHalf) {
      _brightnessDragging = true;
      _volumeDragging = false;
      return;
    }
    _brightnessDragging = false;
    _volumeDragging = !onLeftHalf;
  }

  void _onVerticalDragUpdate(DragUpdateDetails details, double height) {
    if (height <= 0) {
      return;
    }
    if (_brightnessDragging) {
      final next = (_brightness - details.delta.dy / height)
          .clamp(0.05, 1.0)
          .toDouble();
      _brightness = next;
      unawaited(_setBrightness(next));
      _flashFeedback(
        _GestureFeedback(
          'Brightness ${(next * 100).round()}%',
          Alignment.center,
          Icons.brightness_6,
        ),
      );
      return;
    }
    if (!_volumeDragging) {
      return;
    }
    final current = _isMobile ? _volume.value : _player.state.volume;
    final next = (current - details.delta.dy / height * 100)
        .clamp(0.0, 100.0)
        .toDouble();
    unawaited(_setVolumePercent(next));
    _flashFeedback(
      _GestureFeedback(
        'Volume ${next.round()}%',
        Alignment.center,
        next <= 0 ? Icons.volume_off : Icons.volume_up,
      ),
    );
  }

  void _onVerticalDragEnd() {
    _volumeDragging = false;
    _brightnessDragging = false;
  }

  /// Starts a horizontal scrub preview. Seeking is deferred until drag end to
  /// avoid stalling the HTTP stream.
  void _onSeekDragStart(DragStartDetails details) {
    if (_duration.value.inMilliseconds <= 0) {
      return;
    }
    _seekDragging = true;
    _dragStartPosition = _position.value;
    _dragPixels = 0;
    _seekDragPreview.value = _dragStartPosition;
  }

  void _onSeekDragUpdate(DragUpdateDetails details) {
    if (!_seekDragging) {
      return;
    }
    final duration = _duration.value;
    if (duration.inMilliseconds <= 0) {
      return;
    }
    _dragPixels += details.delta.dx;
    final offsetMs = (_dragPixels / 5 * 1000).round();
    var target = _dragStartPosition + Duration(milliseconds: offsetMs);
    if (target < Duration.zero) {
      target = Duration.zero;
    }
    if (target > duration) {
      target = duration;
    }
    _seekDragPreview.value = target;
  }

  void _onSeekDragEnd() {
    final target = _seekDragPreview.value;
    final start = _dragStartPosition;
    _seekDragging = false;
    _seekDragPreview.value = null;
    if (target == null) {
      return;
    }
    final delta = target - start;
    if (delta.inMilliseconds.abs() < 500) {
      return;
    }
    unawaited(_player.seek(target));
    _flashFeedback(
      _GestureFeedback(
        _formatOffset(delta),
        delta.isNegative ? Alignment.centerLeft : Alignment.centerRight,
        delta.isNegative ? Icons.fast_rewind : Icons.fast_forward,
      ),
    );
  }

  Widget _controlsVisibility(Widget child) {
    return ValueListenableBuilder<bool>(
      valueListenable: _controlsVisible,
      builder: (context, visible, _) {
        return IgnorePointer(
          ignoring: !visible,
          child: AnimatedOpacity(
            opacity: visible ? 1 : 0,
            duration: const Duration(milliseconds: 200),
            child: child,
          ),
        );
      },
    );
  }

  Widget _gestureLayer() {
    return Positioned.fill(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final height = constraints.maxHeight;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _toggleControls,
            onDoubleTapDown: (details) {
              _lastDoubleTapLocal = details.localPosition;
            },
            onDoubleTap: () => _handleDoubleTap(width),
            onVerticalDragStart: (details) =>
                _onVerticalDragStart(details, width),
            onVerticalDragUpdate: (details) =>
                _onVerticalDragUpdate(details, height),
            onVerticalDragEnd: (_) => _onVerticalDragEnd(),
            onHorizontalDragStart: _onSeekDragStart,
            onHorizontalDragUpdate: _onSeekDragUpdate,
            onHorizontalDragEnd: (_) => _onSeekDragEnd(),
            child: const SizedBox.expand(),
          );
        },
      ),
    );
  }

  Widget _feedbackHud() {
    return ValueListenableBuilder<_GestureFeedback?>(
      valueListenable: _feedback,
      builder: (context, feedback, _) {
        if (feedback == null) {
          return const SizedBox.shrink();
        }
        return IgnorePointer(
          child: Align(
            alignment: feedback.alignment,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 48),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(feedback.icon, size: 20, color: Colors.white),
                    const SizedBox(width: 6),
                    Text(
                      feedback.text,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Centered scrub badge shown while dragging horizontally.
  Widget _seekPreviewHud() {
    return ValueListenableBuilder<Duration?>(
      valueListenable: _seekDragPreview,
      builder: (context, target, _) {
        if (target == null) {
          return const SizedBox.shrink();
        }
        final deltaSeconds =
            (target.inMilliseconds - _dragStartPosition.inMilliseconds) ~/
            1000;
        final offset = deltaSeconds == 0
            ? ''
            : ' (${deltaSeconds > 0 ? '+' : '-'}${deltaSeconds.abs()}s)';
        return IgnorePointer(
          child: Align(
            alignment: Alignment.center,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  const Icon(
                    Icons.fast_forward,
                    size: 20,
                    color: Colors.white,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    '${_formatDuration(target)}$offset',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _syncProgress({required bool force}) async {
    final duration = _duration.value;
    if (duration.inSeconds <= 0) {
      return;
    }
    final position = _position.value;
    _lastProgressPosition = position;
    await widget.progressController.updateProgress(
      itemId: widget.target.itemId,
      positionSec: position.inSeconds,
      durationSec: duration.inSeconds,
      forceSync: force,
    );
  }

  // ---------------------------------------------------------------------------
  // Playback actions
  // ---------------------------------------------------------------------------

  void _togglePlay() {
    unawaited(_player.playOrPause());
  }

  void _seekRelative(Duration delta) {
    final duration = _duration.value;
    var target = _position.value + delta;
    if (target < Duration.zero) {
      target = Duration.zero;
    }
    if (duration > Duration.zero && target > duration) {
      target = duration;
    }
    unawaited(_player.seek(target));
  }

  void _changeVolume(double delta) {
    final current = _isMobile ? _volume.value : _player.state.volume;
    final next = (current + delta).clamp(0.0, 100.0);
    unawaited(_setVolumePercent(next));
  }

  void _toggleMute() {
    if (_muted) {
      unawaited(
        _setVolumePercent(_volumeBeforeMute <= 0 ? 100 : _volumeBeforeMute),
      );
    } else {
      final current = _isMobile ? _volume.value : _player.state.volume;
      _volumeBeforeMute = current <= 0 ? 100 : current;
      unawaited(_setVolumePercent(0));
    }
  }

  void _setRate(double rate) {
    unawaited(_player.setRate(rate));
  }

  void _handleEscape() {
    Navigator.of(context).maybePop();
  }

  /// Hands the current stream to an external `mpv` instance for zero-copy
  /// Wayland hardware playback (Linux escape hatch).
  Future<void> _openInMpv() async {
    final target = widget.target;
    final url = target.isLocal
        ? Uri.file(target.localFilePath!).toString()
        : _presignedUrl?.toString();
    if (url == null) {
      return;
    }
    await _player.pause();
    try {
      await Process.start('mpv', <String>[
        '--hwdec=vaapi',
        '--force-media-title=${widget.target.title}',
        url,
      ]);
    } catch (error) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not launch mpv: $error')),
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Pickers
  // ---------------------------------------------------------------------------

  Future<void> _showAudioPicker() async {
    final audioTracks = _player.state.tracks.audio;
    final externals = widget.target.externalAudio;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF15151C),
      builder: (sheetContext) {
        return SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: <Widget>[
              const ListTile(dense: true, title: Text('Audio track')),
              if (audioTracks.isEmpty && externals.isEmpty)
                const ListTile(title: Text('No audio tracks detected')),
              for (final track in audioTracks)
                ListTile(
                  leading: const Icon(Icons.audiotrack),
                  title: Text(_audioLabel(track)),
                  selected: _player.state.track.audio.id == track.id,
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    unawaited(_player.selectAudioTrack(track));
                  },
                ),
              for (final track in externals)
                ListTile(
                  leading: const Icon(Icons.file_download_outlined),
                  title: Text(track.label),
                  subtitle: Text(
                    _externalTrackSubtitle(
                      lang: track.lang,
                      format: track.format,
                      sourceLabel: track.sourceLabel,
                    ),
                  ),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    unawaited(_selectExternalAudio(track));
                  },
                ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _showSubtitlePicker() async {
    final embedded = _player.state.tracks.subtitle;
    final externals = widget.target.externalSubtitles;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF15151C),
      builder: (sheetContext) {
        return SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: <Widget>[
              const ListTile(dense: true, title: Text('Subtitles')),
              ListTile(
                leading: const Icon(Icons.subtitles_off),
                title: const Text('Off'),
                selected: _player.state.track.subtitle.id == 'no',
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  unawaited(_player.selectSubtitleTrack(SubtitleTrack.no()));
                },
              ),
              for (final track in embedded)
                ListTile(
                  leading: const Icon(Icons.subtitles),
                  title: Text(_subtitleLabel(track)),
                  subtitle: Text(track.codec ?? 'embedded'),
                  selected: _player.state.track.subtitle.id == track.id,
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    unawaited(_player.selectSubtitleTrack(track));
                  },
                ),
              for (final track in externals)
                ListTile(
                  leading: const Icon(Icons.file_download_outlined),
                  title: Text(track.label),
                  subtitle: Text(
                    _externalTrackSubtitle(
                      lang: track.lang,
                      format: track.format,
                      sourceLabel: track.sourceLabel,
                    ),
                  ),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    unawaited(_selectExternalSubtitle(track));
                  },
                ),
              if (embedded.isEmpty && externals.isEmpty)
                const ListTile(title: Text('No subtitles available')),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.folder_open),
                title: const Text('Load subtitle file…'),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  unawaited(_pickSubtitleFile());
                },
              ),
              ListTile(
                leading: const Icon(Icons.cloud_download_outlined),
                title: const Text('Download subtitles…'),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  unawaited(_downloadSubtitles());
                },
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _selectExternalSubtitle(catalog.SubtitleTrack track) async {
    final localPath = track.localPath;
    if (localPath != null && localPath.isNotEmpty) {
      try {
        await _player.selectLocalSubtitle(
          path: localPath,
          label: track.label,
          lang: track.lang,
        );
      } catch (error) {
        _showSnack('Could not load subtitles: $error');
      }
      return;
    }

    if (track.storageKey.isEmpty) {
      return;
    }

    final sourceType = track.sourceType ?? widget.target.sourceType;
    final sourceId = track.sourceId ?? widget.target.sourceId;

    // A track owned by a different source than the playing video is fetched to
    // a local temp file first, so libmpv never has to reach across sources.
    if (_isForeignSource(sourceType, sourceId)) {
      final path = await _fetchTrackToTemp(
        storageKey: track.storageKey,
        storageId: track.storageId,
        sourceType: sourceType,
        sourceId: sourceId,
        format: track.format,
        kind: 'sub',
      );
      if (path == null) {
        _showSnack('Could not download subtitles from ${track.sourceLabel}.');
        return;
      }
      try {
        await _player.selectLocalSubtitle(
          path: path,
          label: track.label,
          lang: track.lang,
        );
      } catch (error) {
        _showSnack('Could not load subtitles: $error');
      }
      return;
    }

    final uri = await _resolveStreamUrl(
      sourceType: sourceType,
      sourceId: sourceId,
      storageKey: track.storageKey,
      storageId: track.storageId,
    );
    if (uri == null) {
      return;
    }

    try {
      await _player.selectExternalSubtitle(
        presignedSubUrl: uri,
        label: track.label,
        lang: track.lang,
      );
    } catch (error) {
      _showSnack('Could not load subtitles: $error');
    }
  }

  Future<void> _selectExternalAudio(catalog.AudioTrack track) async {
    final localPath = track.localPath;
    if (localPath != null && localPath.isNotEmpty) {
      try {
        await _player.selectLocalAudio(
          path: localPath,
          label: track.label,
          lang: track.lang,
        );
      } catch (error) {
        _showSnack('Could not load audio track: $error');
      }
      return;
    }

    if (track.storageKey.isEmpty) {
      return;
    }

    final sourceType = track.sourceType ?? widget.target.sourceType;
    final sourceId = track.sourceId ?? widget.target.sourceId;

    if (_isForeignSource(sourceType, sourceId)) {
      final path = await _fetchTrackToTemp(
        storageKey: track.storageKey,
        storageId: track.storageId,
        sourceType: sourceType,
        sourceId: sourceId,
        format: track.format,
        kind: 'audio',
      );
      if (path == null) {
        _showSnack('Could not download audio from ${track.sourceLabel}.');
        return;
      }
      try {
        await _player.selectLocalAudio(
          path: path,
          label: track.label,
          lang: track.lang,
        );
      } catch (error) {
        _showSnack('Could not load audio track: $error');
      }
      return;
    }

    final uri = await _resolveStreamUrl(
      sourceType: sourceType,
      sourceId: sourceId,
      storageKey: track.storageKey,
      storageId: track.storageId,
    );
    if (uri == null) {
      return;
    }

    try {
      await _player.selectExternalAudio(
        presignedAudioUrl: uri,
        label: track.label,
        lang: track.lang,
      );
    } catch (error) {
      _showSnack('Could not load audio track: $error');
    }
  }

  // ---------------------------------------------------------------------------
  // Cross-source external track routing
  // ---------------------------------------------------------------------------

  /// Whether a track's owning [type]/[sourceId] differs from the playing video.
  bool _isForeignSource(MediaSourceType type, String? sourceId) {
    final target = widget.target;
    if (sourceId != null &&
        target.sourceId != null &&
        sourceId != target.sourceId) {
      return true;
    }
    return type != target.sourceType;
  }

  /// Builds a stream/download URL for a track using its *owning* source.
  Future<Uri?> _resolveStreamUrl({
    required MediaSourceType sourceType,
    required String? sourceId,
    required String storageKey,
    String? storageId,
  }) async {
    if (sourceType == MediaSourceType.medeaServer) {
      final client = widget.runtime?.serverFor(sourceId) ?? widget.serverClient;
      final sid = storageId ?? widget.target.storageId;
      if (client == null || sid == null || sid.isEmpty) {
        _showSnack('No server connection for that track.');
        return null;
      }
      try {
        return await client.getStreamUrl(sid, storageKey);
      } on MedeaServerException catch (error) {
        _showSnack('Could not load track: ${error.message}');
        return null;
      }
    }
    final client = widget.runtime?.s3For(sourceId) ?? widget.s3;
    if (client == null) {
      return null;
    }
    return client.presignGetUrl(storageKey, expires: _presignLifetime);
  }

  /// Downloads a foreign-source track into `<appSupportDir>/medea/temp_tracks/`
  /// and returns its local path, or `null` on failure.
  Future<String?> _fetchTrackToTemp({
    required String storageKey,
    String? storageId,
    required MediaSourceType sourceType,
    required String? sourceId,
    required String format,
    required String kind,
  }) async {
    final cacheKey =
        '${sourceId ?? sourceType.name}|${storageId ?? ''}|$storageKey';
    final cached = _tempTrackPaths[cacheKey];
    if (cached != null) {
      final file = File(cached);
      if (await file.exists()) {
        return cached;
      }
    }

    final Directory dir;
    try {
      final base = await getApplicationSupportDirectory();
      dir = Directory('${base.path}/medea/temp_tracks');
      await dir.create(recursive: true);
    } catch (error) {
      debugPrint('WatchScreen: temp_tracks unavailable: $error');
      return null;
    }

    final bytes = await _downloadTrackBytes(
      storageKey: storageKey,
      storageId: storageId,
      sourceType: sourceType,
      sourceId: sourceId,
    );
    if (bytes == null || bytes.isEmpty) {
      return null;
    }

    final extension = _trackExtension(format, storageKey);
    final name = _sanitizeTrackName(storageKey, kind);
    final file = File('${dir.path}/$name.$extension');
    try {
      await file.writeAsBytes(bytes, flush: true);
    } catch (error) {
      debugPrint('WatchScreen: failed to write temp track: $error');
      return null;
    }
    _tempTrackPaths[cacheKey] = file.path;
    return file.path;
  }

  /// Fetches raw bytes for [storageKey] from its owning source.
  Future<List<int>?> _downloadTrackBytes({
    required String storageKey,
    String? storageId,
    required MediaSourceType sourceType,
    required String? sourceId,
  }) async {
    try {
      if (sourceType == MediaSourceType.medeaServer) {
        final client =
            widget.runtime?.serverFor(sourceId) ?? widget.serverClient;
        final sid = storageId ?? widget.target.storageId;
        if (client == null || sid == null || sid.isEmpty) {
          return null;
        }
        final url = await client.getStreamUrl(sid, storageKey);
        final response = await http.get(url);
        if (response.statusCode != 200) {
          debugPrint(
            'WatchScreen: track download HTTP ${response.statusCode}',
          );
          return null;
        }
        return response.bodyBytes;
      }
      final client = widget.runtime?.s3For(sourceId) ?? widget.s3;
      if (client == null) {
        return null;
      }
      return await client.getObject(storageKey);
    } catch (error) {
      debugPrint('WatchScreen: failed to download track: $error');
      return null;
    }
  }

  /// Best-effort file extension for a track (from its declared format, then the
  /// object key). Falls back to `bin`, which libmpv still probes by content.
  static String _trackExtension(String format, String storageKey) {
    final fmt = format.trim().toLowerCase();
    if (fmt.isNotEmpty && fmt.length <= 4 && !fmt.contains(' ')) {
      return fmt;
    }
    final lower = storageKey.toLowerCase();
    final dot = lower.lastIndexOf('.');
    if (dot >= 0 && dot < lower.length - 1 && lower.length - dot <= 6) {
      final ext = lower.substring(dot + 1);
      if (ext.isNotEmpty && !ext.contains('/')) {
        return ext;
      }
    }
    return 'bin';
  }

  static String _sanitizeTrackName(String storageKey, String kind) {
    final safe = storageKey.replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_');
    final trimmed = safe.length > 48 ? safe.substring(safe.length - 48) : safe;
    final stamp = DateTime.now().microsecondsSinceEpoch;
    return '${kind}_${trimmed.isEmpty ? 'track' : trimmed}_$stamp';
  }

  /// Compact `English (.srt) • from OCI Server` descriptor for a track badge.
  static String _externalTrackSubtitle({
    required String lang,
    required String format,
    required String? sourceLabel,
  }) {
    final codec = format.trim();
    final descriptor = lang.isEmpty
        ? (codec.isEmpty ? 'External' : codec)
        : (codec.isEmpty ? lang : '$lang ($codec)');
    final label = sourceLabel?.trim() ?? '';
    return label.isEmpty ? descriptor : '$descriptor • from $label';
  }

  Future<void> _cleanupTempTracks() async {
    final paths = _tempTrackPaths.values.toList(growable: false);
    _tempTrackPaths.clear();
    for (final path in paths) {
      try {
        final file = File(path);
        if (await file.exists()) {
          await file.delete();
        }
      } catch (_) {
        // Best effort.
      }
    }
    try {
      final base = await getApplicationSupportDirectory();
      final dir = Directory('${base.path}/medea/temp_tracks');
      if (await dir.exists() && await dir.list().isEmpty) {
        await dir.delete();
      }
    } catch (_) {
      // Best effort; leftover empty temp dir is harmless.
    }
  }

  // ---------------------------------------------------------------------------
  // Subtitle file / download (VLC-style)
  // ---------------------------------------------------------------------------

  static const List<String> _subtitleExtensions = <String>[
    'srt',
    'ass',
    'ssa',
    'vtt',
  ];

  /// Opens a subtitle-filtered file picker and loads the choice immediately.
  Future<void> _pickSubtitleFile() async {
    try {
      final file = await FilePicker.pickFile(
        dialogTitle: 'Select a subtitle file',
        type: FileType.custom,
        allowedExtensions: _subtitleExtensions,
      );
      final path = file?.path;
      if (path == null) {
        return;
      }
      await _player.selectLocalSubtitle(
        path: path,
        label: file!.name,
        lang: _guessSubtitleLanguage(file.name),
      );
      _flashFeedback(
        const _GestureFeedback(
          'Subtitle loaded',
          Alignment.center,
          Icons.subtitles,
        ),
      );
    } catch (error) {
      _showSnack('Could not load the subtitle file: $error');
    }
  }

  /// Opens the OpenSubtitles search dialog, downloads the chosen result into
  /// app storage, and loads it into the player.
  Future<void> _downloadSubtitles() async {
    final key = widget.openSubtitlesApiKey?.trim() ?? '';
    if (key.isEmpty) {
      await _showMissingKeyDialog();
      return;
    }

    final picked = await showDialog<RemoteSubtitleResult>(
      context: context,
      barrierColor: Colors.black54,
      builder: (dialogContext) => _SubtitleSearchDialog(
        apiKey: key,
        initialQuery: widget.target.title,
        season: widget.target.season,
        episode: widget.target.episode,
      ),
    );
    if (picked == null || !mounted) {
      return;
    }
    await _downloadAndLoad(picked, key);
  }

  Future<void> _downloadAndLoad(
    RemoteSubtitleResult result,
    String apiKey,
  ) async {
    final client = OpenSubtitlesClient(apiKey: apiKey);
    try {
      final support = await getApplicationSupportDirectory();
      final folder = Directory(
        '${support.path}/medea/subtitles/${widget.target.itemId}',
      );
      if (!await folder.exists()) {
        await folder.create(recursive: true);
      }
      final extension = _subtitleExtension(result.fileName);
      final savePath = '${folder.path}/${result.fileId}.$extension';
      await client.downloadSubtitle(
        fileId: result.fileId,
        savePath: savePath,
      );
      if (!mounted) {
        return;
      }
      await _player.selectLocalSubtitle(
        path: savePath,
        label: result.fileName,
        lang: result.language,
      );
      _flashFeedback(
        const _GestureFeedback(
          'Subtitle downloaded',
          Alignment.center,
          Icons.cloud_done_outlined,
        ),
      );
    } on OpenSubtitlesException catch (error) {
      _showSnack(error.message);
    } catch (error) {
      _showSnack('Could not download subtitles: $error');
    } finally {
      client.dispose();
    }
  }

  Future<void> _showMissingKeyDialog() async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF15151C),
        title: const Text('Subtitle downloads need a key'),
        content: const Text(
          'In-app subtitle downloads use OpenSubtitles. Add a free API key '
          'from opensubtitles.com/consumers under Settings \u2192 '
          'OpenSubtitles API Key, then try again.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Got it'),
          ),
        ],
      ),
    );
  }

  void _showSnack(String message) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  static String _subtitleExtension(String fileName) {
    final lower = fileName.toLowerCase();
    if (lower.endsWith('.ass')) {
      return 'ass';
    }
    if (lower.endsWith('.ssa')) {
      return 'ssa';
    }
    if (lower.endsWith('.vtt')) {
      return 'vtt';
    }
    return 'srt';
  }

  /// Best-effort language guess from a subtitle file name.
  static String _guessSubtitleLanguage(String fileName) {
    final lower = fileName.toLowerCase();
    const codes = <String>['en', 'hi', 'bn', 'ja', 'es', 'fr'];
    for (final code in codes) {
      if (RegExp('[._-]$code(?:\\.|_|-|\\b)').hasMatch(lower)) {
        return code;
      }
    }
    return 'en';
  }

  // ---------------------------------------------------------------------------
  // Lifecycle
  // ---------------------------------------------------------------------------

  @override
  void dispose() {
    _disposed = true;
    _controlsTimer?.cancel();
    _feedbackTimer?.cancel();
    unawaited(_cleanupTempTracks());
    unawaited(_systemVolumeSub?.cancel() ?? Future<void>.value());
    if (_isMobile) {
      unawaited(VolumeController.instance.removeListener());
      try {
        // Restore Android's native volume slider for the rest of the app.
        VolumeController.instance.showSystemUI = true;
      } catch (_) {
        // Channel unavailable; ignore.
      }
    }
    _restoreMobileChrome();
    if (_isMobile) {
      try {
        unawaited(
          ScreenBrightness.instance
              .resetApplicationScreenBrightness()
              .catchError((Object _) {}),
        );
      } catch (_) {
        // Never touch screen_brightness on desktop.
      }
    }
    try {
      unawaited(WakelockPlus.disable().catchError((Object _) {}));
    } catch (_) {
      // Platform channel unavailable; ignore.
    }
    final duration = _duration.value;
    if (duration.inSeconds > 0) {
      unawaited(
        widget.progressController.updateProgress(
          itemId: widget.target.itemId,
          positionSec: _position.value.inSeconds,
          durationSec: duration.inSeconds,
          forceSync: true,
        ),
      );
    }
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    unawaited(_player.dispose());
    _position.dispose();
    _duration.dispose();
    _playing.dispose();
    _buffering.dispose();
    _volume.dispose();
    _rate.dispose();
    _scrubMillis.dispose();
    _controlsVisible.dispose();
    _feedback.dispose();
    _seekDragPreview.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: CallbackShortcuts(
        bindings: _shortcuts(),
        child: Focus(
          autofocus: true,
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              Video(
                controller: _videoController,
                controls: NoVideoControls,
                fit: BoxFit.contain,
                fill: Colors.black,
              ),
              _gestureLayer(),
              _feedbackHud(),
              _seekPreviewHud(),
              if (_errorMessage != null) _errorOverlay(),
              _topBar(context),
              _bottomBar(),
              _bufferingIndicator(),
            ],
          ),
        ),
      ),
    );
  }

  Map<ShortcutActivator, VoidCallback> _shortcuts() {
    return <ShortcutActivator, VoidCallback>{
      const SingleActivator(LogicalKeyboardKey.space): _togglePlay,
      const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
          _seekRelative(const Duration(seconds: -5)),
      const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
          _seekRelative(const Duration(seconds: 5)),
      const SingleActivator(LogicalKeyboardKey.arrowLeft, shift: true): () =>
          _seekRelative(const Duration(seconds: -30)),
      const SingleActivator(LogicalKeyboardKey.arrowRight, shift: true): () =>
          _seekRelative(const Duration(seconds: 30)),
      const SingleActivator(LogicalKeyboardKey.arrowUp): () => _changeVolume(5),
      const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
          _changeVolume(-5),
      const SingleActivator(LogicalKeyboardKey.keyM): _toggleMute,
      const SingleActivator(LogicalKeyboardKey.escape): _handleEscape,
    };
  }

  Widget _topBar(BuildContext context) {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: _controlsVisibility(
        DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[Colors.black87, Colors.transparent],
          ),
        ),
        child: SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            child: Row(
              children: <Widget>[
                IconButton(
                  tooltip: 'Back',
                  icon: const Icon(Icons.arrow_back),
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        widget.target.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (widget.target.subtitle != null)
                        Text(
                          widget.target.subtitle!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12,
                            color: Colors.white70,
                          ),
                        ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Audio track',
                  icon: const Icon(Icons.audiotrack),
                  onPressed: _showAudioPicker,
                ),
                IconButton(
                  tooltip: 'Subtitles',
                  icon: const Icon(Icons.subtitles_outlined),
                  onPressed: _showSubtitlePicker,
                ),
                if (_isMobile)
                  IconButton(
                    tooltip: _orientationLabel(_orientationMode),
                    icon: Icon(_orientationIcon(_orientationMode)),
                    onPressed: _cycleOrientation,
                  ),
                _speedButton(),
                if (Platform.isLinux)
                  IconButton(
                    tooltip: 'Open in external mpv',
                    icon: const Icon(Icons.open_in_new),
                    onPressed: _openInMpv,
                  ),
              ],
            ),
          ),
        ),
        ),
      ),
    );
  }

  Widget _speedButton() {
    return ValueListenableBuilder<double>(
      valueListenable: _rate,
      builder: (context, rate, _) {
        return PopupMenuButton<double>(
          tooltip: 'Playback speed',
          onSelected: _setRate,
          icon: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Icon(Icons.speed),
              const SizedBox(width: 2),
              Text(_formatRate(rate), style: const TextStyle(fontSize: 12)),
            ],
          ),
          itemBuilder: (context) => <PopupMenuEntry<double>>[
            for (final speed in _speeds)
              PopupMenuItem<double>(
                value: speed,
                child: Text(_formatRate(speed)),
              ),
          ],
        );
      },
    );
  }

  Widget _bottomBar() {
    return Positioned(
      bottom: 0,
      left: 0,
      right: 0,
      child: _controlsVisibility(
        DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.bottomCenter,
            end: Alignment.topCenter,
            colors: <Color>[Colors.black87, Colors.transparent],
          ),
        ),
        child: SafeArea(
          top: false,
          child: AnimatedBuilder(
            animation: Listenable.merge(<Listenable>[
              _position,
              _duration,
              _playing,
              _volume,
              _scrubMillis,
            ]),
            builder: (context, _) {
              final durationMs = _duration.value.inMilliseconds.toDouble();
              final livePositionMs = _position.value.inMilliseconds.toDouble();
              final upper = durationMs > 0 ? durationMs : 0.0;
              final shownPositionMs = (_scrubMillis.value ?? livePositionMs)
                  .clamp(0.0, upper);
              final max = durationMs > 0 ? durationMs : 1.0;
              return Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Text(
                          _formatDuration(
                            Duration(milliseconds: shownPositionMs.round()),
                          ),
                          style: const TextStyle(fontSize: 12),
                        ),
                        Expanded(
                          child: Slider(
                            value: shownPositionMs.clamp(0.0, max),
                            max: max,
                            onChangeStart: (value) =>
                                _scrubMillis.value = value,
                            onChanged: (value) => _scrubMillis.value = value,
                            onChangeEnd: (value) {
                              _scrubMillis.value = null;
                              unawaited(
                                _player.seek(
                                  Duration(milliseconds: value.round()),
                                ),
                              );
                            },
                          ),
                        ),
                        Text(
                          _formatDuration(_duration.value),
                          style: const TextStyle(fontSize: 12),
                        ),
                      ],
                    ),
                    Row(
                      children: <Widget>[
                        IconButton(
                          tooltip: 'Play / pause',
                          onPressed: _togglePlay,
                          icon: Icon(
                            _playing.value ? Icons.pause : Icons.play_arrow,
                          ),
                        ),
                        IconButton(
                          tooltip: 'Back 5s',
                          onPressed: () =>
                              _seekRelative(const Duration(seconds: -5)),
                          icon: const Icon(Icons.replay_5),
                        ),
                        IconButton(
                          tooltip: 'Forward 5s',
                          onPressed: () =>
                              _seekRelative(const Duration(seconds: 5)),
                          icon: const Icon(Icons.forward_5),
                        ),
                        IconButton(
                          tooltip: 'Mute',
                          onPressed: _toggleMute,
                          icon: Icon(
                            _volume.value <= 0
                                ? Icons.volume_off
                                : (_volume.value < 50
                                      ? Icons.volume_down
                                      : Icons.volume_up),
                          ),
                        ),
                        Expanded(
                          child: Slider(
                            value: _volume.value.clamp(0.0, 100.0),
                            max: 100,
                            onChanged: (value) {
                              unawaited(_setVolumePercent(value));
                            },
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              );
            },
          ),
        ),
        ),
      ),
    );
  }

  Widget _bufferingIndicator() {
    return ValueListenableBuilder<bool>(
      valueListenable: _buffering,
      builder: (context, buffering, _) {
        if (!buffering) {
          return const SizedBox.shrink();
        }
        return const IgnorePointer(
          child: Center(child: CircularProgressIndicator()),
        );
      },
    );
  }

  Widget _errorOverlay() {
    return Positioned.fill(
      child: ColoredBox(
        color: Colors.black.withValues(alpha: 0.85),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                const Icon(Icons.error_outline, size: 40),
                const SizedBox(height: 12),
                Text(
                  _errorMessage ?? 'Playback error',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: () => Navigator.of(context).maybePop(),
                  child: const Text('Back to library'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Formatting helpers
  // ---------------------------------------------------------------------------

  static String _formatRate(double rate) {
    final text = rate == rate.roundToDouble()
        ? rate.toStringAsFixed(1)
        : rate.toString();
    return '${text}x';
  }

  static String _formatOffset(Duration delta) {
    final seconds = (delta.inMilliseconds / 1000).round();
    return '${seconds > 0 ? '+' : '-'}${seconds.abs()}s';
  }

  static String _formatDuration(Duration duration) {
    final total = duration.inSeconds;
    final hours = total ~/ 3600;
    final minutes = (total % 3600) ~/ 60;
    final seconds = total % 60;
    final mm = minutes.toString().padLeft(2, '0');
    final ss = seconds.toString().padLeft(2, '0');
    if (hours > 0) {
      return '${hours.toString().padLeft(2, '0')}:$mm:$ss';
    }
    return '$mm:$ss';
  }

  static String _audioLabel(AudioTrack track) {
    final title = track.title;
    if (title != null && title.isNotEmpty) {
      return title;
    }
    final language = track.language;
    if (language != null && language.isNotEmpty) {
      return 'Audio ($language)';
    }
    return 'Audio ${track.id}';
  }

  static String _subtitleLabel(SubtitleTrack track) {
    final title = track.title;
    if (title != null && title.isNotEmpty) {
      return title;
    }
    final language = track.language;
    if (language != null && language.isNotEmpty) {
      return 'Subtitle ($language)';
    }
    return 'Subtitle ${track.id}';
  }
}

/// Transient badge shown for double-tap seeks and volume drags.
class _GestureFeedback {
  const _GestureFeedback(this.text, this.alignment, this.icon);

  final String text;
  final Alignment alignment;
  final IconData icon;
}

/// Compact, dark VLC-style dialog for searching OpenSubtitles.
///
/// Returns the chosen [RemoteSubtitleResult] via `Navigator.pop` so the caller
/// owns downloading and loading into the player.
class _SubtitleSearchDialog extends StatefulWidget {
  const _SubtitleSearchDialog({
    required this.apiKey,
    required this.initialQuery,
    this.season,
    this.episode,
  });

  final String apiKey;
  final String initialQuery;
  final int? season;
  final int? episode;

  @override
  State<_SubtitleSearchDialog> createState() => _SubtitleSearchDialogState();
}

class _SubtitleSearchDialogState extends State<_SubtitleSearchDialog> {
  static const List<String> _languages = <String>[
    'en',
    'hi',
    'bn',
    'ja',
    'es',
    'fr',
  ];

  static const Map<String, String> _languageNames = <String, String>{
    'en': 'English',
    'hi': 'Hindi',
    'bn': 'Bengali',
    'ja': 'Japanese',
    'es': 'Spanish',
    'fr': 'French',
  };

  late final OpenSubtitlesClient _client;
  late final TextEditingController _query;
  String _language = 'en';
  bool _loading = false;
  String? _error;
  List<RemoteSubtitleResult> _results = const <RemoteSubtitleResult>[];

  @override
  void initState() {
    super.initState();
    _client = OpenSubtitlesClient(apiKey: widget.apiKey);
    _query = TextEditingController(text: widget.initialQuery);
  }

  @override
  void dispose() {
    _client.dispose();
    _query.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final query = _query.text.trim();
    if (query.isEmpty || _loading) {
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await _client.searchSubtitles(
        query: query,
        language: _language,
        season: widget.season,
        episode: widget.episode,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _results = results;
        _loading = false;
      });
    } on OpenSubtitlesException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _error = error.message;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _error = 'Search failed: $error';
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final episodeCode = (widget.season != null && widget.episode != null)
        ? 'S${widget.season!.toString().padLeft(2, '0')} '
              'E${widget.episode!.toString().padLeft(2, '0')}'
        : null;

    return Dialog(
      backgroundColor: const Color(0xFF15151C),
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: SizedBox(
        width: 480,
        height: 500,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  const Icon(Icons.cloud_download_outlined, size: 20),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'Download subtitles',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (episodeCode != null)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: Text(
                        episodeCode,
                        style: const TextStyle(
                          fontSize: 12,
                          color: Colors.white54,
                        ),
                      ),
                    ),
                  IconButton(
                    tooltip: 'Close',
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              TextField(
                controller: _query,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => _search(),
                decoration: const InputDecoration(
                  hintText: 'Movie or show title',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: <Widget>[
                  Expanded(
                    child: DropdownButton<String>(
                      value: _language,
                      isExpanded: true,
                      items: <DropdownMenuItem<String>>[
                        for (final code in _languages)
                          DropdownMenuItem<String>(
                            value: code,
                            child: Text('${_languageNames[code]} ($code)'),
                          ),
                      ],
                      onChanged: _loading
                          ? null
                          : (value) {
                              if (value != null) {
                                setState(() => _language = value);
                              }
                            },
                    ),
                  ),
                  const SizedBox(width: 10),
                  FilledButton.icon(
                    onPressed: _loading ? null : _search,
                    icon: _loading
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.search),
                    label: const Text('Search'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Expanded(child: _buildResults()),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildResults() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Text(
          _error!,
          textAlign: TextAlign.center,
          style: const TextStyle(color: Colors.redAccent),
        ),
      );
    }
    if (_results.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: 16),
          child: Text(
            'Search to find subtitles for this title.',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.white54),
          ),
        ),
      );
    }

    return ListView.separated(
      itemCount: _results.length,
      separatorBuilder: (_, index) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final result = _results[index];
        return InkWell(
          onTap: () => Navigator.of(context).pop(result),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        result.fileName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: <Widget>[
                          _badge(result.language.toUpperCase()),
                          Text(
                            '${result.downloadCount} downloads',
                            style: const TextStyle(
                              fontSize: 11,
                              color: Colors.white54,
                            ),
                          ),
                          if (result.hearingImpaired) _badge('HI'),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                const Icon(Icons.download_rounded),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _badge(String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: Colors.white12,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        text,
        style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w600),
      ),
    );
  }
}
