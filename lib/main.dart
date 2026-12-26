import 'dart:async';
import 'dart:io';

import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit_config.dart';
import 'package:ffmpeg_kit_flutter_new/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'timeline.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  runApp(MaterialApp(
    title: 'Bhargav Video Editor',
    theme: ThemeData(brightness: Brightness.dark, colorSchemeSeed: Colors.amber),
    home: const Editor(),
  ));
}

class Editor extends StatefulWidget {
  const Editor({super.key});

  @override
  State<Editor> createState() => _EditorState();
}

class _EditorState extends State<Editor> {
  final timeline = Timeline();
  final player = Player();
  late final video = VideoController(player);
  late final StreamSubscription<Duration> positions;

  int selected = 0;
  double position = 0;
  bool busy = false;
  bool vertical = false;
  String status = 'Video jodein';

  Clip? get clip => timeline.clips.isEmpty ? null : timeline.clips[selected];

  @override
  void initState() {
    super.initState();
    positions = player.stream.position.listen((p) {
      if (mounted) setState(() => position = p.inMilliseconds / 1000);
    });
  }

  @override
  void dispose() {
    positions.cancel();
    player.dispose();
    super.dispose();
  }

  Duration _time(double seconds) => Duration(milliseconds: (seconds * 1000).round());

  /// Loads the selected clip into the preview.
  Future<void> show([int? index]) async {
    final count = timeline.clips.length;
    setState(() {
      selected = count == 0 ? 0 : (index ?? selected).clamp(0, count - 1);
      position = clip?.start ?? 0;
    });
    final c = clip;
    if (c == null) {
      await player.stop();
    } else {
      await player.open(
        Media(c.path, start: _time(c.start), end: _time(c.end)),
        play: false,
      );
    }
  }

  Future<String> _readable(String path) async {
    if (!Platform.isAndroid) return path;
    final saf = await FFmpegKitConfig.getSafParameterForRead(path);
    if (saf == null) throw StateError('Android file access nahi mil saka');
    return saf;
  }

  Future<void> _run(Future<void> Function() work) async {
    setState(() => busy = true);
    try {
      await work();
    } catch (error) {
      if (mounted) setState(() => status = 'Error: $error');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> import() => _run(() async {
        final List<String> paths;
        if (Platform.isAndroid) {
          final path = await FFmpegKitConfig.selectDocumentForRead('video/*');
          paths = path == null ? [] : [path];
        } else {
          final files = await openFiles(acceptedTypeGroups: const [
            XTypeGroup(label: 'Video', extensions: ['mp4', 'mkv', 'mov']),
          ]);
          paths = [for (final f in files) f.path];
        }
        for (final path in paths) {
          final session = await FFprobeKit.getMediaInformation(await _readable(path));
          final info = session.getMediaInformation();
          final length = double.tryParse(info?.getDuration() ?? '');
          if (info == null || length == null) {
            throw StateError('Ye video padhi nahi ja saki');
          }
          final number = timeline.clips.length + 1;
          timeline.add(Clip(
            path: path,
            name: Platform.isAndroid ? 'Video $number' : path.split(Platform.pathSeparator).last,
            start: 0,
            end: length,
            hasAudio: info.getStreams().any((s) => s.getType() == 'audio'),
          ));
        }
        if (!mounted || paths.isEmpty) return;
        status = 'Video jud gayi';
        await show(timeline.clips.length - 1);
      });

  Future<void> export() => _run(() async {
        final clips = timeline.clips;
        if (clips.isEmpty) return;
        await player.pause();
        final String target;
        if (Platform.isAndroid) {
          final uri = await FFmpegKitConfig.selectDocumentForWrite('edited.mp4', 'video/mp4');
          if (uri == null) return;
          final saf = await FFmpegKitConfig.getSafParameterForWrite(uri);
          if (saf == null) throw StateError('Android file access nahi mil saka');
          target = saf;
        } else {
          final location = await getSaveLocation(suggestedName: 'edited.mp4');
          if (location == null) return;
          if (clips.any((c) => c.path == location.path)) {
            setState(() => status = 'Output ka naam alag rakhein');
            return;
          }
          target = location.path;
        }
        setState(() => status = 'Export ho raha hai...');
        final sources = [for (final c in clips) await _readable(c.path)];
        final session = await FFmpegKit.executeWithArguments(
          exportArguments(clips, sources, target, vertical: vertical),
        );
        final ok = ReturnCode.isSuccess(await session.getReturnCode());
        final log = ok ? '' : (await session.getOutput()) ?? '';
        if (!mounted) return;
        setState(() => status = ok
            ? 'Export ho gaya'
            : 'Export fail hua:\n${log.substring(log.length > 600 ? log.length - 600 : 0)}');
      });

  /// Runs a timeline edit, then refreshes the preview.
  void edit(bool Function() change, {int? select}) {
    if (change()) {
      show(select);
    } else {
      setState(() => status = 'Slider ko clip ke beech mein laayein');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = clip;
    final ready = c != null && !busy;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Bhargav Video Editor'),
        actions: [
          IconButton(
            tooltip: 'Undo',
            icon: const Icon(Icons.undo),
            onPressed: busy || !timeline.canUndo
                ? null
                : () {
                    timeline.undo();
                    show();
                  },
          ),
          IconButton(
            tooltip: 'Redo',
            icon: const Icon(Icons.redo),
            onPressed: busy || !timeline.canRedo
                ? null
                : () {
                    timeline.redo();
                    show();
                  },
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          AspectRatio(aspectRatio: 16 / 9, child: Video(controller: video, controls: NoVideoControls)),
          if (c != null) ...[
            Slider(
              min: c.start,
              max: c.end,
              value: position.clamp(c.start, c.end),
              onChanged: busy
                  ? null
                  : (v) {
                      setState(() => position = v);
                      player.seek(_time(v));
                    },
            ),
            Text('${position.toStringAsFixed(1)} s  |  Total ${timeline.length.toStringAsFixed(1)} s',
                textAlign: TextAlign.center),
          ],
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              FilledButton(onPressed: busy ? null : import, child: const Text('Video jodein')),
              OutlinedButton(onPressed: ready ? player.playOrPause : null, child: const Text('Play / Pause')),
              OutlinedButton(
                onPressed: ready ? () => edit(() => timeline.split(selected, position)) : null,
                child: const Text('Split'),
              ),
              OutlinedButton(
                onPressed: ready ? () => edit(() => timeline.trimStart(selected, position)) : null,
                child: const Text('Yahan se shuru'),
              ),
              OutlinedButton(
                onPressed: ready ? () => edit(() => timeline.trimEnd(selected, position)) : null,
                child: const Text('Yahan khatam'),
              ),
              OutlinedButton(
                onPressed: ready ? () => edit(() => timeline.remove(selected)) : null,
                child: const Text('Delete'),
              ),
              OutlinedButton(
                onPressed: ready && selected > 0
                    ? () => edit(() => timeline.move(selected, selected - 1), select: selected - 1)
                    : null,
                child: const Text('Pehle le jaayein'),
              ),
              OutlinedButton(
                onPressed: ready && selected < timeline.clips.length - 1
                    ? () => edit(() => timeline.move(selected, selected + 1), select: selected + 1)
                    : null,
                child: const Text('Baad mein le jaayein'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final (i, item) in timeline.clips.indexed)
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: ChoiceChip(
                      label: Text('${item.name} (${item.length.toStringAsFixed(1)} s)'),
                      selected: i == selected,
                      onSelected: busy ? null : (_) => show(i),
                    ),
                  ),
              ],
            ),
          ),
          SwitchListTile(
            title: const Text('9:16 (Shorts/Reels)'),
            value: vertical,
            onChanged: busy ? null : (v) => setState(() => vertical = v),
          ),
          FilledButton(onPressed: ready ? export : null, child: const Text('720p export')),
          if (busy) const LinearProgressIndicator(),
          SelectableText(status),
        ],
      ),
    );
  }
}
