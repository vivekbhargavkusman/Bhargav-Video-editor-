import 'package:bhargav_video_editor/timeline.dart';
import 'package:flutter_test/flutter_test.dart';

const clip = Clip(path: 'a.mp4', name: 'a.mp4', start: 0, end: 10, hasAudio: true);

void main() {
  test('split, undo, redo', () {
    final t = Timeline()..add(clip);
    expect(t.split(0, 4), isTrue);
    expect(t.clips.map((c) => c.length), [4, 6]);
    t.undo();
    expect(t.clips.length, 1);
    t.redo();
    expect(t.clips.length, 2);
  });

  test('edits at the edges are ignored', () {
    final t = Timeline()..add(clip);
    expect(t.split(0, 0), isFalse);
    expect(t.trimEnd(0, 10), isFalse);
    expect(t.move(0, 1), isFalse);
  });

  test('silent clips get generated audio', () {
    const silent = Clip(path: 'b.mp4', name: 'b.mp4', start: 1, end: 3, hasAudio: false);
    final args = exportArguments([clip, silent], ['a', 'b'], 'out.mp4');
    final filter = args[args.indexOf('-filter_complex') + 1];
    expect(filter, contains('anullsrc'));
    expect(filter, contains('concat=n=2'));
  });

  test('project survives save and open', () {
    final saved = decodeProject(encodeProject([clip], vertical: true));
    expect(saved.vertical, isTrue);
    expect(saved.clips.single.toJson(), clip.toJson());
  });

  test('new project can be undone', () {
    final t = Timeline()..add(clip);
    expect(t.clear(), isTrue);
    expect(t.clips, isEmpty);
    t.undo();
    expect(t.clips.length, 1);
  });
}
