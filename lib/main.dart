import 'dart:async';
import 'dart:io';

import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit_config.dart';
import 'package:ffmpeg_kit_flutter_new/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';

import 'timeline.dart';

void main() {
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
  VideoPlayerController? player;
  String? loaded;
  bool advancing = false;
  int request = 0; // only the latest show() may set up the preview

  Future<void> saving = Future.value();

  bool playingAll = false;
  int selected = 0;
  double position = 0;
  bool busy = false;
  bool vertical = false;
  String status = 'Video jodein';

  Clip? get clip => timeline.clips.isEmpty ? null : timeline.clips[selected];

  @override
  void initState() {
    super.initState();
    _run(restore);
  }

  @override
  void dispose() {
    player?.dispose();
    super.dispose();
  }

  Duration _time(double seconds) => Duration(milliseconds: (seconds * 1000).round());

  Future<File> _projectFile() async =>
      File('${(await getApplicationSupportDirectory()).path}/project.json');

  /// Saves after every change. Writes are queued so they cannot overlap.
  void save() {
    final text = encodeProject(timeline.clips, vertical: vertical);
    saving = saving
        .then((_) async => (await _projectFile()).writeAsString(text, flush: true))
        .then<void>((_) {})
        .catchError((Object error) {
      if (mounted) setState(() => status = 'Project save nahi hua: $error');
    });
  }

  Future<void> restore() async {
    final file = await _projectFile();
    if (!await file.exists()) return;
    final project = decodeProject(await file.readAsString());
    final found = [
      for (final c in project.clips)
        if (await File(c.path).exists()) c,
    ];
    if (!mounted) return;
    timeline.load(found);
    final missing = project.clips.length - found.length;
    setState(() {
      vertical = project.vertical;
      status = missing == 0 ? 'Pichhla project khul gaya' : '$missing clip ki file nahi mili';
    });
    await show(0);
  }

  /// Follows the preview and stops it at the end of the selected clip.
  Future<void> tick() async {
    final v = player?.value;
    final c = clip;
    if (!mounted || v == null || c == null || advancing) return;
    final now = v.position.inMilliseconds / 1000;
    setState(() => position = now);
    final ended = (v.isPlaying && now >= c.end - 0.05) || (playingAll && v.isCompleted);
    if (!ended) return;
    advancing = true;
    try {
      await player?.pause();
      if (playingAll && selected < timeline.clips.length - 1) {
        await show(selected + 1);
        playingAll = true;
        await player?.play();
      } else {
        playingAll = false;
      }
    } finally {
      advancing = false;
    }
  }

  Future<void> playAll() async {
    if (timeline.clips.isEmpty) return;
    await show(0);
    playingAll = true;
    await player?.play();
  }

  Future<void> playPause() async {
    final p = player;
    final c = clip;
    if (p == null || c == null) return;
    if (p.value.isPlaying) {
      await p.pause();
      return;
    }
    if (position >= c.end - 0.1) await p.seekTo(_time(c.start));
    await p.play();
  }

  /// Loads the selected clip into the preview.
  Future<void> show([int? index]) async {
    final mine = ++request;
    playingAll = false;
    final count = timeline.clips.length;
    setState(() {
      selected = count == 0 ? 0 : (index ?? selected).clamp(0, count - 1);
      position = clip?.start ?? 0;
    });
    final c = clip;
    if (c?.path != loaded) {
      final old = player;
      old?.removeListener(tick);
      setState(() {
        player = null;
        loaded = null;
      });
      await old?.dispose();
      if (c == null || mine != request) return;
      final next = VideoPlayerController.file(File(c.path));
      try {
        await next.initialize();
      } catch (error) {
        await next.dispose();
        if (mounted) setState(() => status = 'Preview nahi chala: $error');
        return;
      }
      if (!mounted || mine != request) {
        await next.dispose();
        return;
      }
      next.addListener(tick);
      setState(() {
        player = next;
        loaded = c.path;
      });
    }
    if (c == null) return;
    await player?.pause();
    await player?.seekTo(_time(c.start));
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
          final file = await ImagePicker().pickVideo(source: ImageSource.gallery);
          paths = file == null ? [] : [file.path];
        } else {
          final files = await openFiles(acceptedTypeGroups: const [
            XTypeGroup(label: 'Video', extensions: ['mp4', 'mkv', 'mov']),
          ]);
          paths = [for (final f in files) f.path];
        }
        for (final path in paths) {
          final session = await FFprobeKit.getMediaInformation(path);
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
        save();
        await show(timeline.clips.length - 1);
      });

  Future<void> export() => _run(() async {
        final clips = timeline.clips;
        if (clips.isEmpty) return;
        playingAll = false;
        await player?.pause();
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
        final sources = [for (final c in clips) c.path];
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
      save();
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
            tooltip: 'Naya project',
            icon: const Icon(Icons.note_add_outlined),
            // Undo brings the clips back.
            onPressed: ready ? () => edit(timeline.clear) : null,
          ),
          IconButton(
            tooltip: 'Undo',
            icon: const Icon(Icons.undo),
            onPressed: busy || !timeline.canUndo
                ? null
                : () {
                    timeline.undo();
                    save();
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
                    save();
                    show();
                  },
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          AspectRatio(
            aspectRatio: 16 / 9,
            child: ColoredBox(
              color: Colors.black,
              child: player == null
                  ? null
                  : Center(
                      child: AspectRatio(
                        aspectRatio: player!.value.aspectRatio,
                        child: VideoPlayer(player!),
                      ),
                    ),
            ),
          ),
          if (c != null) ...[
            Slider(
              min: c.start,
              max: c.end,
              value: position.clamp(c.start, c.end),
              onChanged: busy
                  ? null
                  : (v) {
                      setState(() => position = v);
                      player?.seekTo(_time(v));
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
              OutlinedButton(onPressed: ready ? playPause : null, child: const Text('Play / Pause')),
              OutlinedButton(onPressed: ready ? playAll : null, child: const Text('Poora play')),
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
            onChanged: busy
                ? null
                : (v) {
                    setState(() => vertical = v);
                    save();
                  },
          ),
          FilledButton(onPressed: ready ? export : null, child: const Text('720p export')),
          if (busy) const LinearProgressIndicator(),
          SelectableText(status),
        ],
      ),
    );
  }
}
