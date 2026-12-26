import 'dart:convert';

/// One piece of a source video. Times are in seconds.
class Clip {
  const Clip({
    required this.path,
    required this.name,
    required this.start,
    required this.end,
    required this.hasAudio,
  });

  final String path, name;
  final double start, end;
  final bool hasAudio;

  double get length => end - start;

  Map<String, dynamic> toJson() =>
      {'path': path, 'name': name, 'start': start, 'end': end, 'hasAudio': hasAudio};

  static Clip fromJson(Map<String, dynamic> j) => Clip(
        path: j['path'] as String,
        name: j['name'] as String,
        start: (j['start'] as num).toDouble(),
        end: (j['end'] as num).toDouble(),
        hasAudio: j['hasAudio'] as bool,
      );

  Clip copyWith({double? start, double? end}) => Clip(
        path: path,
        name: name,
        start: start ?? this.start,
        end: end ?? this.end,
        hasAudio: hasAudio,
      );
}

/// Ordered list of clips with undo/redo. Every edit returns false if ignored.
class Timeline {
  static const minLength = 0.1;

  List<Clip> _clips = const [];
  final _undo = <List<Clip>>[];
  final _redo = <List<Clip>>[];

  List<Clip> get clips => _clips;
  double get length => _clips.fold(0, (sum, c) => sum + c.length);
  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;

  void _commit(List<Clip> next) {
    _undo.add(_clips);
    _redo.clear();
    _clips = List.unmodifiable(next);
  }

  bool _has(int i) => i >= 0 && i < _clips.length;

  bool _inside(int i, double at) =>
      _has(i) &&
      at - _clips[i].start >= minLength &&
      _clips[i].end - at >= minLength;

  /// Replaces everything, with no undo history. Used to open a saved project.
  void load(List<Clip> clips) {
    _undo.clear();
    _redo.clear();
    _clips = List.unmodifiable(clips);
  }

  void add(Clip clip) => _commit([..._clips, clip]);

  bool split(int i, double at) {
    if (!_inside(i, at)) return false;
    final c = _clips[i];
    _commit([..._clips]..replaceRange(i, i + 1, [c.copyWith(end: at), c.copyWith(start: at)]));
    return true;
  }

  bool trimStart(int i, double at) {
    if (!_inside(i, at)) return false;
    _commit([..._clips]..[i] = _clips[i].copyWith(start: at));
    return true;
  }

  bool trimEnd(int i, double at) {
    if (!_inside(i, at)) return false;
    _commit([..._clips]..[i] = _clips[i].copyWith(end: at));
    return true;
  }

  bool remove(int i) {
    if (!_has(i)) return false;
    _commit([..._clips]..removeAt(i));
    return true;
  }

  bool clear() {
    if (_clips.isEmpty) return false;
    _commit([]);
    return true;
  }

  bool move(int from, int to) {
    if (!_has(from) || !_has(to) || from == to) return false;
    final next = [..._clips];
    next.insert(to, next.removeAt(from));
    _commit(next);
    return true;
  }

  void undo() {
    if (!canUndo) return;
    _redo.add(_clips);
    _clips = _undo.removeLast();
  }

  void redo() {
    if (!canRedo) return;
    _undo.add(_clips);
    _clips = _redo.removeLast();
  }
}

String encodeProject(List<Clip> clips, {required bool vertical}) => jsonEncode({
      'vertical': vertical,
      'clips': [for (final c in clips) c.toJson()],
    });

({List<Clip> clips, bool vertical}) decodeProject(String text) {
  final data = jsonDecode(text) as Map<String, dynamic>;
  return (
    clips: [for (final c in data['clips'] as List) Clip.fromJson(c as Map<String, dynamic>)],
    vertical: data['vertical'] as bool,
  );
}

/// FFmpeg arguments that join [clips] into one video.
/// [sources] holds the FFmpeg-readable input for each clip.
List<String> exportArguments(
  List<Clip> clips,
  List<String> sources,
  String target, {
  bool vertical = false,
}) {
  final w = vertical ? 720 : 1280;
  final h = vertical ? 1280 : 720;
  final filters = <String>[];
  final joined = StringBuffer();
  for (var i = 0; i < clips.length; i++) {
    filters.add('[$i:v:0]scale=$w:$h:force_original_aspect_ratio=decrease,'
        'pad=$w:$h:(ow-iw)/2:(oh-ih)/2,setsar=1,fps=30,format=yuv420p,'
        'setpts=PTS-STARTPTS[v$i]');
    filters.add(clips[i].hasAudio
        ? '[$i:a:0]aresample=48000,aformat=channel_layouts=stereo,asetpts=PTS-STARTPTS[a$i]'
        : 'anullsrc=r=48000:cl=stereo,atrim=duration=${clips[i].length.toStringAsFixed(3)}[a$i]');
    joined.write('[v$i][a$i]');
  }
  filters.add('${joined}concat=n=${clips.length}:v=1:a=1[v][a]');
  return [
    '-y',
    for (var i = 0; i < clips.length; i++) ...[
      '-ss', clips[i].start.toStringAsFixed(3),
      '-t', clips[i].length.toStringAsFixed(3),
      '-i', sources[i],
    ],
    '-filter_complex', filters.join(';'),
    '-map', '[v]', '-map', '[a]',
    '-c:v', 'libx264', '-preset', 'veryfast', '-crf', '23',
    '-c:a', 'aac', '-movflags', '+faststart',
    target,
  ];
}
