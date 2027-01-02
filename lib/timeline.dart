import 'dart:convert';
import 'dart:math' as math;

import 'marks.dart';

export 'marks.dart';

/// Timeline time is kept in whole ticks, [ticksPerSecond] to the second, so
/// that adding clips never drifts. One frame at 24, 25, 30, 50, 60 or
/// 30000/1001 fps and one sample at 44.1, 48 or 96 kHz are whole ticks.
const ticksPerSecond = 705600000;

/// Raised when a saved project can no longer be read by older versions.
/// Version 3 added marks; a project without them is still saved as 2.
const projectVersion = 3;

int toTicks(double seconds) => (seconds * ticksPerSecond).round();
double toSeconds(int ticks) => ticks / ticksPerSecond;

/// What a clip shows and plays. A picture is a still clip of an image file.
enum ClipKind { video, picture, sound }

/// One piece of a source file on the timeline. Times are stored in ticks and
/// read as seconds.
class Clip {
  // `+ 0.5) ~/ 1` rounds like toTicks and keeps the constructor const.
  const Clip({
    required this.path,
    required this.name,
    required double start,
    required double end,
    required this.hasAudio,
    double? sourceLength,
    this.speed = 1,
    this.volume = 1,
    double fadeIn = 0,
    double fadeOut = 0,
    double? still,
    this.kind = ClipKind.video,
    this.marks = const [],
  })  : startTicks = (start * ticksPerSecond + 0.5) ~/ 1,
        endTicks = (end * ticksPerSecond + 0.5) ~/ 1,
        sourceTicks = ((sourceLength ?? end) * ticksPerSecond + 0.5) ~/ 1,
        fadeInTicks = (fadeIn * ticksPerSecond + 0.5) ~/ 1,
        fadeOutTicks = (fadeOut * ticksPerSecond + 0.5) ~/ 1,
        stillTicks =
            still == null ? null : (still * ticksPerSecond + 0.5) ~/ 1;

  final String path, name;
  final ClipKind kind;

  bool get isPicture => kind == ClipKind.picture;
  bool get isSound => kind == ClipKind.sound;

  /// Part of the source that is used. A freeze frame runs from 0 to the time
  /// it is held.
  final int startTicks, endTicks;

  /// Full length of the source file.
  final int sourceTicks;
  final bool hasAudio;
  final double speed, volume;
  final int fadeInTicks, fadeOutTicks;

  /// Source time of the picture held by a freeze frame; null for video.
  final int? stillTicks;

  /// Arrows, labels, blurred areas and so on, drawn on this clip. Their times
  /// are in the same time as [start] and [end].
  final List<Mark> marks;

  // In seconds, for the preview, the screens and the engine.
  double get start => toSeconds(startTicks);
  double get end => toSeconds(endTicks);
  double get sourceLength => toSeconds(sourceTicks);
  double get fadeIn => toSeconds(fadeInTicks);
  double get fadeOut => toSeconds(fadeOutTicks);
  double? get still => stillTicks == null ? null : toSeconds(stillTicks!);

  bool get isStill => still != null;

  /// Seconds of source used.
  double get length => toSeconds(endTicks - startTicks);

  /// Time the clip takes on the timeline.
  int get durationTicks => ((endTicks - startTicks) / speed).round();
  double get duration => toSeconds(durationTicks);

  /// Source time shown [local] seconds after the clip starts on the timeline.
  double sourceAt(double local) =>
      still ?? (start + local * speed).clamp(start, end);

  /// Frames the clip has in the exported video, 30 a second. The engine counts
  /// them in the same way.
  int get frames => math.max(1, (length / speed * 30).round());

  /// The frame shown [local] seconds after the clip starts on the timeline.
  int frameAt(double local) =>
      (local * 30 + 0.001).floor().clamp(0, frames - 1);

  /// Time of frame [n] in ticks, as marks keep it.
  int frameTicks(int n) =>
      startTicks + (n * speed * (ticksPerSecond ~/ 30)).round();

  Clip copyWith({
    String? path,
    double? start,
    double? end,
    double? speed,
    double? volume,
    double? fadeIn,
    double? fadeOut,
    List<Mark>? marks,
  }) =>
      Clip(
        path: path ?? this.path,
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
        kind: kind,
        marks: marks ?? this.marks,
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
        'startTicks': startTicks,
        'endTicks': endTicks,
        'sourceLengthTicks': sourceTicks,
        'hasAudio': hasAudio,
        'speed': speed,
        'volume': volume,
        'fadeInTicks': fadeInTicks,
        'fadeOutTicks': fadeOutTicks,
        if (kind != ClipKind.video) 'kind': kind.name,
        if (stillTicks != null) 'stillTicks': stillTicks,
        if (marks.isNotEmpty) 'marks': [for (final m in marks) m.toJson()],
      };

  /// Reads a saved clip. [rate] is the ticks per second of the file. Projects
  /// saved before ticks have the same names without "Ticks", in seconds, and
  /// version 0.4 had only path, name, start, end and hasAudio.
  static Clip fromJson(Map<String, dynamic> json, [int rate = ticksPerSecond]) {
    double? time(String key) {
      final ticks = json['${key}Ticks'] as num?;
      return ticks != null ? ticks / rate : (json[key] as num?)?.toDouble();
    }

    double read(String key, double otherwise) =>
        (json[key] as num?)?.toDouble() ?? otherwise;
    final end = time('end') ?? 0;
    return Clip(
      path: json['path'] as String,
      name: json['name'] as String,
      start: time('start') ?? 0,
      end: end,
      sourceLength: time('sourceLength') ?? end,
      hasAudio: json['hasAudio'] as bool,
      speed: read('speed', 1),
      volume: read('volume', 1),
      fadeIn: time('fadeIn') ?? 0,
      fadeOut: time('fadeOut') ?? 0,
      still: time('still'),
      kind: ClipKind.values.byName(json['kind'] as String? ?? 'video'),
      marks: [
        for (final mark in json['marks'] as List? ?? const [])
          Mark.fromJson(mark as Map<String, dynamic>, rate),
      ],
    );
  }
}

/// A file brought into the project; the media bin lists these.
class Media {
  const Media({
    required this.path,
    required this.name,
    this.kind = ClipKind.video,
    this.seconds = 0,
    this.hasAudio = false,
    this.width = 0,
    this.height = 0,
  });

  /// How long a photo is shown when it is added.
  static const pictureSeconds = 3.0;

  final String path, name;
  final ClipKind kind;
  final double seconds; // 0 for a picture
  final bool hasAudio;
  final int width, height; // 0 when unknown

  Clip toClip() => kind == ClipKind.picture
      ? Clip(
          path: path,
          name: name,
          kind: kind,
          start: 0,
          end: pictureSeconds,
          hasAudio: false,
          still: 0,
        )
      : Clip(
          path: path,
          name: name,
          kind: kind,
          start: 0,
          end: seconds,
          hasAudio: hasAudio,
        );

  Media movedTo(String newPath) => Media(
        path: newPath,
        name: name,
        kind: kind,
        seconds: seconds,
        hasAudio: hasAudio,
        width: width,
        height: height,
      );

  Map<String, dynamic> toJson() => {
        'path': path,
        'name': name,
        'kind': kind.name,
        'seconds': seconds,
        'hasAudio': hasAudio,
        'width': width,
        'height': height,
      };

  static Media fromJson(Map<String, dynamic> json) => Media(
        path: json['path'] as String,
        name: json['name'] as String,
        kind: ClipKind.values.byName(json['kind'] as String),
        seconds: (json['seconds'] as num).toDouble(),
        hasAudio: json['hasAudio'] as bool,
        width: json['width'] as int,
        height: json['height'] as int,
      );
}

/// The [stored] media and every file the [clips] use that is not among them,
/// which covers projects saved before there was a media bin.
List<Media> mediaOf(List<Media> stored, List<Clip> clips) {
  final found = {for (final media in stored) media.path: media};
  // Whole clips first: a freeze frame does not say how its file sounds.
  for (final clip in [
    ...clips.where((c) => !c.isStill),
    ...clips.where((c) => c.isStill),
  ]) {
    found.putIfAbsent(
        clip.path,
        () => Media(
              path: clip.path,
              name: clip.name,
              kind: clip.kind,
              seconds: clip.isPicture ? 0 : clip.sourceLength,
              hasAudio: clip.hasAudio,
            ));
  }
  return [...found.values];
}

/// Ordered clips with undo and redo. Edits return false when they are ignored.
class Timeline {
  /// Shortest clip an edit may leave behind, in timeline seconds.
  static const minLength = 0.1;

  /// Limits of a freeze frame, in seconds.
  static const minStill = 0.2;
  static const maxStill = 60.0;

  static const _minTicks = ticksPerSecond ~/ 10; // minLength

  List<Clip> _clips = const [];
  final _undo = <List<Clip>>[];
  final _redo = <List<Clip>>[];

  List<Clip> get clips => _clips;
  double get duration => offsetOf(_clips.length);
  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;

  /// Timeline second at which clip [i] starts.
  double offsetOf(int i) => toSeconds(_startTick(i));

  int _startTick(int i) {
    var tick = 0;
    for (var k = 0; k < i && k < _clips.length; k++) {
      tick += _clips[k].durationTicks;
    }
    return tick;
  }

  /// Index of the clip shown at timeline second [t], or -1 when empty.
  int indexAt(double t) {
    final tick = toTicks(t);
    var end = 0;
    for (var i = 0; i < _clips.length; i++) {
      end += _clips[i].durationTicks;
      // Half a millisecond of slack: players report whole milliseconds.
      if (tick < end - ticksPerSecond ~/ 2000) return i;
    }
    return _clips.length - 1;
  }

  /// Replaces everything without an undo step, for opening a saved project.
  /// Points every clip that used [from] at [to], in the undo history too, so
  /// that undo does not bring a missing file back.
  void relink(String from, String to) {
    List<Clip> moved(List<Clip> clips) => [
          for (final c in clips) c.path == from ? c.copyWith(path: to) : c,
        ];
    _clips = moved(_clips);
    for (final history in [_undo, _redo]) {
      for (var i = 0; i < history.length; i++) {
        history[i] = moved(history[i]);
      }
    }
  }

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
    final local = toTicks(t) - _startTick(i);
    if (local < _minTicks || clip.durationTicks - local < _minTicks) {
      return false;
    }
    final cut = toSeconds(clip.startTicks + (local * clip.speed).round());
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
    final local = toTicks(t) - _startTick(i);
    if (local < _minTicks || clip.durationTicks - local < _minTicks) {
      return false;
    }
    final cut = toSeconds(clip.startTicks + (local * clip.speed).round());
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
    if (i < 0 || _clips[i].isStill || _clips[i].isSound) return false;
    final clip = _clips[i];
    final local = (toTicks(t) - _startTick(i)).clamp(0, clip.durationTicks);
    final cutTick = clip.startTicks + (local * clip.speed).round();
    final lastPicture =
        math.max(clip.startTicks, clip.endTicks - ticksPerSecond ~/ 30);
    final shown = clip.frameAt(toSeconds(local));
    final frozen = Clip(
      path: clip.path,
      name: clip.name,
      start: 0,
      end: hold,
      sourceLength: clip.sourceLength,
      hasAudio: false,
      still: toSeconds(math.min(cutTick, lastPicture)),
      kind: clip.kind,
      // What marks that picture stays on it for as long as it is held.
      marks: [
        for (final mark in clip.marks)
          if (mark.shows(clip, shown)) mark.timed(null, null),
      ],
    );
    final next = [..._clips];
    if (local < _minTicks) {
      next.insert(i, frozen);
    } else if (clip.durationTicks - local < _minTicks) {
      next.insert(i + 1, frozen);
    } else {
      final cut = toSeconds(cutTick);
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
    this.noiseGate = false,
    this.copyMedia = false,
  });

  final String title, musicName;
  final bool vertical, denoise, normalize, proxy, duck, noiseGate;

  /// Keep a copy of added videos inside the app (Android always does).
  final bool copyMedia;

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
    bool? noiseGate,
    bool? copyMedia,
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
        noiseGate: noiseGate ?? this.noiseGate,
        copyMedia: copyMedia ?? this.copyMedia,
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
        'noiseGate': noiseGate,
        'copyMedia': copyMedia,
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
        noiseGate: json['noiseGate'] as bool? ?? false,
        copyMedia: json['copyMedia'] as bool? ?? false,
      );
}

String encodeProject(List<Clip> clips, Settings settings,
        [List<Media> media = const []]) =>
    jsonEncode({
      ...settings.toJson(),
      'version': clips.any((c) => c.marks.isNotEmpty) ? projectVersion : 2,
      'ticksPerSecond': ticksPerSecond,
      'clips': [for (final clip in clips) clip.toJson()],
      'media': [for (final item in media) item.toJson()],
    });

({List<Clip> clips, Settings settings, List<Media> media}) decodeProject(
    String text) {
  final data = jsonDecode(text) as Map<String, dynamic>;
  if ((data['version'] as int? ?? 1) > projectVersion) {
    throw const FormatException('Made by a newer version of the app');
  }
  final rate = data['ticksPerSecond'] as int? ?? ticksPerSecond;
  final clips = [
    for (final clip in data['clips'] as List)
      Clip.fromJson(clip as Map<String, dynamic>, rate),
  ];
  return (
    clips: clips,
    settings: Settings.fromJson(data),
    media: mediaOf([
      for (final item in data['media'] as List? ?? const [])
        Media.fromJson(item as Map<String, dynamic>),
    ], clips),
  );
}

/// 65.25 seconds becomes "01:05.2".
String formatTime(double seconds) {
  final tenths = (seconds * 10 + 1e-6).floor();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${two(tenths ~/ 600)}:${two(tenths ~/ 10 % 60)}.${tenths % 10}';
}
