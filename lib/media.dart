// Everything that runs FFmpeg: reading files, thumbnails, preview copies,
// export, finding silence and saving the result.
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit_config.dart';
import 'package:ffmpeg_kit_flutter_new/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:ffmpeg_kit_flutter_new/statistics.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'bve_core.dart';
import 'mark_view.dart';
import 'timeline.dart';

/// Called with a value from 0 to 1 and what is being done.
typedef Report = void Function(double progress, String stage);

/// Something went wrong; [details] holds the end of FFmpeg's log.
class MediaException implements Exception {
  const MediaException(this.message, [this.details = '']);
  final String message, details;

  @override
  String toString() => message;
}

/// The user stopped the running work.
class Cancelled implements Exception {
  const Cancelled();
}

var _stopRequested = false;

/// Stops the running command and any that would follow it.
Future<void> stopWork() async {
  _stopRequested = true;
  await FFmpegKit.cancel();
}

/// Forgets an earlier [stopWork].
void allowWork() => _stopRequested = false;

/// Runs one FFmpeg command and returns its log.
Future<String> runFFmpeg(List<String> args,
    {void Function(double seconds)? onTime}) async {
  if (_stopRequested) throw const Cancelled();
  const failed = 'The video could not be processed';
  final done = Completer<String>();
  done.future.ignore(); // it may fail before it is awaited below
  await FFmpegKit.executeWithArgumentsAsync(
    args,
    (session) async {
      try {
        final code = await session.getReturnCode();
        final log = await session.getOutput() ?? '';
        if (ReturnCode.isSuccess(code)) {
          done.complete(log);
        } else if (ReturnCode.isCancel(code)) {
          done.completeError(const Cancelled());
        } else {
          final from = math.max(0, log.length - 1500);
          done.completeError(MediaException(failed, log.substring(from)));
        }
      } catch (error) {
        done.completeError(MediaException(failed, '$error'));
      }
    },
    null,
    onTime == null
        ? null
        : (Statistics statistics) => onTime(statistics.getTime() / 1000),
  );
  return done.future;
}

/// Length of a media file and what is in it, or null if it cannot be read.
Future<
    ({
      double seconds,
      bool hasVideo,
      bool hasAudio,
      int width,
      int height,
    })?> probe(String path) async {
  final session = await FFprobeKit.getMediaInformation(path);
  final info = session.getMediaInformation();
  final seconds = double.tryParse(info?.getDuration() ?? '');
  if (info == null || seconds == null || seconds <= 0) return null;
  final types = [for (final stream in info.getStreams()) stream.getType()];
  var width = 0, height = 0;
  for (final stream in info.getStreams()) {
    if (stream.getType() != 'video') continue;
    width = stream.getWidth() ?? 0;
    height = stream.getHeight() ?? 0;
    break;
  }
  return (
    seconds: seconds,
    hasVideo: types.contains('video'),
    hasAudio: types.contains('audio'),
    width: width,
    height: height,
  );
}

/// Copies a photo into the app as an upright PNG on black, at most 2160 pixels
/// on a side, so that the export shows what the preview shows: FFmpeg does not
/// turn photos by their camera tag the way Flutter does.
Future<({String path, int width, int height})> savePicture(
    String source) async {
  const maxSide = 2160;
  final buffer = await ui.ImmutableBuffer.fromFilePath(source);
  final codec = await ui.instantiateImageCodecWithSize(buffer,
      getTargetSize: (width, height) {
    final scale = math.min(1.0, maxSide / math.max(width, height));
    return ui.TargetImageSize(
        width: (width * scale).round(), height: (height * scale).round());
  });
  final decoded = (await codec.getNextFrame()).image;
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder)
    ..drawColor(const ui.Color(0xFF000000), ui.BlendMode.src)
    ..drawImage(decoded, ui.Offset.zero, ui.Paint());
  final flat = await recorder
      .endRecording()
      .toImage(decoded.width, decoded.height);
  final png = await flat.toByteData(format: ui.ImageByteFormat.png);
  if (png == null) throw const MediaException('This photo could not be read');

  final support = await getApplicationSupportDirectory();
  final folder =
      await Directory('${support.path}/media').create(recursive: true);
  final file = '${folder.path}/${await fileKey(source)}.png';
  await File('$file.part').writeAsBytes(png.buffer.asUint8List(), flush: true);
  await File('$file.part').rename(file);
  return (path: file, width: flat.width, height: flat.height);
}

/// A short name for a file that changes when the file changes, so cached
/// copies can be used again after a restart.
Future<String> fileKey(String path) async {
  final stat = await File(path).stat();
  final text = '$path|${stat.size}|${stat.modified.millisecondsSinceEpoch}';
  var hash = 0x811c9dc5;
  for (final unit in text.codeUnits) {
    hash = ((hash ^ unit) * 0x01000193) & 0xffffffff;
  }
  return hash.toRadixString(16);
}

Future<Directory> _cacheFolder(String name) async {
  final base = await getApplicationCacheDirectory();
  return Directory('${base.path}/$name').create(recursive: true);
}

/// Small pictures of the source videos for the timeline, made one at a time.
class Thumbnails extends ChangeNotifier {
  static const _height = 96;

  final _ready = <String, String>{};
  final _asked = <String>{};
  final _queue = <({String key, String source, double time})>[];
  Directory? _folder;
  bool _working = false;
  bool _paused = false;
  bool _disposed = false;

  /// Pauses the work while FFmpeg is needed for something bigger.
  void pause(bool value) {
    _paused = value;
    if (!value) scheduleMicrotask(_work);
  }

  /// The picture of [source] nearest to [time], or null while it is made.
  String? picture(String source, double length, double time) {
    final step = math.max(1.0, length / 120); // at most 120 per file
    final last = math.max(0, ((length - 0.1) / step).floor());
    final index = (time / step).round().clamp(0, last);
    final key = '$source#$index';
    final ready = _ready[key];
    if (ready == null && _asked.add(key)) {
      _queue.add((key: key, source: source, time: index * step));
      scheduleMicrotask(_work);
    }
    return ready;
  }

  Future<void> _work() async {
    if (_working) return;
    _working = true;
    try {
      while (_queue.isNotEmpty && !_paused && !_disposed) {
        final job = _queue.removeLast(); // newest first: it is on screen
        try {
          final folder = _folder ??= await _cacheFolder('thumbnails');
          final name = await fileKey(job.source);
          final file = '${folder.path}/${name}_${job.time.toStringAsFixed(1)}.jpg';
          if (!await File(file).exists()) {
            await runFFmpeg(
                Engine.thumbnailArgs(job.source, job.time, _height, file));
          }
          if (await File(file).exists() && !_disposed) {
            _ready[job.key] = file;
            notifyListeners();
          }
        } on Cancelled {
          _asked.remove(job.key);
        } catch (_) {
          // A missing picture only leaves an empty tile.
        }
      }
    } finally {
      _working = false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _queue.clear();
    super.dispose();
  }
}

/// Small copies of the sources for a smooth preview on weak devices.
class Proxies {
  bool enabled = false;
  final _ready = <String, String>{};

  /// The file the preview should play for [source].
  String playable(String source) =>
      enabled ? _ready[source] ?? source : source;

  /// Makes the missing copies. Export always uses the original files.
  Future<void> make(Iterable<String> sources, Report report) async {
    final todo = {
      for (final source in sources)
        if (!_ready.containsKey(source)) source,
    }.toList();
    if (todo.isEmpty) return;
    final folder = await _cacheFolder('proxies');
    for (var i = 0; i < todo.length; i++) {
      final source = todo[i];
      final stage = 'Making preview copy ${i + 1} of ${todo.length}';
      report(i / todo.length, stage);
      final file = '${folder.path}/${await fileKey(source)}.mp4';
      if (!await File(file).exists()) {
        final info = await probe(source);
        final partial = '$file.part.mp4';
        await runFFmpeg(
          Engine.proxyArgs(source, partial),
          onTime: info == null
              ? null
              : (double t) => report(
                  (i + (t / info.seconds).clamp(0.0, 1.0)) / todo.length,
                  stage),
        );
        await File(partial).rename(file);
      }
      _ready[source] = file;
    }
  }
}

/// Runs one part of the export; a failure says which part it was.
Future<void> _step(String part, List<String> args,
    {void Function(double seconds)? onTime}) async {
  try {
    await runFFmpeg(args, onTime: onTime);
  } on MediaException catch (error) {
    throw MediaException('$part: ${error.message}', error.details);
  }
}

/// The marks of [clip] as the engine takes them, for a video of [width] x
/// [height]: blurred areas, and pictures of the other marks written to
/// [folder] with names starting with [name].
Future<List<ExportMark>> _drawMarks(
    Clip clip, int width, int height, String folder, String name) async {
  final marks = <ExportMark>[];
  for (final mark in clip.marks) {
    if (mark.kind != MarkKind.blur) continue;
    final (:first, :end) = mark.framesOn(clip);
    final area = blurArea(mark, width, height);
    if (first >= end || area == null) continue;
    marks.add((
      picture: null,
      first: first,
      last: end - 1,
      x: area.x,
      y: area.y,
      width: area.width,
      height: area.height,
      blur: blurSigma(mark, width, height),
    ));
  }
  final size = ui.Size(width.toDouble(), height.toDouble());
  for (final (n, group) in markGroups(clip).indexed) {
    final recorder = ui.PictureRecorder();
    paintMarks(ui.Canvas(recorder), size, group.marks);
    final picture = recorder.endRecording();
    final image = await picture.toImage(width, height);
    picture.dispose();
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    if (png == null) throw const MediaException('A mark could not be drawn');
    final file = '$folder/$name-$n.png';
    await File(file).writeAsBytes(
        png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
        flush: true);
    marks.add((
      picture: file,
      first: group.first,
      last: group.end - 1,
      x: 0,
      y: 0,
      width: 0,
      height: 0,
      blur: 0.0,
    ));
  }
  return marks;
}

/// Renders the timeline into one MP4 in the app's cache folder.
Future<({File video, double seconds})> renderVideo(
    List<Clip> clips, Settings settings, Report report) async {
  final temporary = await getTemporaryDirectory();
  final folder = Directory('${temporary.path}/bve_render');
  if (await folder.exists()) await folder.delete(recursive: true);
  await folder.create(recursive: true);

  final size = settings.frame;
  final steps = clips.length + 1;
  final parts = <String>[];
  var frames = 0;
  for (var i = 0; i < clips.length; i++) {
    final stage = 'Rendering clip ${i + 1} of ${clips.length}';
    report(i / steps, stage);
    final count = Engine.frameCount(clips[i]);
    final part = 'part$i.mov';
    final marks = await _drawMarks(
        clips[i], size.width, size.height, folder.path, 'mark$i');
    await _step(
      'Clip ${i + 1} (${clips[i].name})',
      Engine.segmentArgs(
        clips[i],
        input: clips[i].path,
        output: '${folder.path}/$part',
        width: size.width,
        height: size.height,
        denoise: settings.denoise,
        gate: settings.noiseGate,
        marks: marks,
      ),
      onTime: (t) =>
          report((i + (t * 30 / count).clamp(0.0, 1.0)) / steps, stage),
    );
    parts.add(part);
    frames += count;
  }

  const joining = 'Joining clips and mixing sound';
  report(clips.length / steps, joining);
  final list = File('${folder.path}/parts.txt');
  await list.writeAsString([for (final part in parts) "file '$part'\n"].join());
  final video = File('${folder.path}/video.mp4');
  final seconds = frames / 30;
  await _step(
    'Joining and mixing',
    Engine.finishArgs(
      total: seconds,
      list: list.path,
      output: video.path,
      music: settings.musicPath,
      musicVolume: settings.musicVolume,
      duck: settings.duck,
      normalize: settings.normalize,
    ),
    onTime: (t) => report(
        (clips.length + (t / seconds).clamp(0.0, 1.0)) / steps, joining),
  );
  for (final part in parts) {
    await File('${folder.path}/$part').delete();
  }
  return (video: video, seconds: seconds);
}

/// Asks where to keep [video] and writes it there. Returns a message for the
/// user, or null when the dialog was closed.
Future<String?> saveVideo(
    File video, double seconds, String name, List<Clip> clips) async {
  if (Platform.isAndroid) {
    String? uri;
    try {
      uri = await FFmpegKitConfig.selectDocumentForWrite(name, 'video/mp4');
    } catch (_) {
      return null; // the plugin reports a closed dialog as an error
    }
    if (uri == null) return null;
    final target = await FFmpegKitConfig.getSafParameter(uri, 'wt');
    if (target == null || target.isEmpty) {
      throw const MediaException('Android did not allow writing the file');
    }
    await runFFmpeg(Engine.copyArgs(video.path, target));
    // Open the saved copy again to be sure that it really plays.
    final saved = await FFmpegKitConfig.getSafParameterForRead(uri);
    final check = saved == null ? null : await probe(saved);
    if (check == null || (check.seconds - seconds).abs() > 1) {
      throw const MediaException('The saved file could not be verified. '
          'Save it to the phone storage and try again.');
    }
    return 'Video saved';
  }
  final location = await getSaveLocation(
    suggestedName: name,
    acceptedTypeGroups: const [
      XTypeGroup(label: 'MP4 video', extensions: ['mp4']),
    ],
  );
  if (location == null) return null;
  final path = location.path.toLowerCase().endsWith('.mp4')
      ? location.path
      : '${location.path}.mp4';
  final wanted = path.toLowerCase();
  if (clips.any((clip) => clip.path.toLowerCase() == wanted)) {
    throw const MediaException(
        'That file is used in this project. Save under another name.');
  }
  await video.copy(path);
  return 'Saved to $path';
}

/// The parts of [clip] that are not silent, in source seconds.
Future<List<({double start, double end})>> findSound(Clip clip,
    {required double noiseDb, required double minPause}) async {
  // The pause length is meant as heard, so it is scaled for the clip speed.
  final log = await runFFmpeg(Engine.silenceArgs(
    clip.path,
    start: clip.start,
    length: clip.length,
    noiseDb: noiseDb,
    minSilence: minPause * clip.speed,
  ));
  return Engine.keepRanges(
    log,
    start: clip.start,
    length: clip.length,
    pad: 0.15 * clip.speed,
    minPiece: Timeline.minLength * clip.speed,
  );
}
