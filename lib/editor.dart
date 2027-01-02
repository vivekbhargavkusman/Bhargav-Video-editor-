// The editor screen: top bar, picture, playback row, timeline and tools.
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';

import 'mark_view.dart';
import 'media.dart';
import 'preview.dart';
import 'project_store.dart';
import 'recorder.dart';
import 'sheets.dart';
import 'timeline.dart';
import 'timeline_view.dart';

class Editor extends StatefulWidget {
  const Editor({super.key});

  @override
  State<Editor> createState() => _EditorState();
}

class _EditorState extends State<Editor> with WidgetsBindingObserver {
  final _timeline = Timeline();
  final _proxies = Proxies();
  final _thumbnails = Thumbnails();
  late final _preview = Preview(_timeline, _proxies);
  Settings _settings = const Settings();
  int? _selected;
  int? _marking; // the clip whose mark tools are open
  int? _mark; // the picked mark of that clip

  // The long job in progress, shown on top of the editor.
  String? _stage;
  double? _progress;
  bool _canStop = false;

  Future<void> _saving = Future.value();
  List<Media> _media = []; // the files of the project, for the media bin
  bool _recording = false; // the screen is being recorded
  bool _ready = false; // the project is open

  static const _audioFiles = XTypeGroup(
    label: 'Audio',
    extensions: ['mp3', 'm4a', 'aac', 'wav', 'ogg', 'flac'],
    mimeTypes: ['audio/*'],
  );
  late final Future<ProjectStore> _store =
      getApplicationSupportDirectory().then(ProjectStore.new);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _run('Opening your project', _restore);
      _ready = true;
      await _collectRecording();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _preview.pause();
    }
    if (state == AppLifecycleState.resumed) _collectRecording();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _preview.dispose();
    _thumbnails.dispose();
    super.dispose();
  }

  // ---- Project ----

  /// Saves after every change. Writes are queued so they cannot overlap.
  void _save() {
    final text = encodeProject(_timeline.clips, _settings, _media);
    _saving = _writeAfter(_saving, text);
  }

  Future<void> _writeAfter(Future<void> previous, String text) async {
    await previous;
    try {
      await (await _store).save(text);
    } catch (error) {
      _say('The project could not be saved: $error');
    }
  }

  Future<void> _snapshot() async {
    try {
      await _saving;
      await (await _store).snapshot();
    } on FileSystemException catch (error) {
      _say('No recovery snapshot was made: ${error.message}');
    }
  }

  Future<void> _restore() async {
    final saved = await (await _store).load();
    if (saved == null) return;
    await _snapshot();
    var settings = saved.project.settings;
    final music = settings.musicPath;
    if (music != null && !await File(music).exists()) {
      settings = settings.copyWith(removeMusic: true);
    }
    if (!mounted) return;
    // Clips whose files are gone stay, so that they can be relinked.
    _timeline.load(saved.project.clips);
    _media = saved.project.media;
    setState(() => _settings = settings);
    if (saved.recovered) {
      _say('The project file was damaged. A recovery snapshot was opened.');
    }
    if (_missing.isNotEmpty) {
      _say('Some media is missing. Tap the project name to relink it.');
    }
    _proxies.enabled = settings.proxy;
    await _preview.seek(0);
    if (settings.proxy) {
      await _makeProxies();
      await _preview.refresh();
    }
  }

  /// Source files of the timeline that are no longer there.
  List<String> get _missing => [
        for (final path in {for (final clip in _timeline.clips) clip.path})
          if (!File(path).existsSync()) path,
      ];

  Future<void> _relink() => _run('Relinking media', () async {
        for (final old in _missing) {
          final uses = [..._timeline.clips.where((c) => c.path == old)];
          final kind = uses.first.kind;
          if (!await _confirm(
              '"${uses.first.name}" is missing', 'Choose its file.',
              yes: 'Choose')) {
            break;
          }
          final String path;
          if (kind == ClipKind.picture) {
            final photo = await _importPicture();
            if (photo == null) break;
            path = photo.path;
          } else {
            final picked = kind == ClipKind.sound
                ? await _pickSound()
                : (await _pickVideos()).firstOrNull;
            if (picked == null) break;
            final info = await probe(picked.path);
            if (info == null ||
                !(kind == ClipKind.sound ? info.hasAudio : info.hasVideo)) {
              throw const MediaException('This file could not be read');
            }
            final needed = uses.map((c) => c.end).reduce(math.max);
            if (info.seconds < needed - 0.1 ||
                (!info.hasAudio && uses.any((c) => c.hasAudio))) {
              throw const MediaException(
                  'This is not the same file: it is shorter or has no sound');
            }
            path = await _kept(picked.path);
          }
          _timeline.relink(old, path);
          _media = [
            for (final m in _media) m.path == old ? m.movedTo(path) : m,
          ];
          _save();
        }
        if (!mounted) return;
        setState(() {});
        if (_settings.proxy) await _makeProxies();
        await _preview.refresh();
      });

  void _setSettings(Settings settings) {
    setState(() => _settings = settings);
    _save();
  }

  Future<void> _rename() async {
    var text = _settings.title;
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Project name'),
        content: TextFormField(
          initialValue: text,
          autofocus: true,
          onChanged: (value) => text = value,
          onFieldSubmitted: (value) => Navigator.pop(context, value),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(context, text),
              child: const Text('Save')),
        ],
      ),
    );
    final trimmed = name?.trim() ?? '';
    if (trimmed.isNotEmpty && mounted) {
      _setSettings(_settings.copyWith(title: trimmed));
    }
  }

  Future<void> _newProject() async {
    if (_timeline.clips.isNotEmpty &&
        !await _confirm(
          'Start a new project?',
          'The timeline and the music are cleared. Undo brings the clips back.',
          yes: 'New project',
        )) {
      return;
    }
    await _snapshot();
    if (!mounted) return;
    _preview.pause();
    _timeline.clear();
    _media = [];
    _selected = null;
    _setSettings(Settings(
      vertical: _settings.vertical,
      resolution: _settings.resolution,
      proxy: _settings.proxy,
      copyMedia: _settings.copyMedia,
    ));
    await _preview.seek(0);
  }

  // ---- Messages and long jobs ----

  void _say(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
      ));
  }

  Future<bool> _confirm(String title, String text,
      {required String yes, String no = 'Cancel'}) async {
    if (!mounted) return false;
    final answer = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(text),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false), child: Text(no)),
          FilledButton(
              onPressed: () => Navigator.pop(context, true), child: Text(yes)),
        ],
      ),
    );
    return answer ?? false;
  }

  Future<void> _showError(MediaException error) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(error.message),
        content: error.details.isEmpty
            ? null
            : SingleChildScrollView(
                child: SelectableText(error.details,
                    style: const TextStyle(fontSize: 11)),
              ),
        actions: [
          TextButton(
              onPressed: () => Clipboard.setData(ClipboardData(
                  text: '${error.message}\n${error.details}')),
              child: const Text('Copy')),
          TextButton(
              onPressed: () => Navigator.pop(context), child: const Text('OK')),
        ],
      ),
    );
  }

  /// Runs a long job with a progress screen on top of the editor.
  Future<void> _run(String title, Future<void> Function() work,
      {bool canStop = false}) async {
    if (_stage != null) return;
    _preview.pause();
    _thumbnails.pause(true);
    allowWork();
    setState(() {
      _stage = title;
      _progress = null;
      _canStop = canStop;
    });
    MediaException? failure;
    try {
      await work();
    } on Cancelled {
      _say('Stopped');
    } on MediaException catch (error) {
      failure = error;
    } catch (error) {
      failure = MediaException('Something went wrong', '$error');
    } finally {
      allowWork(); // a stop must not affect later work
      _thumbnails.pause(false);
      if (mounted) {
        setState(() => _stage = null);
        // The job may have changed the timeline or stopped half way.
        _preview.refresh();
      }
    }
    if (failure != null) await _showError(failure);
  }

  void _report(double progress, String stage) {
    if (!mounted || _stage == null) return;
    setState(() {
      _progress = progress;
      _stage = stage;
    });
  }

  /// Makes preview copies. Only call this inside [_run].
  Future<void> _makeProxies() async {
    if (!mounted) return;
    setState(() => _canStop = true);
    await _proxies.make(
        [
          for (final clip in _timeline.clips)
            if (clip.kind == ClipKind.video && File(clip.path).existsSync())
              clip.path,
        ],
        _report);
  }

  // ---- Adding media ----

  Future<List<({String path, String name})>> _pickVideos() async {
    if (Platform.isAndroid) {
      final file = await ImagePicker().pickVideo(source: ImageSource.gallery);
      return file == null ? [] : [(path: file.path, name: '')];
    }
    final files = await openFiles(acceptedTypeGroups: const [
      XTypeGroup(label: 'Video', extensions: ['mp4', 'mkv', 'mov']),
    ]);
    return [for (final f in files) (path: f.path, name: f.name)];
  }

  /// A copy inside the app, so that the project does not depend on a file that
  /// can disappear. Android's picker already gives a temporary copy, which is
  /// moved; on Windows keeping a copy is a choice.
  Future<String> _kept(String path) async {
    if (!Platform.isAndroid && !_settings.copyMedia) return path;
    final support = await getApplicationSupportDirectory();
    final folder =
        await Directory('${support.path}/media').create(recursive: true);
    final name = path.split(Platform.pathSeparator).last;
    final dot = name.lastIndexOf('.');
    final suffix = dot < 0 ? '' : name.substring(dot);
    final copy = '${folder.path}/${await fileKey(path)}$suffix';
    if (await File(copy).exists()) return copy;
    if (Platform.isAndroid) {
      try {
        return (await File(path).rename(copy)).path;
      } on FileSystemException {
        // Another storage volume: copy below.
      }
    }
    final partial = await File(path).copy('$copy.part');
    return (await partial.rename(copy)).path;
  }

  Future<void> _addVideo() => _run('Adding video', () async {
        final picked = await _pickVideos();
        final first = _timeline.clips.length;
        for (final video in picked) {
          final info = await probe(video.path);
          if (info == null || !info.hasVideo) {
            throw const MediaException('This file could not be read as a video');
          }
          _append(Media(
            path: await _kept(video.path),
            name: video.name.isEmpty
                ? 'Video ${_timeline.clips.length + 1}'
                : video.name,
            seconds: info.seconds,
            hasAudio: info.hasAudio,
            width: info.width,
            height: info.height,
          ));
        }
        await _show(first);
      });

  Future<void> _addPicture() => _run('Adding photo', () async {
        final photo = await _importPicture();
        if (photo != null) await _place(photo);
      });

  /// Asks for a photo and copies it into the app; null when cancelled.
  Future<Media?> _importPicture() async {
    final String? path;
    var name = '';
    if (Platform.isAndroid) {
      // The picker shrinks large photos first, which saves memory.
      final file = await ImagePicker().pickImage(
          source: ImageSource.gallery, maxWidth: 2160, maxHeight: 2160);
      path = file?.path;
    } else {
      final file = await openFile(acceptedTypeGroups: const [
        XTypeGroup(
            label: 'Photo',
            extensions: ['jpg', 'jpeg', 'png', 'webp', 'bmp']),
      ]);
      path = file?.path;
      name = file?.name ?? '';
    }
    if (path == null) return null;
    final saved = await savePicture(path);
    final number = _media.where((m) => m.kind == ClipKind.picture).length + 1;
    return Media(
      path: saved.path,
      name: name.isEmpty ? 'Photo $number' : name,
      kind: ClipKind.picture,
      width: saved.width,
      height: saved.height,
    );
  }

  Future<({String path, String name})?> _pickSound() async {
    final file = await openFile(acceptedTypeGroups: const [_audioFiles]);
    return file == null ? null : (path: file.path, name: file.name);
  }

  /// An audio file as a clip of its own (music behind the video is separate).
  Future<void> _addSound() => _run('Adding audio', () async {
        final picked = await _pickSound();
        if (picked == null) return;
        final info = await probe(picked.path);
        if (info == null || !info.hasAudio) {
          throw const MediaException('No sound could be read from this file');
        }
        await _place(Media(
          path: await _kept(picked.path),
          name: picked.name,
          kind: ClipKind.sound,
          seconds: info.seconds,
          hasAudio: true,
        ));
      });

  /// Adds [media] to the end of the timeline and to the media bin.
  void _append(Media media) {
    if (!_media.any((m) => m.path == media.path)) _media.add(media);
    _timeline.add(media.toClip());
    _save();
  }

  /// Selects clip [i] and moves the playhead to it.
  Future<void> _show(int i) async {
    if (!mounted || i >= _timeline.clips.length) return;
    setState(() => _selected = i);
    await _preview.seek(_timeline.offsetOf(i));
    if (_settings.proxy) {
      await _makeProxies();
      await _preview.refresh();
    }
  }

  Future<void> _place(Media media) async {
    _append(media);
    await _show(_timeline.clips.length - 1);
  }

  void _openBin() => showMediaSheet(
      context, mediaOf(_media, _timeline.clips), _thumbnails, (media) {
        if (!File(media.path).existsSync()) {
          _say('This file is missing');
          return;
        }
        _run('Adding media', () => _place(media));
      });

  Future<void> _addMusic() => _run('Adding music', () async {
        final file = await openFile(acceptedTypeGroups: const [_audioFiles]);
        if (file == null) return;
        final info = await probe(file.path);
        if (info == null || !info.hasAudio) {
          throw const MediaException('No sound could be read from this file');
        }
        // Keep a copy, because the picked file may be a temporary one.
        final support = await getApplicationSupportDirectory();
        final folder = await Directory('${support.path}/music')
            .create(recursive: true);
        final dot = file.name.lastIndexOf('.');
        final suffix = dot < 0 ? '' : file.name.substring(dot);
        final copy = '${folder.path}/${await fileKey(file.path)}$suffix';
        if (!await File(copy).exists()) await File(file.path).copy(copy);
        if (!mounted) return;
        _setSettings(
            _settings.copyWith(musicPath: copy, musicName: file.name));
      });

  void _openSound() => showSoundSheet(context, _settings,
      onChange: _setSettings, onMusic: _addMusic);

  // ---- Recording ----

  void _openRecord() => showRecordSheet(context,
      onScreen: _recordScreen, onCamera: _recordCamera);

  Future<void> _recordScreen(bool microphone) async {
    _preview.pause();
    try {
      if (!await ScreenRecorder.start(microphone: microphone)) return;
      if (!mounted) return;
      setState(() => _recording = true);
      _say('Recording. Open any app and stop from the notification.');
      // A failure to start shows up a moment later.
      await Future<void>.delayed(const Duration(seconds: 1));
      await _collectRecording();
    } on PlatformException catch (error) {
      _say(error.message ?? 'The screen cannot be recorded');
    }
  }

  Future<void> _stopRecording() async {
    await ScreenRecorder.stop();
    await _collectRecording();
  }

  /// Puts a finished screen recording at the end of the timeline.
  Future<void> _collectRecording() async {
    // A recording waits while the editor is busy, and is taken later.
    if (!ScreenRecorder.supported || !_ready || _stage != null) return;
    final state = await ScreenRecorder.state();
    if (!mounted) return;
    setState(() => _recording = state.recording);
    if (state.error != null) _say(state.error!);
    final file = state.file;
    if (file == null) return;
    try {
      await _addRecording(file, 'Screen');
    } catch (error) {
      await _showError(MediaException('The recording was not added', '$error'));
    }
  }

  /// The camera app records picture and sound and hands the video back.
  Future<void> _recordCamera() => _run('Adding camera video', () async {
        final file = await ImagePicker().pickVideo(source: ImageSource.camera);
        if (file != null) {
          await _addRecording(await _kept(file.path), 'Camera');
        }
      });

  Future<void> _addRecording(String path, String label) async {
    final info = await probe(path);
    if (info == null || !info.hasVideo) {
      throw const MediaException('The recording could not be read');
    }
    final number = _media.where((m) => m.name.startsWith(label)).length + 1;
    _append(Media(
      path: path,
      name: '$label $number',
      seconds: info.seconds,
      hasAudio: info.hasAudio,
      width: info.width,
      height: info.height,
    ));
    if (!mounted) return;
    final i = _timeline.clips.length - 1;
    setState(() => _selected = i);
    await _preview.seek(_timeline.offsetOf(i));
  }

  // ---- Editing ----

  /// Applies a timeline edit, then saves and updates the preview.
  bool _edit(bool Function() change, [String? otherwise]) {
    _preview.pause();
    if (!change()) {
      if (otherwise != null) _say(otherwise);
      return false;
    }
    _changed();
    return true;
  }

  void _changed() {
    final count = _timeline.clips.length;
    setState(() {
      final selected = _selected;
      if (selected != null && selected >= count) {
        _selected = count == 0 ? null : count - 1;
      }
      final i = _selected;
      if (i != null && (_mark ?? 0) >= _timeline.clips[i].marks.length) {
        _mark = null;
      }
    });
    _save();
    _preview.seek(_preview.position);
  }

  /// An edit at the playhead, which must be on clip [i].
  bool _atPlayhead(int i, bool Function(double time) change) {
    if (_timeline.indexAt(_preview.position) != i) {
      _say('Move the playhead over the selected clip');
      return false;
    }
    return _edit(() => change(_preview.position),
        'Move the playhead further inside the clip');
  }

  void _update(int i, Clip next) => _edit(() => _timeline.update(i, next));

  void _startHere(int i) {
    if (_atPlayhead(i, _timeline.trimStart)) {
      _preview.seek(_timeline.offsetOf(i));
    }
  }

  void _freeze(int i) {
    if (!_atPlayhead(i, _timeline.freeze)) return;
    // The held picture is either here or right after the first half.
    final frozen = _timeline.clips[i].isStill ? i : i + 1;
    setState(() => _selected = frozen);
    _preview.seek(_timeline.offsetOf(frozen));
  }

  void _move(int i, int to) {
    if (_edit(() => _timeline.move(i, to))) {
      setState(() => _selected = to);
      _preview.seek(_timeline.offsetOf(to));
    }
  }

  void _delete(int i) {
    if (_edit(() => _timeline.remove(i))) setState(() => _selected = null);
  }

  void _trimmed(int i, Clip next, bool fromStart) {
    _edit(() => _timeline.update(i, next));
    // Show the edge that was moved, also when nothing changed.
    final start = _timeline.offsetOf(i);
    final last = start + _timeline.clips[i].duration - 1 / 30;
    _preview.seek(fromStart ? start : math.max(start, last));
  }

  void _openSpeed(int i) {
    final clip = _timeline.clips[i];
    showSpeedSheet(context, clip.speed,
        (speed) => _update(i, clip.copyWith(speed: speed)));
  }

  void _openVolume(int i) {
    final clip = _timeline.clips[i];
    showSliderSheet(
      context,
      title: 'Clip volume',
      value: clip.volume,
      min: 0,
      max: 2,
      divisions: 40,
      label: (v) => '${(v * 100).round()}%',
      note: 'Above 100% is heard in the exported video only.',
      onDone: (v) => _update(i, clip.copyWith(volume: v)),
    );
  }

  void _openFade(int i) {
    final clip = _timeline.clips[i];
    showFadeSheet(
      context,
      fadeIn: clip.fadeIn,
      fadeOut: clip.fadeOut,
      onDone: (into, out) =>
          _update(i, clip.copyWith(fadeIn: into, fadeOut: out)),
    );
  }

  void _openDuration(int i) {
    final clip = _timeline.clips[i];
    const min = Timeline.minStill;
    final max = math.max(10.0, clip.length);
    showSliderSheet(
      context,
      title: clip.isPicture ? 'Photo length' : 'Freeze frame length',
      value: clip.length,
      min: min,
      max: max,
      divisions: ((max - min) * 10).round(),
      label: (v) => '${v.toStringAsFixed(1)} s',
      onDone: (v) => _update(i, clip.copyWith(start: 0, end: v)),
    );
  }

  void _openSilence(int i) => showSilenceSheet(
      context, (noise, pause) => _cutSilences(i, noise, pause));

  Future<void> _cutSilences(int i, double noiseDb, double minPause) =>
      _run('Looking for silence', () async {
        final clip = _timeline.clips[i];
        final sound =
            await findSound(clip, noiseDb: noiseDb, minPause: minPause);
        if (!mounted) return;
        if (sound.isEmpty) {
          _say('All of it is below the silence level, so nothing was changed');
          return;
        }
        final kept =
            sound.fold(0.0, (sum, piece) => sum + piece.end - piece.start);
        if (kept > clip.length - 0.05) {
          _say('No pauses found');
          return;
        }
        _timeline.replace(i, [
          for (final (n, piece) in sound.indexed)
            clip.copyWith(
              start: piece.start,
              end: piece.end,
              fadeIn: n == 0 ? clip.fadeIn : 0,
              fadeOut: n == sound.length - 1 ? clip.fadeOut : 0,
            ),
        ]);
        _selected = null;
        _changed();
        await _preview.seek(_timeline.offsetOf(i));
        final removed = (clip.length - kept) / clip.speed;
        _say('Removed ${removed.toStringAsFixed(1)} s of silence');
      }, canStop: true);

  // ---- Marks: arrows, text, step numbers, blur and so on ----

  static const _markKinds = [
    (MarkKind.arrow, Icons.north_east, 'Arrow'),
    (MarkKind.box, Icons.crop_square, 'Box'),
    (MarkKind.label, Icons.title, 'Text'),
    (MarkKind.step, Icons.looks_one_outlined, 'Step'),
    (MarkKind.blur, Icons.blur_on, 'Blur'),
    (MarkKind.circle, Icons.circle_outlined, 'Circle'),
    (MarkKind.highlight, Icons.border_color, 'Highlight'),
    (MarkKind.spotlight, Icons.flare, 'Spotlight'),
    (MarkKind.callout, Icons.chat_bubble_outline, 'Callout'),
  ];

  /// Opens the mark tools on clip [i], with the playhead on it.
  Future<void> _annotate(int i) async {
    await _preview.pause();
    if (!mounted) return;
    setState(() {
      _selected = i;
      _marking = i;
      _mark = null;
    });
    if (_timeline.indexAt(_preview.position) != i) {
      await _preview.seek(_timeline.offsetOf(i));
    }
  }

  void _annotateHere() {
    if (_timeline.clips.isEmpty) {
      _say('Add a video first');
      return;
    }
    _annotate(_timeline.indexAt(_preview.position));
  }

  /// One step back out of the mark tools.
  void _leaveMarks() => setState(() {
        if (_mark != null) {
          _mark = null;
        } else {
          _marking = null;
        }
      });

  /// Width / height of the picture of [clip] on screen, 0 when it fills the
  /// frame, or null when it is not there yet.
  Future<double?> _pictureAspect(Clip clip) async {
    if (clip.isSound) return 0.0;
    if (!clip.isPicture) return _preview.aspectOf(clip.path);
    try {
      final data = await ui.ImmutableBuffer.fromFilePath(clip.path);
      final image = await ui.ImageDescriptor.encoded(data);
      final aspect = image.width / image.height;
      image.dispose();
      data.dispose();
      return aspect;
    } catch (_) {
      return null; // the photo is missing or damaged
    }
  }

  Future<void> _addMark(MarkKind kind) async {
    final i = _selected;
    if (i == null) return;
    await _preview.pause();
    if (_timeline.indexAt(_preview.position) != i) {
      await _preview.seek(_timeline.offsetOf(i));
    }
    if (!mounted || i >= _timeline.clips.length) return;
    final aspect = await _pictureAspect(_timeline.clips[i]);
    if (!mounted || i >= _timeline.clips.length) return;
    if (aspect == null) {
      _say('The picture is not ready yet. Try again in a moment.');
      return;
    }
    final clip = _timeline.clips[i];
    var mark = newMark(kind, aspect, _timeline.clips);
    // A blur hides something for the whole clip, and a held picture is marked
    // for as long as it is held. The others show for 3 seconds from here.
    if (kind != MarkKind.blur && !clip.isStill) {
      final here = clip.frameAt(_preview.position - _timeline.offsetOf(i));
      final from = math.max(0, math.min(here, clip.frames - 30));
      mark = mark.timed(clip.frameTicks(from), clip.frameTicks(from + 90));
    }
    _update(i, clip.copyWith(marks: [...clip.marks, mark]));
    setState(() => _mark = clip.marks.length);
    if (kind.hasText) await _editText();
  }

  void _changeMark(int i, int m, Mark next) {
    if (i >= _timeline.clips.length) return;
    final clip = _timeline.clips[i];
    if (m >= clip.marks.length) return;
    _update(i, clip.copyWith(marks: [...clip.marks]..[m] = next));
  }

  /// The picked mark and where it is, or null.
  ({int i, int m, Mark mark})? get _picked {
    final i = _selected, m = _mark;
    if (i == null || m == null || i >= _timeline.clips.length) return null;
    final marks = _timeline.clips[i].marks;
    return m < marks.length ? (i: i, m: m, mark: marks[m]) : null;
  }

  /// Sets when the picked mark starts or ends, from the frame on screen.
  void _timeMark({required bool start}) {
    final picked = _picked;
    if (picked == null) return;
    final (:i, :m, :mark) = picked;
    if (_timeline.indexAt(_preview.position) != i) {
      _say('Move the playhead over the selected clip');
      return;
    }
    final clip = _timeline.clips[i];
    final frame = clip.frameAt(_preview.position - _timeline.offsetOf(i));
    var from = mark.startTicks, until = mark.endTicks;
    if (start) {
      final here = clip.frameTicks(frame);
      from = here;
      if (until != null && until <= here) until = null;
    } else {
      final here = clip.frameTicks(frame + 1);
      until = here;
      if (from != null && from >= here) from = null;
    }
    _changeMark(i, m, mark.timed(from, until));
  }

  void _showMarkAlways() {
    final picked = _picked;
    if (picked == null) return;
    _changeMark(picked.i, picked.m, picked.mark.timed(null, null));
  }

  void _deleteMark() {
    final picked = _picked;
    if (picked == null) return;
    final clip = _timeline.clips[picked.i];
    _mark = null;
    _update(
        picked.i, clip.copyWith(marks: [...clip.marks]..removeAt(picked.m)));
  }

  Future<void> _editText() async {
    final picked = _picked;
    if (picked == null) return;
    final (:i, :m, :mark) = picked;
    final step = mark.kind == MarkKind.step;
    // A new label still says "Text": start with an empty box then.
    var text = mark.text == 'Text' ? '' : mark.text;
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(step ? 'Step number' : 'Text'),
        content: TextFormField(
          initialValue: text,
          autofocus: true,
          minLines: 1,
          maxLines: step ? 1 : 4,
          maxLength: step ? 3 : 200,
          keyboardType: step ? TextInputType.number : TextInputType.multiline,
          decoration: const InputDecoration(hintText: 'Type here'),
          onChanged: (value) => text = value,
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(context, text),
              child: const Text('Save')),
        ],
      ),
    );
    final typed = result?.trim() ?? '';
    if (typed.isEmpty || !mounted) return;
    _changeMark(i, m, mark.copyWith(text: typed));
  }

  void _openStyle() {
    final picked = _picked;
    if (picked == null) return;
    showStyleSheet(context, picked.mark,
        (next) => _changeMark(picked.i, picked.m, next));
  }

  /// Tools to add a mark, or for the picked one.
  List<Widget> _markTools() {
    final picked = _picked;
    if (picked == null) {
      return [
        for (final (kind, icon, label) in _markKinds)
          _Tool(icon, label, () => _addMark(kind)),
      ];
    }
    final kind = picked.mark.kind;
    final step = kind == MarkKind.step;
    return [
      if (kind.hasText || step)
        _Tool(Icons.text_fields, step ? 'Number' : 'Text', _editText),
      if (kind != MarkKind.spotlight)
        _Tool(Icons.palette_outlined,
            kind == MarkKind.blur ? 'Strength' : 'Style', _openStyle),
      _Tool(Icons.first_page, 'From here', () => _timeMark(start: true)),
      _Tool(Icons.last_page, 'Until here', () => _timeMark(start: false)),
      _Tool(Icons.all_inclusive, 'Whole clip', _showMarkAlways),
      _Tool(Icons.delete_outline, 'Delete', _deleteMark),
    ];
  }

  // ---- Export ----

  Future<void> _export() async {
    if (_timeline.clips.isEmpty) {
      _say('Add a video first');
      return;
    }
    if (_missing.isNotEmpty) {
      _say('Relink the missing media first (tap the project name)');
      return;
    }
    await _run('Exporting', () async {
      final clips = _timeline.clips;
      final title =
          _settings.title.replaceAll(RegExp(r'[\\/:*?"<>|]'), ' ').trim();
      final name = '${title.isEmpty ? 'Video' : title}.mp4';
      final result = await renderVideo(clips, _settings, _report);
      try {
        await _keep(result.video, result.seconds, name, clips);
      } finally {
        try {
          await result.video.delete();
        } on FileSystemException {
          // It is in the cache and is removed by the next export.
        }
      }
    }, canStop: true);
  }

  /// Saves the rendered video where the user wants it. The user can try again,
  /// so that a long export is not lost by closing the dialog.
  Future<void> _keep(
      File video, double seconds, String name, List<Clip> clips) async {
    while (mounted) {
      setState(() {
        _stage = 'Saving the video';
        _progress = null;
        _canStop = false;
      });
      var problem = 'The video is not saved yet';
      try {
        final message = await saveVideo(video, seconds, name, clips);
        if (message != null) {
          _say(message);
          return;
        }
      } on MediaException catch (error) {
        problem = error.message;
      } on FileSystemException catch (error) {
        problem = 'The video could not be saved there: ${error.message}';
      }
      final again = await _confirm(
        problem,
        'Choose a place to save the exported video, or discard it.',
        yes: 'Save',
        no: 'Discard',
      );
      if (!again) return;
    }
  }

  // ---- Screen ----

  @override
  Widget build(BuildContext context) {
    final index = _selected;
    final clip = index != null && index < _timeline.clips.length
        ? _timeline.clips[index]
        : null;
    final selected = clip == null ? null : index;
    // The mark tools belong to one clip and close when another is selected.
    if (_marking != selected) {
      _marking = null;
      _mark = null;
    }
    return PopScope(
      canPop: selected == null && _stage == null,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop || _stage != null) return;
        if (_marking != null) {
          _leaveMarks();
        } else {
          setState(() => _selected = null);
        }
      },
      child: Scaffold(
        backgroundColor: panel,
        body: SafeArea(
          child: Stack(children: [
            LayoutBuilder(builder: (context, box) {
              final screen = Column(children: [
                _topBar(),
                Expanded(child: _canvas(selected != null)),
                _transport(),
                TimelineView(
                  timeline: _timeline,
                  preview: _preview,
                  thumbnails: _thumbnails,
                  proxies: _proxies,
                  musicName:
                      _settings.musicPath == null ? null : _settings.musicName,
                  selected: selected,
                  onSelect: (i) => setState(() => _selected = i),
                  onTrim: _trimmed,
                  onAudio: _openSound,
                ),
                if (_recording) _recordingBar(),
                _toolbar(selected),
              ]);
              // A very short window scrolls instead of overflowing.
              if (box.maxHeight >= 480) return screen;
              return SingleChildScrollView(
                  child: SizedBox(height: 480, child: screen));
            }),
            if (_stage != null) _progressScreen(_stage!),
          ]),
        ),
      ),
    );
  }

  Widget _recordingBar() => Material(
        color: const Color(0xFF5A1518),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(children: [
            const Icon(Icons.fiber_manual_record, color: Colors.redAccent),
            const SizedBox(width: 8),
            const Expanded(child: Text('Recording the screen')),
            TextButton(onPressed: _stopRecording, child: const Text('Stop')),
          ]),
        ),
      );

  Widget _topBar() => Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 12, 4),
        child: Row(children: [
          IconButton(
            tooltip: 'Close project',
            icon: const Icon(Icons.close),
            onPressed: _newProject,
          ),
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: PopupMenuButton<VoidCallback>(
                tooltip: 'Project',
                onSelected: (action) => action(),
                itemBuilder: (context) => [
                  PopupMenuItem(
                      value: _rename, child: const Text('Rename project')),
                  PopupMenuItem(
                      value: _newProject, child: const Text('New project')),
                  if (_missing.isNotEmpty)
                    PopupMenuItem(
                        value: _relink,
                        child: const Text('Relink missing media')),
                  if (!Platform.isAndroid)
                    CheckedPopupMenuItem(
                      checked: _settings.copyMedia,
                      value: () => _setSettings(_settings.copyWith(
                          copyMedia: !_settings.copyMedia)),
                      child: const Text('Keep a copy of added videos'),
                    ),
                ],
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Flexible(
                      child: Text(_settings.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                    ),
                    const Icon(Icons.keyboard_arrow_down, size: 20),
                  ]),
                ),
              ),
            ),
          ),
          PopupMenuButton<int>(
            tooltip: 'Export quality',
            initialValue: _settings.resolution,
            onSelected: (value) =>
                _setSettings(_settings.copyWith(resolution: value)),
            itemBuilder: (context) => const [
              PopupMenuItem(value: 720, child: Text('HD (720p)')),
              PopupMenuItem(value: 1080, child: Text('FHD (1080p)')),
            ],
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Text(_settings.resolution == 1080 ? 'FHD' : 'HD',
                  style: const TextStyle(fontWeight: FontWeight.bold)),
            ),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Colors.white,
              foregroundColor: Colors.black,
              visualDensity: VisualDensity.compact,
            ),
            onPressed: _export,
            child: const Row(mainAxisSize: MainAxisSize.min, children: [
              Text('Export'),
              Icon(Icons.chevron_right, size: 18),
            ]),
          ),
        ]),
      );

  Widget _canvas(bool selected) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Center(
          child: AspectRatio(
            aspectRatio: _settings.vertical ? 9 / 16 : 16 / 9,
            child: ColoredBox(
              color: Colors.black,
              child: ListenableBuilder(
                listenable: _preview,
                builder: (context, child) => Stack(
                  fit: StackFit.expand,
                  children: [
                    _picture(selected),
                    if (_marksOnScreen() case final marks?) marks,
                  ],
                ),
              ),
            ),
          ),
        ),
      );

  Widget _picture(bool selected) {
    if (_timeline.clips.isEmpty) {
      return Center(
        child: FilledButton.icon(
          onPressed: _addVideo,
          icon: const Icon(Icons.add),
          label: const Text('Add video'),
        ),
      );
    }
    Widget framed(Widget child) => DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            border: selected ? Border.all(color: accent, width: 2) : null,
          ),
          child: child,
        );
    final clip = _preview.current;
    if (clip != null && clip.isPicture) {
      return framed(SizedBox.expand(
        child: Image.file(File(clip.path),
            fit: BoxFit.contain,
            gaplessPlayback: true,
            errorBuilder: (context, error, stack) =>
                const Center(child: Text('This photo is missing'))),
      ));
    }
    final problem = _preview.problem;
    if (problem != null) {
      return Center(child: Text(problem, textAlign: TextAlign.center));
    }
    if (clip != null && clip.isSound) {
      return framed(Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.music_note, size: 48, color: accent),
          Text(clip.name, textAlign: TextAlign.center),
        ]),
      ));
    }
    final video = _preview.video;
    if (video == null) return const Center(child: CircularProgressIndicator());
    return Center(
      child: AspectRatio(
        aspectRatio: video.value.aspectRatio,
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            border: selected ? Border.all(color: accent, width: 2) : null,
          ),
          child: VideoPlayer(video),
        ),
      ),
    );
  }

  /// The marks over the picture, or null when there are none to show.
  Widget? _marksOnScreen() {
    final clip = _preview.current;
    if (clip == null) return null;
    final i = _timeline.indexAt(_preview.position);
    final editing = _marking == i;
    if (!editing && clip.marks.isEmpty) return null;
    final size = _settings.frame;
    return MarkView(
      clip: clip,
      at: clip.frameAt(_preview.position - _timeline.offsetOf(i)),
      frame: Size(size.width.toDouble(), size.height.toDouble()),
      picked: editing ? _mark : null,
      onPick: editing
          ? (m) {
              _preview.pause();
              setState(() => _mark = m);
            }
          : null,
      onChange: editing ? (m, next) => _changeMark(i, m, next) : null,
    );
  }

  Widget _transport() => SizedBox(
        height: 48,
        child: ListenableBuilder(
          listenable: _preview,
          builder: (context, child) => Stack(
            alignment: Alignment.center,
            children: [
              Row(mainAxisSize: MainAxisSize.min, children: [
                _frameButton('Previous frame', Icons.skip_previous, -1),
                Text(
                  '${formatTime(_preview.position)} / '
                  '${formatTime(_timeline.duration)}',
                  style: TextStyle(
                      fontSize: 13,
                      fontFeatures: [FontFeature.tabularFigures()]),
                ),
                _frameButton('Next frame', Icons.skip_next, 1),
              ]),
              Align(
                alignment: Alignment.centerLeft,
                child: IconButton(
                  tooltip: _preview.playing ? 'Pause' : 'Play',
                  iconSize: 30,
                  icon: Icon(_preview.playing
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded),
                  onPressed: _timeline.clips.isEmpty
                      ? null
                      : () => _preview.playing
                          ? _preview.pause()
                          : _preview.play(),
                ),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  IconButton(
                    tooltip: 'Undo',
                    icon: const Icon(Icons.undo),
                    onPressed: _timeline.canUndo
                        ? () => _edit(_timeline.undo)
                        : null,
                  ),
                  IconButton(
                    tooltip: 'Redo',
                    icon: const Icon(Icons.redo),
                    onPressed: _timeline.canRedo
                        ? () => _edit(_timeline.redo)
                        : null,
                  ),
                ]),
              ),
            ],
          ),
        ),
      );

  Widget _frameButton(String tooltip, IconData icon, int frames) => IconButton(
        tooltip: tooltip,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(minWidth: 32, minHeight: 40),
        iconSize: 20,
        icon: Icon(icon),
        onPressed: _timeline.clips.isEmpty ? null : () => _step(frames),
      );

  /// Moves the playhead by frames of the exported video (30 a second).
  Future<void> _step(int frames) async {
    await _preview.pause();
    final last = (_timeline.duration * 30).round();
    final frame = (_preview.position * 30).round() + frames;
    await _preview.seek(frame.clamp(0, last) / 30);
  }

  /// Tools for the selected clip, or for the whole project.
  Widget _toolbar(int? i) {
    final List<Widget> tools;
    if (i != null && _marking == i) {
      tools = _markTools();
    } else if (i == null) {
      tools = [
        _Tool(Icons.add_box_outlined, 'Add video', _addVideo),
        _Tool(Icons.fiber_manual_record, 'Record', _openRecord),
        _Tool(Icons.gesture, 'Annotate', _annotateHere),
        _Tool(Icons.graphic_eq, 'Music/noise', _openSound),
        _Tool(Icons.add_photo_alternate_outlined, 'Add photo', _addPicture),
        _Tool(Icons.audio_file_outlined, 'Add audio', _addSound),
        _Tool(Icons.video_library_outlined, 'Media', _openBin),
        _Tool(
            Icons.aspect_ratio,
            'Canvas',
            () => showCanvasSheet(
                context,
                _settings.vertical,
                (vertical) =>
                    _setSettings(_settings.copyWith(vertical: vertical)))),
        _Tool(Icons.hd_outlined, 'Preview',
            () => showPreviewSheet(context, _settings.proxy, _setProxy)),
      ];
    } else {
      final clip = _timeline.clips[i];
      final sound = clip.hasAudio && !clip.isStill;
      tools = [
        _Tool(Icons.graphic_eq, 'Music/noise', _openSound),
        _Tool(Icons.content_cut, 'Split',
            () => _atPlayhead(i, _timeline.split)),
        _Tool(Icons.gesture, 'Annotate', () => _annotate(i)),
        if (!clip.isStill) _Tool(Icons.speed, 'Speed', () => _openSpeed(i)),
        if (sound)
          _Tool(Icons.volume_up_outlined, 'Volume', () => _openVolume(i)),
        if (sound) _Tool(Icons.gradient, 'Fade', () => _openFade(i)),
        if (!clip.isStill && !clip.isSound)
          _Tool(Icons.ac_unit, 'Freeze', () => _freeze(i)),
        if (clip.isStill)
          _Tool(Icons.timer_outlined, 'Duration', () => _openDuration(i)),
        if (sound)
          _Tool(Icons.graphic_eq, 'Cut silences', () => _openSilence(i)),
        _Tool(Icons.first_page, 'Start here', () => _startHere(i)),
        _Tool(Icons.last_page, 'End here',
            () => _atPlayhead(i, _timeline.trimEnd)),
        if (i > 0)
          _Tool(Icons.arrow_back, 'Move left', () => _move(i, i - 1)),
        if (i < _timeline.clips.length - 1)
          _Tool(Icons.arrow_forward, 'Move right', () => _move(i, i + 1)),
        _Tool(Icons.delete_outline, 'Delete', () => _delete(i)),
      ];
    }
    return Material(
      color: const Color(0xFF15161B),
      child: SizedBox(
        height: 68,
        child: Row(children: [
          if (i != null)
            IconButton(
              tooltip: 'Back',
              icon: const Icon(Icons.chevron_left),
              onPressed: () {
                if (_marking == i) {
                  _leaveMarks();
                } else {
                  setState(() => _selected = null);
                }
              },
            ),
          Expanded(
            child: ScrollConfiguration(
              behavior: const MouseDragScroll(),
              child: ListView(
                // A new list per mode, so each starts at its first tool.
                key: ValueKey((i == null, _marking == i, _mark == null)),
                scrollDirection: Axis.horizontal,
                children: tools,
              ),
            ),
          ),
        ]),
      ),
    );
  }

  Future<void> _setProxy(bool on) async {
    _proxies.enabled = on;
    _setSettings(_settings.copyWith(proxy: on));
    if (on) await _run('Making preview copies', _makeProxies, canStop: true);
    await _preview.refresh();
  }

  Widget _progressScreen(String stage) => Positioned.fill(
        child: ColoredBox(
          color: Colors.black87,
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(stage,
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 16)),
                  const SizedBox(height: 16),
                  LinearProgressIndicator(value: _progress),
                  const SizedBox(height: 16),
                  if (_canStop)
                    const TextButton(onPressed: stopWork, child: Text('Stop')),
                ],
              ),
            ),
          ),
        ),
      );
}

class _Tool extends StatelessWidget {
  const _Tool(this.icon, this.label, this.onTap);

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        child: SizedBox(
          width: 78,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon),
              const SizedBox(height: 4),
              Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11)),
            ],
          ),
        ),
      );
}
