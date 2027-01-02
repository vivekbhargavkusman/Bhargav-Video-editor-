// Draws tutorial marks, over the preview and into the pictures that the export
// lays over the video. Both use the same code, laid out in the pixels of the
// exported video, so the two match.
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';

import 'timeline.dart';
import 'timeline_view.dart' show accent;

const _shadow = Color(0x80000000);

Paint _stroke(Color color, double width) => Paint()
  ..color = color
  ..style = PaintingStyle.stroke
  ..strokeWidth = width
  ..strokeCap = StrokeCap.round
  ..strokeJoin = StrokeJoin.round;

/// Black or white, whichever is read more easily on [colour].
Color _ink(Color colour) =>
    colour.computeLuminance() > 0.35 ? Colors.black : Colors.white;

/// Sizes below are for a 720p frame and grow with it.
double _unit(Mark mark, Size frame) =>
    math.min(frame.width, frame.height) / 720 * mark.size;

/// The point ([x], [y]) of [mark] in a frame of size [frame].
Offset _point(Mark mark, Size frame, double x, double y) {
  final area = pictureArea(mark.aspect, frame.width / frame.height);
  return Offset((area.left + x * area.width) * frame.width,
      (area.top + y * area.height) * frame.height);
}

Offset _first(Mark mark, Size frame) => _point(mark, frame, mark.x1, mark.y1);

Offset _second(Mark mark, Size frame) => _point(mark, frame, mark.x2, mark.y2);

/// The rectangle between the two points of [mark].
Rect _rect(Mark mark, Size frame) =>
    Rect.fromPoints(_first(mark, frame), _second(mark, frame));

TextPainter _words(String text, double size, Color colour, double widest) =>
    TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
            color: colour, fontSize: size, fontWeight: FontWeight.w700),
      ),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: widest);

void _write(Canvas canvas, String text, Offset centre, double size,
    Color colour, double widest) {
  final words = _words(text, size, colour, widest);
  words.paint(canvas, centre - Offset(words.width / 2, words.height / 2));
  words.dispose();
}

/// The block behind the words of a label or callout.
Rect _textBlock(Mark mark, Size frame) {
  final unit = _unit(mark, frame);
  final words = _words(mark.text, 34 * unit, Colors.white, frame.width * 0.8);
  final block = Rect.fromCenter(
    center: _first(mark, frame),
    width: words.width + 28 * unit,
    height: words.height + 16 * unit,
  );
  words.dispose();
  return block;
}

void _paintLabel(Canvas canvas, Size frame, Mark mark) {
  final unit = _unit(mark, frame);
  final colour = Color(mark.color);
  final block = _textBlock(mark, frame);
  final shape = RRect.fromRectAndRadius(block, Radius.circular(10 * unit));
  canvas.drawRRect(shape.shift(Offset(0, 3 * unit)), Paint()..color = _shadow);
  canvas.drawRRect(shape, Paint()..color = colour);
  _write(canvas, mark.text, block.center, 34 * unit, _ink(colour),
      frame.width * 0.8);
}

void _paintArrow(Canvas canvas, Size frame, Mark mark) {
  final unit = _unit(mark, frame);
  final colour = Color(mark.color);
  final from = _first(mark, frame);
  final to = _second(mark, frame);
  final length = (to - from).distance;
  if (length < 1) return;
  final along = (to - from) / length;
  final across = Offset(-along.dy, along.dx);
  final head = math.min(42 * unit, length * 0.6);
  final neck = to - along * head;
  final left = neck + across * (head * 0.55);
  final right = neck - across * (head * 0.55);
  final tip = Path()
    ..moveTo(to.dx, to.dy)
    ..lineTo(left.dx, left.dy)
    ..lineTo(right.dx, right.dy)
    ..close();
  // A dark edge keeps it visible over any picture.
  canvas.drawLine(from, neck, _stroke(_shadow, 13 * unit));
  canvas.drawPath(tip, _stroke(_shadow, 5 * unit));
  canvas.drawLine(from, neck, _stroke(colour, 9 * unit));
  canvas.drawPath(tip, Paint()..color = colour);
}

void _paintMark(Canvas canvas, Size frame, Mark mark) {
  final unit = _unit(mark, frame);
  final colour = Color(mark.color);
  switch (mark.kind) {
    case MarkKind.arrow:
      _paintArrow(canvas, frame, mark);
    case MarkKind.box:
      final shape = RRect.fromRectAndRadius(
          _rect(mark, frame), Radius.circular(8 * unit));
      canvas.drawRRect(shape, _stroke(_shadow, 10 * unit));
      canvas.drawRRect(shape, _stroke(colour, 6 * unit));
    case MarkKind.circle:
      canvas.drawOval(_rect(mark, frame), _stroke(_shadow, 10 * unit));
      canvas.drawOval(_rect(mark, frame), _stroke(colour, 6 * unit));
    case MarkKind.highlight:
      canvas.drawRect(
          _rect(mark, frame), Paint()..color = colour.withAlpha(100));
    case MarkKind.label:
      _paintLabel(canvas, frame, mark);
    case MarkKind.callout:
      final from = _first(mark, frame);
      final target = _second(mark, frame);
      canvas.drawLine(from, target, _stroke(_shadow, 9 * unit));
      canvas.drawLine(from, target, _stroke(colour, 5 * unit));
      canvas.drawCircle(target, 11 * unit, Paint()..color = _shadow);
      canvas.drawCircle(target, 8 * unit, Paint()..color = colour);
      _paintLabel(canvas, frame, mark);
    case MarkKind.step:
      final centre = _first(mark, frame);
      final radius = 30 * unit;
      canvas.drawCircle(centre + Offset(0, 3 * unit), radius + 2 * unit,
          Paint()..color = _shadow);
      canvas.drawCircle(centre, radius, Paint()..color = colour);
      canvas.drawCircle(centre, radius, _stroke(_ink(colour), 3 * unit));
      _write(canvas, mark.text, centre, 34 * unit, _ink(colour), 4 * radius);
    case MarkKind.spotlight || MarkKind.blur:
      break; // the dim layer below; blur is done by preview and engine
  }
}

/// Draws [marks] into a frame of size [frame]. Blurred areas are left out: the
/// preview and the engine blur the video itself.
void paintMarks(Canvas canvas, Size frame, List<Mark> marks) {
  final lights = [
    for (final mark in marks)
      if (mark.kind == MarkKind.spotlight) mark,
  ];
  if (lights.isNotEmpty) {
    // One dim layer with a hole for every spotlight.
    var holes = Path();
    for (final light in lights) {
      final hole = Path()
        ..addRRect(RRect.fromRectAndRadius(
            _rect(light, frame), Radius.circular(12 * _unit(light, frame))));
      holes = Path.combine(ui.PathOperation.union, holes, hole);
    }
    final dim = Path.combine(
        ui.PathOperation.difference, Path()..addRect(Offset.zero & frame), holes);
    canvas.drawPath(dim, Paint()..color = const Color(0xA6000000));
  }
  for (final mark in marks) {
    _paintMark(canvas, frame, mark);
  }
}

// ---- Touching and dragging ----

/// The room a mark takes, used to choose between marks under one finger.
Rect _bounds(Mark mark, Size frame) => switch (mark.kind) {
      MarkKind.label || MarkKind.callout => _textBlock(mark, frame),
      MarkKind.step => Rect.fromCircle(
          center: _first(mark, frame), radius: 30 * _unit(mark, frame)),
      _ => _rect(mark, frame),
    };

bool _nearLine(Offset point, Offset a, Offset b, double reach) {
  final line = b - a;
  final squared = line.distanceSquared;
  final along = squared == 0
      ? 0.0
      : ((point - a).dx * line.dx + (point - a).dy * line.dy) / squared;
  return (point - (a + line * along.clamp(0.0, 1.0))).distance <= reach;
}

/// Whether [point] is on [mark]; [reach] makes thin things easy to touch.
bool _touches(Mark mark, Size frame, Offset point, double reach) =>
    switch (mark.kind) {
      MarkKind.arrow => _nearLine(
          point, _first(mark, frame), _second(mark, frame), reach),
      MarkKind.callout =>
        _nearLine(point, _first(mark, frame), _second(mark, frame), reach) ||
            _textBlock(mark, frame).inflate(reach).contains(point),
      _ => _bounds(mark, frame).inflate(reach).contains(point),
    };

/// The points of [mark] that can be dragged on their own.
List<Offset> _handles(Mark mark, Size frame) {
  if (mark.kind.isLine) return [_first(mark, frame), _second(mark, frame)];
  if (!mark.kind.isArea) return const [];
  return [
    _point(mark, frame, mark.x1, mark.y1),
    _point(mark, frame, mark.x2, mark.y1),
    _point(mark, frame, mark.x1, mark.y2),
    _point(mark, frame, mark.x2, mark.y2),
  ];
}

/// [mark] after a drag of [by] frame pixels. [handle] is the dragged point (in
/// the order of [_handles]), or -1 to move all of it. Points stay in the frame.
Mark _dragged(Mark mark, Size frame, int handle, Offset by) {
  final area = pictureArea(mark.aspect, frame.width / frame.height);
  final dx = by.dx / (area.width * frame.width);
  final dy = by.dy / (area.height * frame.height);
  // The edges of the frame, measured in the mark's picture.
  final left = -area.left / area.width;
  final right = (1 - area.left) / area.width;
  final top = -area.top / area.height;
  final bottom = (1 - area.top) / area.height;
  double keep(double v, double low, double high) =>
      math.max(low, math.min(v, high));

  if (handle < 0) {
    final mx = keep(dx, left - math.min(mark.x1, mark.x2),
        right - math.max(mark.x1, mark.x2));
    final my = keep(dy, top - math.min(mark.y1, mark.y2),
        bottom - math.max(mark.y1, mark.y2));
    return mark.copyWith(
        x1: mark.x1 + mx, y1: mark.y1 + my, x2: mark.x2 + mx, y2: mark.y2 + my);
  }
  if (mark.kind.isLine) {
    return handle == 0
        ? mark.copyWith(
            x1: keep(mark.x1 + dx, left, right),
            y1: keep(mark.y1 + dy, top, bottom))
        : mark.copyWith(
            x2: keep(mark.x2 + dx, left, right),
            y2: keep(mark.y2 + dy, top, bottom));
  }
  // A corner of an area; the opposite corner stays.
  final x = keep((handle.isOdd ? mark.x2 : mark.x1) + dx, left, right);
  final y = keep((handle >= 2 ? mark.y2 : mark.y1) + dy, top, bottom);
  final fixedX = handle.isOdd ? mark.x1 : mark.x2;
  final fixedY = handle >= 2 ? mark.y1 : mark.y2;
  return mark.copyWith(
    x1: math.min(x, fixedX),
    y1: math.min(y, fixedY),
    x2: math.max(x, fixedX),
    y2: math.max(y, fixedY),
  );
}

/// The marks of [clip] over the preview picture. While [onPick] is given they
/// can be picked and dragged.
class MarkView extends StatefulWidget {
  const MarkView({
    super.key,
    required this.clip,
    required this.at,
    required this.frame,
    this.picked,
    this.onPick,
    this.onChange,
  });

  final Clip clip;

  /// The frame of the clip that is on screen.
  final int at;

  /// Size of the exported video, which marks are laid out in.
  final Size frame;

  /// Index of the picked mark in the clip.
  final int? picked;
  final ValueChanged<int?>? onPick;
  final void Function(int index, Mark next)? onChange;

  @override
  State<MarkView> createState() => _MarkViewState();
}

class _MarkViewState extends State<MarkView> {
  int? _drag; // the mark being dragged
  int _handle = -1;
  Offset _by = Offset.zero; // how far, in frame pixels

  /// The marks as they are while one is dragged.
  List<Mark> get _marks {
    final marks = widget.clip.marks;
    final i = _drag;
    if (i == null || i >= marks.length) return marks;
    return [...marks]..[i] = _dragged(marks[i], widget.frame, _handle, _by);
  }

  /// The mark on screen at [point]; the smallest when several are there.
  int? _markAt(Offset point, double reach) {
    final marks = widget.clip.marks;
    int? found;
    var smallest = double.infinity;
    for (var i = 0; i < marks.length; i++) {
      final mark = marks[i];
      final shown = mark.shows(widget.clip, widget.at) || i == widget.picked;
      if (!shown || !_touches(mark, widget.frame, point, reach)) continue;
      final bounds = _bounds(mark, widget.frame);
      final room = bounds.width * bounds.height;
      if (room <= smallest) {
        found = i;
        smallest = room;
      }
    }
    return found;
  }

  void _start(Offset point, double reach) {
    final marks = widget.clip.marks;
    final picked = widget.picked;
    int? index;
    var handle = -1;
    if (picked != null && picked < marks.length) {
      // A point of the picked mark, unless the finger is nearer its middle.
      final mark = marks[picked];
      final middle = _rect(mark, widget.frame).center;
      var nearest = math.min(reach, (point - middle).distance);
      final handles = _handles(mark, widget.frame);
      for (var h = 0; h < handles.length; h++) {
        final distance = (point - handles[h]).distance;
        if (distance <= nearest) {
          nearest = distance;
          index = picked;
          handle = h;
        }
      }
    }
    index ??= _markAt(point, reach);
    if (index == null) return;
    widget.onPick?.call(index);
    setState(() {
      _drag = index;
      _handle = handle;
      _by = Offset.zero;
    });
  }

  void _end() {
    final i = _drag;
    if (i == null) return;
    final marks = widget.clip.marks;
    final next = i < marks.length && _by != Offset.zero
        ? _dragged(marks[i], widget.frame, _handle, _by)
        : null;
    setState(() {
      _drag = null;
      _by = Offset.zero;
    });
    if (next != null) widget.onChange?.call(i, next);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      final size = box.biggest;
      final scale = size.width / widget.frame.width; // screen per frame pixel
      final marks = _marks;
      final clip = widget.clip.copyWith(marks: marks);
      final i = _drag ?? widget.picked;
      final editing = widget.onPick != null;
      final picked = editing && i != null && i < marks.length ? marks[i] : null;
      return Stack(fit: StackFit.expand, children: [
        for (final mark in marks)
          if (mark.kind == MarkKind.blur && mark.shows(clip, widget.at))
            _blur(mark, scale),
        CustomPaint(
          painter: _MarkPainter(
            frame: widget.frame,
            layers: [
              for (final group in markGroups(clip))
                if (widget.at >= group.first && widget.at < group.end)
                  group.marks,
            ],
            picked: picked,
            absent: picked != null && !picked.shows(clip, widget.at),
          ),
        ),
        if (editing) _touchArea(scale),
      ]);
    });
  }

  Widget _blur(Mark mark, double scale) {
    final rect = _rect(mark, widget.frame);
    final sigma =
        blurSigma(mark, widget.frame.width, widget.frame.height) * scale;
    return Positioned.fromRect(
      rect: Rect.fromLTRB(rect.left * scale, rect.top * scale,
          rect.right * scale, rect.bottom * scale),
      child: ClipRect(
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
          child: const SizedBox.expand(),
        ),
      ),
    );
  }

  Widget _touchArea(double scale) {
    final reach = 22 / scale; // about a fingertip
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      dragStartBehavior: DragStartBehavior.down,
      onTapUp: (details) => widget.onPick
          ?.call(_markAt(details.localPosition / scale, reach)),
      onPanStart: (details) => _start(details.localPosition / scale, reach),
      onPanUpdate: (details) {
        if (_drag != null) setState(() => _by += details.delta / scale);
      },
      onPanEnd: (_) => _end(),
      onPanCancel: _end,
    );
  }
}

class _MarkPainter extends CustomPainter {
  const _MarkPainter({
    required this.frame,
    required this.layers,
    required this.picked,
    required this.absent,
  });

  final Size frame;
  final List<List<Mark>> layers;
  final Mark? picked;

  /// The picked mark does not show at this time: it is drawn faintly.
  final bool absent;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / frame.width;
    final mark = picked;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.scale(scale);
    for (final marks in layers) {
      paintMarks(canvas, frame, marks);
    }
    if (mark != null && absent) {
      canvas.saveLayer(null, Paint()..color = const Color(0x55000000));
      paintMarks(canvas, frame, [mark]);
      canvas.restore();
    }
    canvas.restore();
    if (mark == null) return;
    // Its outline and the points to drag, in screen pixels.
    if (!mark.kind.isLine) {
      final room = _bounds(mark, frame);
      canvas.drawRect(
          Rect.fromLTRB(room.left * scale, room.top * scale,
              room.right * scale, room.bottom * scale),
          _stroke(accent, 1));
    }
    for (final point in _handles(mark, frame)) {
      canvas.drawCircle(point * scale, 7, Paint()..color = Colors.white);
      canvas.drawCircle(point * scale, 7, _stroke(accent, 2));
    }
  }

  @override
  bool shouldRepaint(_MarkPainter old) => true;

  /// Touches are for the gesture detector above, not the drawing.
  @override
  bool? hitTest(Offset position) => false;
}
