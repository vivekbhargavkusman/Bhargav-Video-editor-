import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:video_player/video_player.dart';

import 'media.dart';
import 'timeline.dart';

/// Plays the timeline with one video player that follows the playhead.
class Preview extends ChangeNotifier {
  Preview(this.timeline, this.proxies);

  final Timeline timeline;
  final Proxies proxies;

  /// Player of the file under the playhead; null while it is loading.
  VideoPlayerController? video;

  /// Playhead, in timeline seconds.
  double position = 0;
  bool playing = false;

  /// Set when the file under the playhead cannot be played.
  String? problem;

  String? _loaded;
  Clip? _running; // the clip the player is playing right now
  ({String source, double seconds})? _peek;
  Timer? _ticker;
  final _clock = Stopwatch();
  bool _busy = false;
  bool _dirty = false;
  bool _disposed = false;

  /// Width / height of the video of [source], or null until the player has it.
  double? aspectOf(String source) =>
      _loaded == source || _loaded == proxies.playable(source)
          ? video?.value.aspectRatio
          : null;

  /// The clip on screen, or null while a trim handle shows another picture.
  Clip? get current {
    if (_peek != null) return null;
    final i = timeline.indexAt(position);
    return i < 0 ? null : timeline.clips[i];
  }

  Future<void> seek(double seconds) async {
    _peek = null;
    position = seconds.clamp(0.0, timeline.duration);
    notifyListeners();
    await refresh();
  }

  /// Shows one picture of a source without moving the playhead (trimming).
  Future<void> peek(String source, double seconds) async {
    _peek = (source: source, seconds: seconds);
    await refresh();
  }

  Future<void> play() async {
    if (timeline.clips.isEmpty || playing) return;
    _peek = null;
    if (position >= timeline.duration - 0.05) position = 0;
    playing = true;
    notifyListeners();
    await refresh();
    if (!playing || _disposed) return;
    _clock
      ..reset()
      ..start();
    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(milliseconds: 33), (_) => _tick());
  }

  Future<void> pause() async {
    if (!playing) return;
    playing = false;
    _running = null;
    _ticker?.cancel();
    notifyListeners();
    await video?.pause();
    await refresh();
  }

  void _tick() {
    if (!playing || _disposed) return;
    final elapsed = _clock.elapsedMicroseconds / 1e6;
    _clock.reset();
    if (_busy) return; // another file is loading, so time stands still
    final i = timeline.indexAt(position);
    if (i < 0) {
      pause();
      return;
    }
    final clip = timeline.clips[i];
    final start = timeline.offsetOf(i);
    var next = position + elapsed;
    // Follow the player's clock so that sound and playhead stay together.
    final player = video;
    if (player != null &&
        identical(clip, _running) &&
        player.value.isPlaying) {
      final at = player.value.position.inMicroseconds / 1e6;
      final heard = start + (at - clip.start) / clip.speed;
      final drift = (heard - next).abs();
      if (drift > 0.15 && drift < 1) next = heard;
    }
    if (next < start + clip.duration - 0.01) {
      position = next;
      if (clip.fadeIn > 0 || clip.fadeOut > 0) {
        player?.setVolume(_volumeAt(clip, next - start));
      }
      notifyListeners();
    } else if (i < timeline.clips.length - 1) {
      position = timeline.offsetOf(i + 1);
      notifyListeners();
      refresh();
    } else {
      position = timeline.duration;
      notifyListeners();
      pause();
    }
  }

  /// Makes the player match the playhead. Calls made meanwhile are merged.
  Future<void> refresh() async {
    _dirty = true;
    if (_busy) return;
    _busy = true;
    try {
      while (_dirty && !_disposed) {
        _dirty = false;
        await _apply();
      }
    } catch (_) {
      problem = 'The preview cannot play this video';
    } finally {
      _busy = false;
    }
    notifyListeners();
  }

  Future<void> _apply() async {
    final peek = _peek;
    if (peek != null) {
      await _load(proxies.playable(peek.source));
      await video?.pause();
      await video?.seekTo(_time(peek.seconds));
      return;
    }
    final i = timeline.indexAt(position);
    if (i < 0) {
      await _load(null);
      return;
    }
    final clip = timeline.clips[i];
    if (clip.isPicture) {
      // The editor shows the photo itself; the player only has to be quiet.
      _running = null;
      await video?.pause();
      return;
    }
    await _load(proxies.playable(clip.path));
    final player = video;
    if (player == null) return;
    final local = (position - timeline.offsetOf(i)).clamp(0.0, clip.duration);
    final wanted = clip.sourceAt(local);
    if (!playing || clip.isStill) {
      _running = null;
      await player.pause();
      await player.seekTo(_time(wanted));
      return;
    }
    if (identical(clip, _running)) return;
    _running = clip;
    final at = player.value.position.inMicroseconds / 1e6;
    // A cut inside a running video needs no seek, which avoids a stutter.
    if (!player.value.isPlaying || (at - wanted).abs() > 0.25) {
      await player.seekTo(_time(wanted));
    }
    await player.setPlaybackSpeed(clip.speed);
    await player.setVolume(_volumeAt(clip, local));
    if (playing) await player.play();
  }

  Future<void> _load(String? file) async {
    if (file == _loaded) return;
    final old = video;
    video = null;
    _loaded = file;
    _running = null;
    problem = null;
    notifyListeners();
    await old?.dispose();
    if (file == null) return;
    final next = VideoPlayerController.file(File(file));
    try {
      await next.initialize();
    } catch (_) {
      await next.dispose();
      problem = 'The preview cannot play this video';
      return;
    }
    if (_disposed) {
      await next.dispose();
      return;
    }
    video = next;
    notifyListeners();
  }

  static Duration _time(double seconds) =>
      Duration(microseconds: (seconds * 1e6).round());

  /// Volume [local] seconds into the clip, including its fades.
  static double _volumeAt(Clip clip, double local) {
    var level = clip.volume;
    if (clip.fadeIn > 0 && local < clip.fadeIn) level *= local / clip.fadeIn;
    final left = clip.duration - local;
    if (clip.fadeOut > 0 && left < clip.fadeOut) level *= left / clip.fadeOut;
    return level.clamp(0.0, 1.0);
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _ticker?.cancel();
    video?.dispose();
    super.dispose();
  }
}
