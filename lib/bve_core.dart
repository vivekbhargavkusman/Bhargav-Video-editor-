// Dart side of the C++23 engine in src/bve_core.cpp. The engine builds every
// FFmpeg command; Dart only runs them. The library is compiled by
// hook/build.dart, so no platform project needs to know about it.
import 'dart:convert';
import 'dart:ffi';

import 'package:ffi/ffi.dart';

import 'timeline.dart';

final class _Clip extends Struct {
  @Double()
  external double start;
  @Double()
  external double length;
  @Double()
  external double speed;
  @Double()
  external double volume;
  @Double()
  external double fadeIn;
  @Double()
  external double fadeOut;
  @Double()
  external double still;
  @Int32()
  external int hasAudio;
  @Int32()
  external int noPicture;
}

final class _Render extends Struct {
  @Int32()
  external int width;
  @Int32()
  external int height;
  @Int32()
  external int denoise;
  @Int32()
  external int gate;
}

final class _Mark extends Struct {
  external Pointer<Utf8> picture;
  @Double()
  external double blur;
  @Int32()
  external int first;
  @Int32()
  external int last;
  @Int32()
  external int x;
  @Int32()
  external int y;
  @Int32()
  external int width;
  @Int32()
  external int height;
}

final class _Mix extends Struct {
  @Double()
  external double total;
  @Double()
  external double musicVolume;
  @Int32()
  external int hasMusic;
  @Int32()
  external int duck;
  @Int32()
  external int normalize;
  @Int32()
  external int faststart;
}

@Native<Int64 Function(Pointer<_Clip>)>(symbol: 'bve_frame_count')
external int _frameCount(Pointer<_Clip> clip);

@Native<
    Int32 Function(Pointer<_Clip>, Pointer<_Render>, Pointer<_Mark>, Int32,
        Pointer<Utf8>, Pointer<Utf8>, Pointer<Uint8>, Int32)>(
    symbol: 'bve_marked_segment_args')
external int _segmentArgs(
    Pointer<_Clip> clip,
    Pointer<_Render> render,
    Pointer<_Mark> marks,
    int count,
    Pointer<Utf8> input,
    Pointer<Utf8> output,
    Pointer<Uint8> out,
    int cap);

@Native<
    Int32 Function(Pointer<_Mix>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>,
        Pointer<Uint8>, Int32)>(symbol: 'bve_finish_args')
external int _finishArgs(Pointer<_Mix> mix, Pointer<Utf8> list,
    Pointer<Utf8> music, Pointer<Utf8> output, Pointer<Uint8> out, int cap);

@Native<
    Int32 Function(Pointer<Utf8>, Double, Double, Double, Double,
        Pointer<Uint8>, Int32)>(symbol: 'bve_silence_args')
external int _silenceArgs(Pointer<Utf8> input, double start, double length,
    double noiseDb, double minSilence, Pointer<Uint8> out, int cap);

@Native<
    Int32 Function(Pointer<Utf8>, Double, Double, Double, Double,
        Pointer<Double>, Int32)>(symbol: 'bve_keep_ranges')
external int _keepRanges(Pointer<Utf8> log, double start, double length,
    double pad, double minPiece, Pointer<Double> pairs, int capPairs);

@Native<Int32 Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<Uint8>, Int32)>(
    symbol: 'bve_proxy_args')
external int _proxyArgs(
    Pointer<Utf8> input, Pointer<Utf8> output, Pointer<Uint8> out, int cap);

@Native<Int32 Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<Uint8>, Int32)>(
    symbol: 'bve_copy_args')
external int _copyArgs(
    Pointer<Utf8> input, Pointer<Utf8> output, Pointer<Uint8> out, int cap);

@Native<
    Int32 Function(Pointer<Utf8>, Double, Int32, Pointer<Utf8>,
        Pointer<Uint8>, Int32)>(symbol: 'bve_thumbnail_args')
external int _thumbnailArgs(Pointer<Utf8> input, double time, int height,
    Pointer<Utf8> output, Pointer<Uint8> out, int cap);

/// A mark of one clip as the engine takes it: a PNG file of the output size to
/// lay over the picture, or, without a file, an area to blur. It shows from
/// frame [first] to frame [last] of the clip, both included.
typedef ExportMark = ({
  String? picture,
  int first,
  int last,
  int x,
  int y,
  int width,
  int height,
  double blur,
});

/// The engine refused a value it was given.
class EngineException implements Exception {
  const EngineException(this.code);
  final int code;

  @override
  String toString() => 'The editing engine rejected a value (code $code)';
}

/// Calls an engine function twice (size, then data) and splits the result.
List<String> _arguments(
    Arena arena, int Function(Pointer<Uint8> out, int cap) call) {
  final need = call(nullptr, 0);
  if (need < 0) throw EngineException(need);
  final buffer = arena<Uint8>(need);
  if (call(buffer, need) != need) throw const EngineException(-6);
  return utf8.decode(buffer.asTypedList(need)).split('\u0000')..removeLast();
}

Pointer<_Clip> _nativeClip(Arena arena, Clip clip) {
  final native = arena<_Clip>();
  native.ref
    ..start = clip.start
    ..length = clip.length
    ..speed = clip.speed
    ..volume = clip.volume
    ..fadeIn = clip.fadeIn
    ..fadeOut = clip.fadeOut
    ..still = clip.still ?? -1.0
    ..hasAudio = clip.hasAudio ? 1 : 0
    ..noPicture = clip.isSound ? 1 : 0;
  return native;
}

abstract final class Engine {
  /// Number of 30 fps frames [clip] becomes in the exported video.
  static int frameCount(Clip clip) =>
      using((arena) => _frameCount(_nativeClip(arena, clip)));

  static List<String> segmentArgs(
    Clip clip, {
    required String input,
    required String output,
    required int width,
    required int height,
    required bool denoise,
    bool gate = false,
    List<ExportMark> marks = const [],
  }) {
    return using((arena) {
      final render = arena<_Render>();
      render.ref
        ..width = width
        ..height = height
        ..denoise = denoise ? 1 : 0
        ..gate = gate ? 1 : 0;
      final native = _nativeClip(arena, clip);
      final Pointer<_Mark> list =
          marks.isEmpty ? nullptr : arena<_Mark>(marks.length);
      for (final (i, mark) in marks.indexed) {
        list[i]
          ..picture = mark.picture?.toNativeUtf8(allocator: arena) ?? nullptr
          ..blur = mark.blur
          ..first = mark.first
          ..last = mark.last
          ..x = mark.x
          ..y = mark.y
          ..width = mark.width
          ..height = mark.height;
      }
      final from = input.toNativeUtf8(allocator: arena);
      final to = output.toNativeUtf8(allocator: arena);
      return _arguments(
          arena,
          (out, cap) => _segmentArgs(
              native, render, list, marks.length, from, to, out, cap));
    });
  }

  static List<String> finishArgs({
    required double total,
    required String list,
    required String output,
    String? music,
    double musicVolume = 0.3,
    bool duck = true,
    bool normalize = false,
    bool faststart = true,
  }) {
    return using((arena) {
      final mix = arena<_Mix>();
      mix.ref
        ..total = total
        ..musicVolume = musicVolume
        ..hasMusic = music == null ? 0 : 1
        ..duck = duck ? 1 : 0
        ..normalize = normalize ? 1 : 0
        ..faststart = faststart ? 1 : 0;
      final parts = list.toNativeUtf8(allocator: arena);
      final song = (music ?? '').toNativeUtf8(allocator: arena);
      final to = output.toNativeUtf8(allocator: arena);
      return _arguments(
          arena, (out, cap) => _finishArgs(mix, parts, song, to, out, cap));
    });
  }

  static List<String> silenceArgs(
    String input, {
    required double start,
    required double length,
    required double noiseDb,
    required double minSilence,
  }) {
    return using((arena) {
      final from = input.toNativeUtf8(allocator: arena);
      return _arguments(
          arena,
          (out, cap) => _silenceArgs(
              from, start, length, noiseDb, minSilence, out, cap));
    });
  }

  /// The parts to keep, read from the log of a [silenceArgs] run.
  static List<({double start, double end})> keepRanges(
    String log, {
    required double start,
    required double length,
    required double pad,
    required double minPiece,
  }) {
    return using((arena) {
      final text = log.toNativeUtf8(allocator: arena);
      final count =
          _keepRanges(text, start, length, pad, minPiece, nullptr, 0);
      if (count < 0) throw EngineException(count);
      final pairs = arena<Double>(count * 2 + 2);
      _keepRanges(text, start, length, pad, minPiece, pairs, count);
      return [
        for (var i = 0; i < count; i++)
          (start: pairs[i * 2], end: pairs[i * 2 + 1]),
      ];
    });
  }

  static List<String> proxyArgs(String input, String output) {
    return using((arena) {
      final from = input.toNativeUtf8(allocator: arena);
      final to = output.toNativeUtf8(allocator: arena);
      return _arguments(
          arena, (out, cap) => _proxyArgs(from, to, out, cap));
    });
  }

  static List<String> copyArgs(String input, String output) {
    return using((arena) {
      final from = input.toNativeUtf8(allocator: arena);
      final to = output.toNativeUtf8(allocator: arena);
      return _arguments(arena, (out, cap) => _copyArgs(from, to, out, cap));
    });
  }

  static List<String> thumbnailArgs(
      String input, double time, int height, String output) {
    return using((arena) {
      final from = input.toNativeUtf8(allocator: arena);
      final to = output.toNativeUtf8(allocator: arena);
      return _arguments(arena,
          (out, cap) => _thumbnailArgs(from, time, height, to, out, cap));
    });
  }
}
