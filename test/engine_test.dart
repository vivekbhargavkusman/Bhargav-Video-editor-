// Checks the Dart side of the C++23 engine. `flutter test` builds the library
// through hook/build.dart before running this.
import 'package:bhargav_video_editor/bve_core.dart';
import 'package:bhargav_video_editor/timeline.dart';
import 'package:flutter_test/flutter_test.dart';

const clip =
    Clip(path: 'a.mp4', name: 'a.mp4', start: 1, end: 5, hasAudio: true);

void main() {
  test('frame count follows the speed', () {
    expect(Engine.frameCount(clip), 120);
    expect(Engine.frameCount(clip.copyWith(speed: 2)), 60);
  });

  test('a clip command keeps file names and adds the noise filter', () {
    final args = Engine.segmentArgs(
      clip,
      input: 'in café.mp4',
      output: 'part0.mov',
      width: 1280,
      height: 720,
      denoise: true,
    );
    expect(args, contains('in café.mp4'));
    expect(args.last, 'part0.mov');
    expect(args.join(' '), contains('afftdn'));
  });

  test('Dart counts the frames of a clip like the engine', () {
    for (final speed in [0.25, 0.75, 1.0, 1.5, 4.0]) {
      final piece = clip.copyWith(end: 5.0167, speed: speed);
      expect(piece.frames, Engine.frameCount(piece));
    }
  });

  test('marks go into the clip command', () {
    final args = Engine.segmentArgs(
      clip,
      input: 'a.mp4',
      output: 'part0.mov',
      width: 1280,
      height: 720,
      denoise: false,
      marks: [
        (
          picture: 'mark.png',
          first: 0,
          last: 29,
          x: 0,
          y: 0,
          width: 0,
          height: 0,
          blur: 0.0,
        ),
        (
          picture: null,
          first: 30,
          last: 59,
          x: 10,
          y: 20,
          width: 100,
          height: 50,
          blur: 20.0,
        ),
      ],
    );
    expect(args, contains('mark.png'));
    final graph = args[args.indexOf('-filter_complex') + 1];
    expect(graph, contains("enable='between(n,0,29)'"));
    expect(graph, contains('crop=100:50:10:20,gblur=sigma=20.00'));
  });

  test('the saved copy does not ask for faststart', () {
    // Faststart reads the output again, which Android storage cannot do.
    expect(Engine.copyArgs('video.mp4', 'saf:1.mp4'),
        isNot(contains('+faststart')));
  });

  test('silence in the log gives the parts to keep', () {
    const log = '[silencedetect @ 0x1] silence_start: 1\n'
        '[silencedetect @ 0x1] silence_end: 2 | silence_duration: 1\n';
    final keep = Engine.keepRanges(log,
        start: 0, length: 3, pad: 0, minPiece: 0.1);
    expect(keep, [(start: 0.0, end: 1.0), (start: 2.0, end: 3.0)]);
  });

  test('values out of range are refused', () {
    expect(
      () => Engine.segmentArgs(
        clip.copyWith(speed: 9),
        input: 'a.mp4',
        output: 'b.mov',
        width: 1280,
        height: 720,
        denoise: false,
      ),
      throwsA(isA<EngineException>()),
    );
  });
}
