import 'dart:convert';
import 'dart:io';

import 'package:bhargav_video_editor/project_store.dart';
import 'package:bhargav_video_editor/timeline.dart';
import 'package:flutter_test/flutter_test.dart';

const clip =
    Clip(path: 'a.mp4', name: 'a.mp4', start: 0, end: 10, hasAudio: true);

void main() {
  test('split, undo, redo', () {
    final t = Timeline()..add(clip);
    expect(t.split(4), isTrue);
    expect(t.clips.map((c) => c.length), [4, 6]);
    expect(t.undo(), isTrue);
    expect(t.clips.length, 1);
    expect(t.redo(), isTrue);
    expect(t.clips.length, 2);
  });

  test('edits at the edges are ignored', () {
    final t = Timeline()..add(clip);
    expect(t.split(0), isFalse);
    expect(t.trimEnd(10), isFalse);
    expect(t.move(0, 1), isFalse);
    expect(t.redo(), isFalse);
  });

  test('speed changes the time on the timeline, not the source used', () {
    final t = Timeline()
      ..add(clip.copyWith(speed: 2))
      ..add(clip);
    expect(t.clips.first.length, 10);
    expect(t.duration, 15);
    expect(t.indexAt(4.9), 0);
    expect(t.indexAt(5), 1);
    // 2 seconds of the timeline at 2x are 4 seconds of the source.
    expect(t.split(2), isTrue);
    expect(t.clips[0].end, 4);
    expect(t.clips[1].start, 4);
  });

  test('freeze frame holds the picture under the playhead', () {
    final t = Timeline()..add(clip);
    expect(t.freeze(4), isTrue);
    expect(t.clips.length, 3);
    final frozen = t.clips[1];
    expect(frozen.still, 4);
    expect(frozen.duration, 2);
    expect(frozen.hasAudio, isFalse);
    expect(t.duration, 12);
    expect(t.freeze(5), isFalse); // already a freeze frame
    t.undo();
    expect(t.clips.single.length, 10);
  });

  test('trim handles stop at the ends of the source', () {
    final cut = clip.copyWith(start: 2, end: 6);
    expect(cut.dragged(fromStart: true, delta: 1).start, 3);
    expect(cut.dragged(fromStart: true, delta: -9).start, 0);
    expect(cut.dragged(fromStart: false, delta: 9).end, 10);
    expect(cut.dragged(fromStart: false, delta: -9).length,
        closeTo(Timeline.minLength, 1e-9));
  });

  test('project survives save and open', () {
    const settings = Settings(
      title: 'Trip',
      vertical: true,
      resolution: 1080,
      denoise: true,
      musicPath: '/music/a.mp3',
      musicName: 'a.mp3',
      musicVolume: 0.5,
    );
    final clips = [clip.copyWith(speed: 0.5, volume: 1.5, fadeIn: 1)];
    final saved = decodeProject(encodeProject(clips, settings));
    expect(saved.clips.single.toJson(), clips.single.toJson());
    expect(saved.settings.toJson(), settings.toJson());
    expect(saved.settings.frame, (width: 1080, height: 1920));
  });

  test('opens a project saved by version 0.4', () {
    const old = '{"vertical":true,"clips":[{"path":"a.mp4","name":"a.mp4",'
        '"start":1,"end":5,"hasAudio":true}]}';
    final project = decodeProject(old);
    expect(project.clips.single.length, 4);
    expect(project.clips.single.speed, 1);
    expect(project.settings.vertical, isTrue);
    expect(project.settings.resolution, 720);
  });

  test('new project can be undone', () {
    final t = Timeline()..add(clip);
    expect(t.clear(), isTrue);
    expect(t.clips, isEmpty);
    t.undo();
    expect(t.clips.length, 1);
  });

  test('timeline time is exact whole ticks', () {
    expect(toTicks(1001 / 30000), 23543520); // one frame at 29.97 fps
    expect(toTicks(1 / 44100), 16000); // one audio sample
    // With decimal seconds 0.1 + 0.2 is not 0.3.
    final t = Timeline()
      ..add(clip.copyWith(end: 0.1))
      ..add(clip.copyWith(end: 0.2));
    expect(t.duration, 0.3);
    final saved = jsonDecode(encodeProject(t.clips, const Settings()));
    expect(saved['ticksPerSecond'], ticksPerSecond);
    expect(saved['clips'][0]['endTicks'], 70560000);
  });

  test('many cuts keep the length exact', () {
    final t = Timeline()..add(clip);
    for (var k = 1; k < 100; k++) {
      expect(t.split(k * 0.1), isTrue);
    }
    expect(t.clips.length, 100);
    expect(t.duration, 10);
  });

  test('relink also fixes the undo history', () {
    final t = Timeline()..add(clip);
    t.split(4);
    t.relink(clip.path, 'new.mp4');
    expect(t.clips.map((c) => c.path), ['new.mp4', 'new.mp4']);
    expect(t.undo(), isTrue);
    expect(t.clips.single.path, 'new.mp4');
  });

  test('project file is saved, snapshotted and recovered', () async {
    final folder = await Directory.systemTemp.createTemp('bve');
    final store = ProjectStore(folder);
    expect(await store.load(), isNull);
    await store.save(encodeProject([clip], const Settings(noiseGate: true)));
    await store.snapshot();
    await store.file.writeAsString('damaged');
    final found = await store.load();
    expect(found!.recovered, isTrue);
    expect(found.project.settings.noiseGate, isTrue);
    expect(await File('${folder.path}/unreadable.vexproj').readAsString(),
        'damaged');
    expect((await store.load())!.recovered, isFalse);
    await folder.delete(recursive: true);
  });

  test('a project from version 0.5 is carried over', () async {
    final folder = await Directory.systemTemp.createTemp('bve');
    await File('${folder.path}/project.json')
        .writeAsString(encodeProject([clip], const Settings()));
    final found = await ProjectStore(folder).load();
    expect(found!.project.clips.single.path, clip.path);
    await folder.delete(recursive: true);
  });

  test('a project from a newer version is not opened', () {
    expect(() => decodeProject('{"version": 99, "clips": []}'),
        throwsFormatException);
  });

  test('a photo is a still clip and stays one after save and open', () {
    const photo = Media(path: 'p.png', name: 'p', kind: ClipKind.picture);
    final t = Timeline()..add(photo.toClip());
    expect(t.clips.single.isStill, isTrue);
    expect(t.duration, 3);
    final saved =
        decodeProject(encodeProject(t.clips, const Settings(), [photo]));
    expect(saved.clips.single.isPicture, isTrue);
    expect(saved.media.single.path, 'p.png');
  });

  test('sound can be split but has no picture to freeze', () {
    const song = Media(
        path: 's.mp3',
        name: 's',
        kind: ClipKind.sound,
        seconds: 10,
        hasAudio: true);
    final t = Timeline()..add(song.toClip());
    expect(t.freeze(4), isFalse);
    expect(t.split(4), isTrue);
    expect(t.clips.map((c) => c.isSound), [true, true]);
  });

  test('an older project gets its media bin from the clips', () {
    final saved = decodeProject('{"clips": [{"path": "a.mp4", "name": "a", '
        '"start": 2, "end": 6, "hasAudio": true}]}');
    expect(saved.media.single.path, 'a.mp4');
    expect(saved.media.single.seconds, 6);
  });

  test('time is shown as minutes, seconds and tenths', () {
    expect(formatTime(0), '00:00.0');
    expect(formatTime(65.25), '01:05.2');
  });
}
