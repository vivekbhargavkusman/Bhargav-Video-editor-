import 'dart:convert';
import 'dart:math' as math;

/// One piece of a source video on the timeline. Times are in seconds.
class Clip {
  const Clip({
    required this.path,
    required this.name,
    required this.start,
    required this.end,
    required this.hasAudio,
    double? sourceLength,
    this.speed = 1,
    this.volume = 1,
    this.fadeIn = 0,
    this.fadeOut = 0,
    this.still,
  }) : sourceLength = sourceLength ?? end;

  final String path, name;

  /// Part of the source that is used. A freeze frame runs from 0 to the time
  /// it is held.
  final double start, end;

  /// Full length of the source file.
  final double sourceLength;
  final bool hasAudio;
  final double speed, volume, fadeIn, fadeOut;

  /// Source time of the picture held by a freeze frame; null for video.
  final double? still;

  bool get isStill => still != null;

  /// Seconds of source used.
  double get length => end - start;

  /// Seconds the clip takes on the timeline.
  double get duration => length / speed;

  /// Source time shown [local] seconds after the clip starts on the timeline.
  double sourceAt(double local) =>
      still ?? (start + local * speed).clamp(start, end);

  Clip copyWith({
    double? start,
    double? end,
    double? speed,
    double? volume,
    double? fadeIn,
    double? fadeOut,
  }) =>
      Clip(
        path: path,
        name: name,
        start: start ?? this.start,
        end: end ?? this.end,
        sourceLength: sourceLength,
        hasAudio: hasAudio,
        speed: speed ?? this.speed,
        volume: volume ?? this.volume,
        fadeIn: fadeIn ?? this.fadeIn,
        fadeOut: fadeOut ?? this.fadeOut,
        still: still,
      );

  /// This clip with one edge dragged by [delta] timeline seconds.
  Clip dragged({required bool fromStart, required double delta}) {
    if (isStill) {
      final hold = (length + (fromStart ? -delta : delta))
          .clamp(Timeline.minStill, Timeline.maxStill);
      return copyWith(start: 0, end: hold);
    }
    final shortest = Timeline.minLength * speed;
    if (fromStart) {
      final latest = math.max(0.0, end - shortest);
      return copyWith(start: (start + delta * speed).clamp(0.0, latest));
    }
    final earliest = math.min(sourceLength, start + shortest);
    return copyWith(end: (end + delta * speed).clamp(earliest, sourceLength));
  }

  bool sameAs(Clip other) => jsonEncode(toJson()) == jsonEncode(other.toJson());

  Map<String, dynamic> toJson() => {
        'path': path,
        'name': name,
        'start': start,
        'end': end,
        'sourceLength': sourceLength,
        'hasAudio': hasAudio,
        'speed': speed,
        'volume': volume,
        'fadeIn': fadeIn,
        'fadeOut': fadeOut,
        if (still != null) 'still': still,
      };

  /// Also reads projects saved by version 0.4, which only had path, name,
  /// start, end and hasAudio.
  static Clip fromJson(Map<String, dynamic> json) {
    double read(String key, double otherwise) =>
        (json[key] as num?)?.toDouble() ?? otherwise;
    final end = read('end', 0);
    return Clip(
      path: json['path'] as String,
      name: json['name'] as String,
      start: read('start', 0),
      end: end,
      sourceLength: read('sourceLength', end),
      hasAudio: json['hasAudio'] as bool,
      speed: read('speed', 1),
      volume: read('volume', 1),
      fadeIn: read('fadeIn', 0),
      fadeOut: read('fadeOut', 0),
      still: (json['still'] as num?)?.toDouble(),
    );
  }
}

/// Ordered clips with undo and redo. Edits return false when they are ignored.
class Timeline {
  /// Shortest clip an edit may leave behind, in timeline seconds.
  static const minLength = 0.1;

  /// Limits of a freeze frame, in seconds.
  static const minStill = 0.2;
  static const maxStill = 60.0;

  List<Clip> _clips = const [];
  final _undo = <List<Clip>>[];
  final _redo = <List<Clip>>[];

  List<Clip> get clips => _clips;
  double get duration => offsetOf(_clips.length);
  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;

  /// Timeline second at which clip [i] starts.
  double offsetOf(int i) {
    var offset = 0.0;
    for (var k = 0; k < i && k < _clips.length; k++) {
      offset += _clips[k].duration;
    }
    return offset;
  }

  /// Index of the clip shown at timeline second [t], or -1 when empty.
  int indexAt(double t) {
    var end = 0.0;
    for (var i = 0; i < _clips.length; i++) {
      end += _clips[i].duration;
      if (t < end - 0.0005) return i;
    }
    return _clips.length - 1;
  }

  /// Replaces everything without an undo step, for opening a saved project.
  void load(List<Clip> clips) {
    _clips = List.unmodifiable(clips);
    _undo.clear();
    _redo.clear();
  }

  void add(Clip clip) => _commit([..._clips, clip]);

  /// Cuts the clip under timeline second [t] in two.
  bool split(double t) {
    final i = indexAt(t);
    if (i < 0) return false;
    final clip = _clips[i];
    final local = t - offsetOf(i);
    if (local < minLength || clip.duration - local < minLength) return false;
    final cut = clip.start + local * clip.speed;
    _commit([..._clips]
      ..replaceRange(i, i + 1, [
        clip.copyWith(end: cut, fadeOut: 0),
        clip.copyWith(start: cut, fadeIn: 0),
      ]));
    return true;
  }

  /// Drops what comes before timeline second [t] in the clip under it.
  bool trimStart(double t) => _trim(t, keepStart: false);

  /// Drops what comes after timeline second [t] in the clip under it.
  bool trimEnd(double t) => _trim(t, keepStart: true);

  bool _trim(double t, {required bool keepStart}) {
    final i = indexAt(t);
    if (i < 0) return false;
    final clip = _clips[i];
    final local = t - offsetOf(i);
    if (local < minLength || clip.duration - local < minLength) return false;
    final cut = clip.start + local * clip.speed;
    return update(
        i, keepStart ? clip.copyWith(end: cut) : clip.copyWith(start: cut));
  }

  /// Puts [next] in place of clip [i].
  bool update(int i, Clip next) {
    if (!_has(i) || next.sameAs(_clips[i])) return false;
    _commit([..._clips]..[i] = next);
    return true;
  }

  /// Puts [pieces] in place of clip [i].
  bool replace(int i, List<Clip> pieces) {
    if (!_has(i) || pieces.isEmpty) return false;
    _commit([..._clips]..replaceRange(i, i + 1, pieces));
    return true;
  }

  /// Holds the picture shown at timeline second [t] for [hold] seconds.
  bool freeze(double t, {double hold = 2}) {
    final i = indexAt(t);
    if (i < 0 || _clips[i].isStill) return false;
    final clip = _clips[i];
    final local = (t - offsetOf(i)).clamp(0.0, clip.duration);
    final lastPicture = math.max(clip.start, clip.end - 1 / 30);
    final frozen = Clip(
      path: clip.path,
      name: clip.name,
      start: 0,
      end: hold,
      sourceLength: clip.sourceLength,
      hasAudio: false,
      still: math.min(clip.start + local * clip.speed, lastPicture),
    );
    final next = [..._clips];
    if (local < minLength) {
      next.insert(i, frozen);
    } else if (clip.duration - local < minLength) {
      next.insert(i + 1, frozen);
    } else {
      final cut = clip.start + local * clip.speed;
      next.replaceRange(i, i + 1, [
        clip.copyWith(end: cut, fadeOut: 0),
        frozen,
        clip.copyWith(start: cut, fadeIn: 0),
      ]);
    }
    _commit(next);
    return true;
  }

  bool remove(int i) {
    if (!_has(i)) return false;
    _commit([..._clips]..removeAt(i));
    return true;
  }

  bool clear() {
    if (_clips.isEmpty) return false;
    _commit(const []);
    return true;
  }

  bool move(int from, int to) {
    if (!_has(from) || !_has(to) || from == to) return false;
    final next = [..._clips];
    next.insert(to, next.removeAt(from));
    _commit(next);
    return true;
  }

  bool undo() {
    if (!canUndo) return false;
    _redo.add(_clips);
    _clips = _undo.removeLast();
    return true;
  }

  bool redo() {
    if (!canRedo) return false;
    _undo.add(_clips);
    _clips = _redo.removeLast();
    return true;
  }

  bool _has(int i) => i >= 0 && i < _clips.length;

  void _commit(List<Clip> next) {
    _undo.add(_clips);
    _redo.clear();
    _clips = List.unmodifiable(next);
  }
}

/// Choices that apply to the whole video.
class Settings {
  const Settings({
    this.title = 'New project',
    this.vertical = false,
    this.resolution = 720,
    this.denoise = false,
    this.normalize = false,
    this.proxy = false,
    this.musicPath,
    this.musicName = '',
    this.musicVolume = 0.3,
    this.duck = true,
  });

  final String title, musicName;
  final bool vertical, denoise, normalize, proxy, duck;

  /// 720 or 1080.
  final int resolution;
  final String? musicPath;
  final double musicVolume;

  /// Output picture size in pixels.
  ({int width, int height}) get frame {
    final long = resolution == 1080 ? 1920 : 1280;
    return vertical
        ? (width: resolution, height: long)
        : (width: long, height: resolution);
  }

  Settings copyWith({
    String? title,
    bool? vertical,
    int? resolution,
    bool? denoise,
    bool? normalize,
    bool? proxy,
    String? musicPath,
    String? musicName,
    double? musicVolume,
    bool? duck,
    bool removeMusic = false,
  }) =>
      Settings(
        title: title ?? this.title,
        vertical: vertical ?? this.vertical,
        resolution: resolution ?? this.resolution,
        denoise: denoise ?? this.denoise,
        normalize: normalize ?? this.normalize,
        proxy: proxy ?? this.proxy,
        musicPath: removeMusic ? null : musicPath ?? this.musicPath,
        musicName: removeMusic ? '' : musicName ?? this.musicName,
        musicVolume: musicVolume ?? this.musicVolume,
        duck: duck ?? this.duck,
      );

  Map<String, dynamic> toJson() => {
        'title': title,
        'vertical': vertical,
        'resolution': resolution,
        'denoise': denoise,
        'normalize': normalize,
        'proxy': proxy,
        if (musicPath != null) 'musicPath': musicPath,
        'musicName': musicName,
        'musicVolume': musicVolume,
        'duck': duck,
      };

  static Settings fromJson(Map<String, dynamic> json) => Settings(
        title: json['title'] as String? ?? 'New project',
        vertical: json['vertical'] as bool? ?? false,
        resolution: json['resolution'] == 1080 ? 1080 : 720,
        denoise: json['denoise'] as bool? ?? false,
        normalize: json['normalize'] as bool? ?? false,
        proxy: json['proxy'] as bool? ?? false,
        musicPath: json['musicPath'] as String?,
        musicName: json['musicName'] as String? ?? '',
        musicVolume: (json['musicVolume'] as num?)?.toDouble() ?? 0.3,
        duck: json['duck'] as bool? ?? true,
      );
}

String encodeProject(List<Clip> clips, Settings settings) => jsonEncode({
      ...settings.toJson(),
      'clips': [for (final clip in clips) clip.toJson()],
    });

({List<Clip> clips, Settings settings}) decodeProject(String text) {
  final data = jsonDecode(text) as Map<String, dynamic>;
  return (
    clips: [
      for (final clip in data['clips'] as List)
        Clip.fromJson(clip as Map<String, dynamic>),
    ],
    settings: Settings.fromJson(data),
  );
}

/// 65.25 seconds becomes "01:05.2".
String formatTime(double seconds) {
  final tenths = (seconds * 10 + 1e-6).floor();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${two(tenths ~/ 600)}:${two(tenths ~/ 10 % 60)}.${tenths % 10}';
}
