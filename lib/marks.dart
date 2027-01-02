// Tutorial marks: arrows, boxes, labels, step numbers, blurred areas and so on,
// placed on a clip. This file holds what they are and where and when they show;
// mark_view.dart draws them.
import 'dart:math' as math;

import 'timeline.dart';

enum MarkKind {
  arrow,
  box,
  circle,
  highlight,
  spotlight, // dims everything around it
  blur, // hides what is under it
  label,
  callout, // a label that points at something
  step; // a numbered circle

  /// Placed by two corners.
  bool get isArea => switch (this) {
        MarkKind.box ||
        MarkKind.circle ||
        MarkKind.highlight ||
        MarkKind.spotlight ||
        MarkKind.blur =>
          true,
        _ => false,
      };

  /// Placed by two points: an arrow's ends, a callout and its target.
  bool get isLine => this == MarkKind.arrow || this == MarkKind.callout;

  bool get hasText => this == MarkKind.label || this == MarkKind.callout;
}

/// One mark on a clip.
///
/// Places are fractions (0 to 1, across and down) of the clip's own picture,
/// not of the whole frame, so a mark stays on the same spot of the video when
/// the canvas changes shape. Times are source times, so it stays on the same
/// moment when the clip is split, trimmed, moved or sped up.
class Mark {
  const Mark({
    required this.kind,
    required this.x1,
    required this.y1,
    required this.x2,
    required this.y2,
    this.aspect = 0,
    this.color = yellow,
    this.size = 1,
    this.text = '',
    this.startTicks,
    this.endTicks,
  });

  static const yellow = 0xFFFFD60A;

  final MarkKind kind;

  /// Two points: the corners of an area, the tail and head of an arrow, or the
  /// text and the target of a callout. A label or step uses only the first.
  final double x1, y1, x2, y2;

  /// Width / height of the picture it was placed on; 0 for the whole frame.
  final double aspect;
  final int color; // ARGB
  final double size; // 1 is medium

  /// The words of a label or callout, or the number of a step.
  final String text;

  /// Source time it shows from and until; null for the whole clip.
  final int? startTicks, endTicks;

  Mark copyWith({
    double? x1,
    double? y1,
    double? x2,
    double? y2,
    int? color,
    double? size,
    String? text,
  }) =>
      Mark(
        kind: kind,
        x1: x1 ?? this.x1,
        y1: y1 ?? this.y1,
        x2: x2 ?? this.x2,
        y2: y2 ?? this.y2,
        aspect: aspect,
        color: color ?? this.color,
        size: size ?? this.size,
        text: text ?? this.text,
        startTicks: startTicks,
        endTicks: endTicks,
      );

  /// This mark shown from [start] until [end] in source ticks; null means from
  /// the start or to the end of the clip.
  Mark timed(int? start, int? end) => Mark(
        kind: kind,
        x1: x1,
        y1: y1,
        x2: x2,
        y2: y2,
        aspect: aspect,
        color: color,
        size: size,
        text: text,
        startTicks: start,
        endTicks: end,
      );

  /// The frames of [clip] that show it: from [first] up to, not with, [end].
  ({int first, int end}) framesOn(Clip clip) {
    final perFrame = clip.speed * (ticksPerSecond ~/ 30); // in source ticks
    int frame(int? ticks, int otherwise) => ticks == null
        ? otherwise
        : ((ticks - clip.startTicks) / perFrame - 0.001)
            .ceil()
            .clamp(0, clip.frames);
    return (first: frame(startTicks, 0), end: frame(endTicks, clip.frames));
  }

  /// Whether frame [n] of [clip] shows it.
  bool shows(Clip clip, int n) {
    final frames = framesOn(clip);
    return n >= frames.first && n < frames.end;
  }

  Map<String, dynamic> toJson() => {
        'kind': kind.name,
        'x1': x1,
        'y1': y1,
        'x2': x2,
        'y2': y2,
        'aspect': aspect,
        'color': color,
        'size': size,
        if (text.isNotEmpty) 'text': text,
        if (startTicks != null) 'startTicks': startTicks,
        if (endTicks != null) 'endTicks': endTicks,
      };

  /// Reads a saved mark. Project files are not trusted, so numbers are kept
  /// within what the screen and the engine can draw.
  static Mark fromJson(Map<String, dynamic> json, [int rate = ticksPerSecond]) {
    double number(String key, double otherwise, double low, double high) {
      final value = (json[key] as num?)?.toDouble() ?? otherwise;
      return value.isFinite ? value.clamp(low, high) : otherwise;
    }

    int? time(String key) {
      final ticks = json[key] as num?;
      return ticks == null ? null : (ticks / rate * ticksPerSecond).round();
    }

    double place(String key) => number(key, 0.5, -10, 10);
    return Mark(
      kind: MarkKind.values.byName(json['kind'] as String),
      x1: place('x1'),
      y1: place('y1'),
      x2: place('x2'),
      y2: place('y2'),
      aspect: number('aspect', 0, 0, 100),
      color: json['color'] as int? ?? yellow,
      size: number('size', 1, 0.2, 5),
      text: String.fromCharCodes(
          (json['text'] as String? ?? '').runes.take(500)),
      startTicks: time('startTicks'),
      endTicks: time('endTicks'),
    );
  }
}

/// Where a picture of shape [aspect] sits in a frame of shape [frame] (both are
/// width / height), as fractions of the frame: the fit with black bars that the
/// preview and the engine use. An [aspect] of 0 is the whole frame.
({double left, double top, double width, double height}) pictureArea(
    double aspect, double frame) {
  if (aspect <= 0) return (left: 0.0, top: 0.0, width: 1.0, height: 1.0);
  if (aspect > frame) {
    final height = frame / aspect;
    return (left: 0.0, top: (1 - height) / 2, width: 1.0, height: height);
  }
  final width = aspect / frame;
  return (left: (1 - width) / 2, top: 0.0, width: width, height: 1.0);
}

/// Gaussian sigma of a blurred area in a frame of [width] x [height]. The
/// preview and the export blur by the same share of the frame.
double blurSigma(Mark mark, num width, num height) =>
    20 * mark.size * math.min(width, height) / 720;

/// The even numbers around [a] to [b], kept within 0 to [size]; null when
/// nothing is left.
(int, int)? _evenSpan(double a, double b, int size) {
  final from = ((math.min(a, b) / 2).floor() * 2).clamp(0, size);
  final to = ((math.max(a, b) / 2).ceil() * 2).clamp(0, size);
  return to - from < 2 ? null : (from, to);
}

/// The rectangle of a blur mark in a video of [width] x [height] pixels, grown
/// to even numbers, or null when none of it is inside.
({int x, int y, int width, int height})? blurArea(
    Mark mark, int width, int height) {
  final area = pictureArea(mark.aspect, width / height);
  double across(double x) => (area.left + x * area.width) * width;
  double down(double y) => (area.top + y * area.height) * height;
  final wide = _evenSpan(across(mark.x1), across(mark.x2), width);
  final high = _evenSpan(down(mark.y1), down(mark.y2), height);
  if (wide == null || high == null) return null;
  return (
    x: wide.$1,
    y: high.$1,
    width: wide.$2 - wide.$1,
    height: high.$2 - high.$1,
  );
}

/// Marks drawn together as one picture, over the frames from [first] up to,
/// not with, [end].
typedef MarkGroup = ({int first, int end, List<Mark> marks});

/// The drawn marks of [clip] (all but blurred areas) in paint order: spotlights
/// underneath, then the rest as they were added. Neighbours that show over the
/// same frames are drawn together. Preview and export both use this.
List<MarkGroup> markGroups(Clip clip) {
  final ordered = [
    ...clip.marks.where((m) => m.kind == MarkKind.spotlight),
    ...clip.marks.where(
        (m) => m.kind != MarkKind.spotlight && m.kind != MarkKind.blur),
  ];
  final groups = <MarkGroup>[];
  for (final mark in ordered) {
    final (:first, :end) = mark.framesOn(clip);
    if (first >= end) continue;
    if (groups.isNotEmpty &&
        groups.last.first == first &&
        groups.last.end == end) {
      groups.last.marks.add(mark);
    } else {
      groups.add((first: first, end: end, marks: [mark]));
    }
  }
  return groups;
}

/// A new mark in the middle of the picture, to be dragged into place. [clips]
/// are all clips, so that steps are numbered through the whole video.
Mark newMark(MarkKind kind, double aspect, List<Clip> clips) {
  final (x1, y1, x2, y2) = switch (kind) {
    MarkKind.arrow => (0.3, 0.7, 0.48, 0.52),
    MarkKind.callout => (0.5, 0.25, 0.5, 0.5),
    MarkKind.label => (0.5, 0.8, 0.5, 0.8),
    MarkKind.step => (0.5, 0.5, 0.5, 0.5),
    MarkKind.highlight => (0.3, 0.45, 0.7, 0.55),
    _ => (0.35, 0.4, 0.65, 0.6),
  };
  return Mark(
    kind: kind,
    x1: x1,
    y1: y1,
    x2: x2,
    y2: y2,
    aspect: aspect,
    text: kind.hasText
        ? 'Text'
        : kind == MarkKind.step
            ? '${nextStep(clips)}'
            : '',
  );
}

/// The number for a new step badge: one more than the highest one used.
int nextStep(List<Clip> clips) {
  var highest = 0;
  for (final clip in clips) {
    for (final mark in clip.marks) {
      if (mark.kind != MarkKind.step) continue;
      highest = math.max(highest, int.tryParse(mark.text) ?? 0);
    }
  }
  return highest + 1;
}
