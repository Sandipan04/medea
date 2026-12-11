import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:screen_brightness/screen_brightness.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../core/catalog/catalog_models.dart' as catalog;
import '../../core/catalog/progress_controller.dart';
import '../../core/player/medea_player.dart';
import '../../core/player/playback_target.dart';
import '../../core/s3/s3_client.dart';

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
  });

  final PlaybackTarget target;
  final S3Client s3;
  final ProgressController progressController;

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

  /// Locks to landscape and hides system bars for immersive mobile playback.
  void _applyMobileChrome() {
    if (!_isMobile) {
      return;
    }
    unawaited(
      SystemChrome.setPreferredOrientations(<DeviceOrientation>[
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]),
    );
    unawaited(
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky),
    );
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
        if (!_disposed) {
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
    if (widget.target.storageKey.isEmpty) {
      setState(() => _errorMessage = 'This title has no video file.');
      return;
    }

    final uri = widget.s3.presignGetUrl(
      widget.target.storageKey,
      expires: _presignLifetime,
    );
    _presignedUrl = uri;
    final resume = widget.progressController.resumePositionFor(
      widget.target.itemId,
    );

    try {
      await _player.openStream(uri, startAt: resume);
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
    final next = (_player.state.volume - details.delta.dy / height * 100)
        .clamp(0.0, 100.0)
        .toDouble();
    _muted = next <= 0;
    _volume.value = next;
    unawaited(_player.setVolume(next));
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
    final current = _player.state.volume;
    final next = (current + delta).clamp(0.0, 100.0);
    if (next > 0) {
      _muted = false;
    }
    unawaited(_player.setVolume(next));
  }

  void _toggleMute() {
    if (_muted) {
      _muted = false;
      unawaited(
        _player.setVolume(_volumeBeforeMute <= 0 ? 100 : _volumeBeforeMute),
      );
    } else {
      final current = _player.state.volume;
      _volumeBeforeMute = current <= 0 ? 100 : current;
      _muted = true;
      unawaited(_player.setVolume(0));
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
    final url = _presignedUrl;
    if (url == null) {
      return;
    }
    await _player.pause();
    try {
      await Process.start('mpv', <String>[
        '--hwdec=vaapi',
        '--force-media-title=${widget.target.title}',
        url.toString(),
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
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF15151C),
      builder: (sheetContext) {
        return SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: <Widget>[
              const ListTile(dense: true, title: Text('Audio track')),
              if (audioTracks.isEmpty)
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
                  subtitle: Text('${track.lang} · ${track.format}'),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    unawaited(_selectExternalSubtitle(track));
                  },
                ),
              if (embedded.isEmpty && externals.isEmpty)
                const ListTile(title: Text('No subtitles available')),
            ],
          ),
        );
      },
    );
  }

  Future<void> _selectExternalSubtitle(catalog.SubtitleTrack track) async {
    if (track.storageKey.isEmpty) {
      return;
    }
    final uri = widget.s3.presignGetUrl(
      track.storageKey,
      expires: _presignLifetime,
    );
    try {
      await _player.selectExternalSubtitle(
        presignedSubUrl: uri,
        label: track.label,
        lang: track.lang,
      );
    } catch (error) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not load subtitles: $error')),
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Lifecycle
  // ---------------------------------------------------------------------------

  @override
  void dispose() {
    _disposed = true;
    _controlsTimer?.cancel();
    _feedbackTimer?.cancel();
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
                              _muted = value <= 0;
                              unawaited(_player.setVolume(value));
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
