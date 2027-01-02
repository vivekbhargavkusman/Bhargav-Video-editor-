import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'media.dart';
import 'preview.dart';
import 'timeline.dart';

const accent = Color(0xFFFFD60A); // selection
const panel = Color(0xFF0E0F13); // background
const trackColor = Color(0xFF1B1D22);

String speedLabel(double speed) =>
    speed == speed.roundToDouble() ? '${speed.toInt()}x' : '${speed}x';

/// Lets a mouse drag a list sideways, as a finger does.
class MouseDragScroll extends MaterialScrollBehavior {
  const MouseDragScroll();

  @override
  Set<PointerDeviceKind> get dragDevices => PointerDeviceKind.values.toSet();
}

/// The timeline: it scrolls under a playhead that stays in the middle.
class TimelineView extends StatefulWidget {
  const TimelineView({
    super.key,
    required this.timeline,
    required this.preview,
    required this.thumbnails,
    required this.proxies,
    required this.musicName,
    required this.selected,
    required this.onSelect,
    required this.onTrim,
    required this.onAudio,
  });

  final Timeline timeline;
  final Preview preview;
  final Thumbnails thumbnails;
  final Proxies proxies;

  /// Name of the music track, or null when there is none.
  final String? musicName;
  final int? selected;
  final ValueChanged<int?> onSelect;

  /// Called when a trim handle is released.
  final void Function(int index, Clip next, bool fromStart) onTrim;
  final VoidCallback onAudio;

  static const height = 160.0;

  @override
  State<TimelineView> createState() => _TimelineViewState();
}

class _TimelineViewState extends State<TimelineView> {
  static const _scale = 60.0; // pixels per second
  static const _tile = 56.0; // width of one thumbnail
  static const _audioTop = 28.0;
  static const _audioHeight = 38.0;
  static const _trackTop = 76.0;
  static const _pictureHeight = 56.0;
  static const _soundHeight = 16.0;
  static const _handle = 20.0;

  final _scroll = ScrollController();
  bool _scrolling = false; // the user is moving the timeline

  // While a trim handle is dragged:
  int? _dragIndex;
  Clip? _dragged; // the clip as it will be
  bool _dragFromStart = false;
  double _dragPixels = 0;
  double _dragOffset = 0; // scroll position when the drag began

  @override
  void initState() {
    super.initState();
    widget.preview.addListener(_follow);
  }

  @override
  void dispose() {
    widget.preview.removeListener(_follow);
    _scroll.dispose();
    super.dispose();
  }

  /// Scrolls so that the playhead time is in the middle.
  void _follow() {
    if (_scrolling || _dragIndex != null || !_scroll.hasClients) return;
    final position = _scroll.position;
    if (!position.hasContentDimensions) return;
    final target = (widget.preview.position * _scale)
        .clamp(0.0, position.maxScrollExtent);
    if ((_scroll.offset - target).abs() > 0.5) _scroll.jumpTo(target);
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _scrolling = true;
      widget.preview.pause();
    } else if (notification is ScrollUpdateNotification && _scrolling) {
      widget.preview.seek(_scroll.offset / _scale);
    } else if (notification is ScrollEndNotification) {
      _scrolling = false;
    }
    return false;
  }

  void _onWheel(PointerSignalEvent event) {
    if (event is PointerScrollEvent &&
        event.scrollDelta.dx == 0 &&
        event.scrollDelta.dy != 0) {
      widget.preview.pause();
      widget.preview
          .seek(widget.preview.position + event.scrollDelta.dy / _scale);
    }
  }

  void _startTrim(int index, bool fromStart) {
    widget.preview.pause();
    setState(() {
      _dragIndex = index;
      _dragged = widget.timeline.clips[index];
      _dragFromStart = fromStart;
      _dragPixels = 0;
      _dragOffset = _scroll.offset;
    });
  }

  void _moveTrim(double pixels) {
    final index = _dragIndex;
    if (index == null) return;
    final original = widget.timeline.clips[index];
    _dragPixels += pixels;
    final next = original.dragged(
        fromStart: _dragFromStart, delta: _dragPixels / _scale);
    setState(() => _dragged = next);
    if (_dragFromStart) {
      // Keep the left handle under the finger.
      final shift = (original.duration - next.duration) * _scale;
      final wanted = math.max(0.0, _dragOffset - shift);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _dragIndex != null && _scroll.hasClients) {
          _scroll.jumpTo(
              math.min(wanted, _scroll.position.maxScrollExtent));
        }
      });
    }
    if (!next.isStill) {
      widget.preview.peek(
          next.path,
          _dragFromStart
              ? next.start
              : math.max(next.start, next.end - 1 / 30));
    }
  }

  void _endTrim() {
    final index = _dragIndex;
    final next = _dragged;
    if (index == null || next == null) return;
    setState(() {
      _dragIndex = null;
      _dragged = null;
    });
    widget.onTrim(index, next, _dragFromStart);
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _follow();
    });
    return SizedBox(
      height: TimelineView.height,
      child: LayoutBuilder(builder: (context, box) {
        final half = box.maxWidth / 2;
        final clips = [...widget.timeline.clips];
        final index = _dragIndex;
        final dragged = _dragged;
        if (index != null && dragged != null && index < clips.length) {
          clips[index] = dragged;
        }
        final total = clips.fold(0.0, (sum, clip) => sum + clip.duration);
        return Stack(children: [
          Listener(
            onPointerSignal: _onWheel,
            child: NotificationListener<ScrollNotification>(
              onNotification: _onScroll,
              child: ScrollConfiguration(
                behavior: const MouseDragScroll(),
                child: SingleChildScrollView(
                  controller: _scroll,
                  scrollDirection: Axis.horizontal,
                  physics: const ClampingScrollPhysics(),
                  child: SizedBox(
                    width: total * _scale + box.maxWidth,
                    height: TimelineView.height,
                    child: ListenableBuilder(
                      listenable:
                          Listenable.merge([_scroll, widget.thumbnails]),
                      builder: (context, child) =>
                          _content(clips, total, half, box.maxWidth),
                    ),
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            left: half - 1,
            top: 4,
            bottom: 4,
            child: const IgnorePointer(
              child: SizedBox(width: 2, child: ColoredBox(color: Colors.white)),
            ),
          ),
        ]);
      }),
    );
  }

  /// Everything that scrolls. Second t sits at x = half + t * scale.
  Widget _content(List<Clip> clips, double total, double half, double width) {
    final from = _scroll.hasClients ? _scroll.offset : 0.0;
    final to = from + width;
    final children = <Widget>[
      Positioned.fill(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => widget.onSelect(null),
        ),
      ),
    ];

    // Ruler: only the seconds that are on screen.
    final first = math.max(0, ((from - half) / _scale).floor());
    final last = math.min(total.ceil(), ((to - half) / _scale).ceil());
    for (var s = first; s <= last; s++) {
      final label = s < 60
          ? '${s}s'
          : '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
      children.add(Positioned(
        left: half + s * _scale - 24,
        top: 4,
        width: 48,
        child: Text(label,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 11, color: Colors.white54)),
      ));
    }

    final musicName = widget.musicName;
    children.add(Positioned(
      left: half,
      top: _audioTop,
      width: math.max(total * _scale, 180.0),
      height: _audioHeight,
      child: Material(
        color: musicName == null ? trackColor : const Color(0xFF1E4D3A),
        borderRadius: BorderRadius.circular(6),
        child: InkWell(
          onTap: widget.onAudio,
          child: Row(children: [
            const SizedBox(width: 10),
            Icon(musicName == null ? Icons.add : Icons.music_note,
                size: 18, color: Colors.white70),
            const SizedBox(width: 6),
            Expanded(
              child: Text(musicName ?? 'Add music',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13, color: Colors.white70)),
            ),
          ]),
        ),
      ),
    ));

    final selected = widget.selected;
    var left = half;
    var selectedLeft = 0.0;
    var selectedWidth = 0.0;
    for (var i = 0; i < clips.length; i++) {
      final clipWidth = clips[i].duration * _scale;
      if (i == selected) {
        selectedLeft = left;
        selectedWidth = clipWidth;
      }
      if (left + clipWidth > from - _tile && left < to + _tile) {
        children.add(Positioned(
          left: left,
          top: _trackTop,
          width: clipWidth,
          height: _pictureHeight + _soundHeight,
          child: GestureDetector(
            onTap: () => widget.onSelect(i),
            child: _clipBody(clips[i], left, from, to),
          ),
        ));
      }
      left += clipWidth;
    }

    if (selected != null && selected < clips.length) {
      children.add(Positioned(
        key: const ValueKey('selection'),
        left: selectedLeft,
        top: _trackTop,
        width: selectedWidth,
        height: _pictureHeight + _soundHeight,
        child: IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border.all(color: accent, width: 3),
              borderRadius: BorderRadius.circular(6),
            ),
          ),
        ),
      ));
      children.add(_trimHandle(selected, true, selectedLeft - _handle));
      children.add(_trimHandle(selected, false, selectedLeft + selectedWidth));
    }
    return Stack(children: children);
  }

  Widget _clipBody(Clip clip, double left, double from, double to) {
    final clipWidth = clip.duration * _scale;
    final source = widget.proxies.playable(clip.path);
    final tiles = <Widget>[];
    final firstTile = math.max(0, ((from - left) / _tile).floor());
    final lastTile = math.min(
        (clipWidth / _tile).ceil(), ((to - left) / _tile).ceil());
    for (var k = firstTile; k < lastTile; k++) {
      final time = clip.sourceAt((k + 0.5) * _tile / _scale);
      final file = switch (clip.kind) {
        ClipKind.picture => clip.path,
        ClipKind.sound => null,
        ClipKind.video =>
          widget.thumbnails.picture(source, clip.sourceLength, time),
      };
      if (file != null) {
        tiles.add(Positioned(
          left: k * _tile,
          top: 0,
          width: _tile,
          height: _pictureHeight,
          child: Image.file(File(file),
              fit: BoxFit.cover,
              cacheHeight: 96,
              gaplessPlayback: true,
              errorBuilder: (context, error, stack) => const SizedBox()),
        ));
      }
    }
    final silent = !clip.hasAudio || clip.volume == 0;
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: Stack(children: [
        const Positioned.fill(child: ColoredBox(color: trackColor)),
        ...tiles,
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: _soundHeight,
          child: ColoredBox(
              color:
                  silent ? const Color(0xFF2A2B30) : const Color(0xFF3B1640)),
        ),
        Positioned(
          left: 4,
          top: 4,
          child: DecoratedBox(
            decoration: BoxDecoration(
                color: Colors.black54,
                borderRadius: BorderRadius.circular(4)),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
              child: Text('${clip.duration.toStringAsFixed(1)}s',
                  style: const TextStyle(fontSize: 11)),
            ),
          ),
        ),
        for (final mark in clip.marks) _markLine(clip, mark),
        if (clip.isStill)
          Positioned(
              right: 4,
              top: 4,
              child: Icon(clip.isPicture ? Icons.image : Icons.ac_unit,
                  size: 16)),
        if (clip.isSound)
          Positioned(
              left: 6,
              right: 6,
              top: 24,
              child: Text('♪ ${clip.name}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11))),
        if (clip.speed != 1)
          Positioned(
            left: 6,
            bottom: 1,
            child: Text(speedLabel(clip.speed),
                style: const TextStyle(fontSize: 10, color: accent)),
          ),
        const Positioned(
          right: 0,
          top: 0,
          bottom: 0,
          width: 1,
          child: ColoredBox(color: Colors.black),
        ),
      ]),
    );
  }

  /// A thin line under the pictures over the time a mark shows.
  Widget _markLine(Clip clip, Mark mark) {
    final (:first, :end) = mark.framesOn(clip);
    return Positioned(
      left: first * _scale / 30,
      width: math.max(0, end - first) * _scale / 30,
      bottom: _soundHeight,
      height: 3,
      child: ColoredBox(
          color:
              mark.kind == MarkKind.blur ? Colors.white : Color(mark.color)),
    );
  }

  Widget _trimHandle(int index, bool fromStart, double left) {
    const radius = Radius.circular(8);
    return Positioned(
      // The key keeps a running drag alive while other widgets come and go.
      key: ValueKey(fromStart ? 'trim-start' : 'trim-end'),
      left: left,
      top: _trackTop,
      width: _handle,
      height: _pictureHeight + _soundHeight,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: (_) => _startTrim(index, fromStart),
        onHorizontalDragUpdate: (details) => _moveTrim(details.delta.dx),
        onHorizontalDragEnd: (_) => _endTrim(),
        onHorizontalDragCancel: _endTrim,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: accent,
            borderRadius: fromStart
                ? const BorderRadius.horizontal(left: radius)
                : const BorderRadius.horizontal(right: radius),
          ),
          child: Icon(fromStart ? Icons.chevron_left : Icons.chevron_right,
              size: 20, color: Colors.black),
        ),
      ),
    );
  }
}
