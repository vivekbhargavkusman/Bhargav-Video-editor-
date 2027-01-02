// The panels that slide up from the bottom of the editor.
import 'dart:io';

import 'package:flutter/material.dart';

import 'media.dart';
import 'recorder.dart';
import 'timeline.dart';
import 'timeline_view.dart';

/// Shows a panel with a title. The future ends when the panel closes.
Future<void> _sheet(BuildContext context, String title,
        Widget Function(BuildContext context, StateSetter setSheet) content) =>
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => StatefulBuilder(
        builder: (context, setSheet) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(title, style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 12),
                content(context, setSheet),
              ],
            ),
          ),
        ),
      ),
    );

Widget _done(BuildContext context) => Align(
      alignment: Alignment.centerRight,
      child: FilledButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Done'),
      ),
    );

Widget _note(String text) => Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(text,
          style: const TextStyle(fontSize: 12, color: Colors.white60)),
    );

void showSpeedSheet(
    BuildContext context, double speed, ValueChanged<double> onPick) {
  _sheet(
    context,
    'Speed',
    (context, setSheet) => Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final value in const [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 4.0])
          ChoiceChip(
            label: Text(speedLabel(value)),
            selected: value == speed,
            onSelected: (_) {
              Navigator.pop(context);
              onPick(value);
            },
          ),
      ],
    ),
  );
}

/// One slider. [onDone] is called once, when the panel closes.
Future<void> showSliderSheet(
  BuildContext context, {
  required String title,
  required double value,
  required double min,
  required double max,
  required int divisions,
  required String Function(double value) label,
  required ValueChanged<double> onDone,
  String? note,
}) async {
  final start = value.clamp(min, max);
  var current = start;
  await _sheet(
    context,
    title,
    (context, setSheet) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(label(current), textAlign: TextAlign.center),
        Slider(
          value: current,
          min: min,
          max: max,
          divisions: divisions,
          onChanged: (v) => setSheet(() => current = v),
        ),
        if (note != null) _note(note),
        _done(context),
      ],
    ),
  );
  if (current != start) onDone(current);
}

Future<void> showFadeSheet(
  BuildContext context, {
  required double fadeIn,
  required double fadeOut,
  required void Function(double fadeIn, double fadeOut) onDone,
}) async {
  var into = fadeIn.clamp(0.0, 3.0);
  var out = fadeOut.clamp(0.0, 3.0);
  final before = (into, out);
  await _sheet(context, 'Sound fade', (context, setSheet) {
    Widget slider(String name, double value, ValueChanged<double> onChanged) =>
        Row(children: [
          SizedBox(width: 72, child: Text(name)),
          Expanded(
            child: Slider(
              value: value,
              max: 3,
              divisions: 30,
              onChanged: onChanged,
            ),
          ),
          SizedBox(width: 44, child: Text('${value.toStringAsFixed(1)} s')),
        ]);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        slider('Fade in', into, (v) => setSheet(() => into = v)),
        slider('Fade out', out, (v) => setSheet(() => out = v)),
        _done(context),
      ],
    );
  });
  if ((into, out) != before) onDone(into, out);
}

const _markColors = [
  Mark.yellow,
  0xFFFF3B30, // red
  0xFF34C759, // green
  0xFF0A84FF, // blue
  0xFFFFFFFF,
  0xFF000000,
];

/// Colour and size of a mark, or how strong a blur is. [onDone] is called once,
/// when the panel closes.
Future<void> showStyleSheet(
    BuildContext context, Mark mark, ValueChanged<Mark> onDone) async {
  var current = mark;
  final blur = mark.kind == MarkKind.blur;
  await _sheet(
    context,
    blur ? 'Blur strength' : 'Style',
    (context, setSheet) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!blur) ...[
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final colour in _markColors)
                InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () => setSheet(
                      () => current = current.copyWith(color: colour)),
                  child: Container(
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                          width: 2,
                          color: current.color == colour
                              ? Colors.white
                              : Colors.white24),
                    ),
                    child: CircleAvatar(
                        radius: 15, backgroundColor: Color(colour)),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
        ],
        Wrap(
          spacing: 8,
          children: [
            for (final (size, name) in const [
              (0.7, 'Small'),
              (1.0, 'Medium'),
              (1.5, 'Large'),
            ])
              ChoiceChip(
                label: Text(name),
                selected: current.size == size,
                onSelected: (_) =>
                    setSheet(() => current = current.copyWith(size: size)),
              ),
          ],
        ),
        const SizedBox(height: 8),
        _done(context),
      ],
    ),
  );
  if (current != mark) onDone(current);
}

void showSilenceSheet(
    BuildContext context, void Function(double noiseDb, double minPause) onRun) {
  var noise = -35.0;
  var pause = 0.6;
  _sheet(
    context,
    'Cut silences',
    (context, setSheet) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _note('Removes the quiet pauses from the selected clip. '
            'Undo brings them back.'),
        Text('Silence is anything below ${noise.round()} dB'),
        Slider(
          value: noise,
          min: -50,
          max: -20,
          divisions: 30,
          onChanged: (v) => setSheet(() => noise = v),
        ),
        Text('Shortest pause to cut: ${pause.toStringAsFixed(1)} s'),
        Slider(
          value: pause,
          min: 0.3,
          max: 2,
          divisions: 17,
          onChanged: (v) => setSheet(() => pause = v),
        ),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton.icon(
            onPressed: () {
              Navigator.pop(context);
              onRun(noise, pause);
            },
            icon: const Icon(Icons.content_cut),
            label: const Text('Cut silences'),
          ),
        ),
      ],
    ),
  );
}

void showCanvasSheet(
    BuildContext context, bool vertical, ValueChanged<bool> onPick) {
  _sheet(context, 'Canvas', (context, setSheet) {
    Widget choice(bool value, IconData icon, String name) => ListTile(
          leading: Icon(icon),
          title: Text(name),
          trailing: value == vertical ? const Icon(Icons.check) : null,
          onTap: () {
            Navigator.pop(context);
            onPick(value);
          },
        );
    return Column(children: [
      choice(false, Icons.crop_landscape, '16:9 landscape (YouTube)'),
      choice(true, Icons.crop_portrait, '9:16 portrait (Shorts and Reels)'),
    ]);
  });
}


void showPreviewSheet(
    BuildContext context, bool proxy, ValueChanged<bool> onChange) {
  _sheet(
    context,
    'Preview',
    (context, setSheet) => SwitchListTile(
      title: const Text('Smooth preview (proxy)'),
      subtitle: const Text('Plays small copies of your videos, for phones and '
          'PCs with about 4 GB RAM. Export still uses the originals.'),
      value: proxy,
      onChanged: (v) {
        Navigator.pop(context);
        onChange(v);
      },
    ),
  );
}

/// Background music and noise removal for the whole video, in one place.
void showSoundSheet(BuildContext context, Settings settings,
    {required ValueChanged<Settings> onChange, required VoidCallback onMusic}) {
  var current = settings;
  _sheet(context, 'Music & noise', (context, setSheet) {
    void change(Settings next) {
      setSheet(() => current = next);
      onChange(next);
    }

    final music = current.musicPath;
    return Column(children: [
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.music_note),
        title: Text(
            music == null ? 'Add background music' : current.musicName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis),
        subtitle: const Text('Plays under the whole video and voice'),
        trailing: Icon(music == null ? Icons.add : Icons.swap_horiz),
        onTap: () {
          Navigator.pop(context);
          onMusic();
        },
      ),
      if (music != null) ...[
        Text('Music volume ${(current.musicVolume * 100).round()}%'),
        Slider(
          value: current.musicVolume.clamp(0.0, 1.0),
          divisions: 20,
          onChanged: (v) =>
              setSheet(() => current = current.copyWith(musicVolume: v)),
          onChangeEnd: (v) => change(current.copyWith(musicVolume: v)),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Lower music under speech'),
          value: current.duck,
          onChanged: (v) => change(current.copyWith(duck: v)),
        ),
        TextButton.icon(
          onPressed: () => change(current.copyWith(removeMusic: true)),
          icon: const Icon(Icons.delete_outline),
          label: const Text('Remove music'),
        ),
      ],
      const Divider(),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Reduce noise'),
        subtitle: const Text('Lowers hiss and hum'),
        value: current.denoise,
        onChanged: (v) => change(current.copyWith(denoise: v)),
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Noise gate'),
        subtitle: const Text('Quietens faint sound between words'),
        value: current.noiseGate,
        onChanged: (v) => change(current.copyWith(noiseGate: v)),
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Normalize volume'),
        subtitle: const Text('Brings speech to a standard loudness'),
        value: current.normalize,
        onChanged: (v) => change(current.copyWith(normalize: v)),
      ),
      _note('Heard in the exported video, not in the preview.'),
    ]);
  });
}

/// Screen recording for tutorials, or a video from the camera.
void showRecordSheet(BuildContext context,
    {required ValueChanged<bool> onScreen, required VoidCallback onCamera}) {
  var microphone = true;
  _sheet(context, 'Record', (context, setSheet) {
    if (!ScreenRecorder.supported) {
      return const Text('Recording works on Android for now.');
    }
    return Column(children: [
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Record my voice with the screen'),
        value: microphone,
        onChanged: (v) => setSheet(() => microphone = v),
      ),
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.screen_share_outlined),
        title: const Text('Record screen'),
        subtitle: const Text('Stop from the notification or the app'),
        onTap: () {
          Navigator.pop(context);
          onScreen(microphone);
        },
      ),
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.videocam_outlined),
        title: const Text('Camera video with mic'),
        onTap: () {
          Navigator.pop(context);
          onCamera();
        },
      ),
    ]);
  });
}

/// The files of the project with their details. Tap one to add it again.
void showMediaSheet(BuildContext context, List<Media> media,
    Thumbnails thumbnails, void Function(Media) onAdd) {
  _sheet(context, 'Media', (context, setSheet) {
    if (media.isEmpty) return const Text('Add a video, photo or audio first.');
    return ListenableBuilder(
      listenable: thumbnails,
      builder: (context, child) => Column(children: [
        for (final item in media)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: SizedBox(
                width: 56, height: 40, child: _mediaPicture(item, thumbnails)),
            title: Text(item.name,
                maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(_mediaDetails(item)),
            trailing: const Icon(Icons.add),
            onTap: () {
              Navigator.pop(context);
              onAdd(item);
            },
          ),
      ]),
    );
  });
}

Widget _mediaPicture(Media item, Thumbnails thumbnails) {
  final file = switch (item.kind) {
    ClipKind.picture => item.path,
    ClipKind.video when File(item.path).existsSync() =>
      thumbnails.picture(item.path, item.seconds, 0),
    _ => null,
  };
  if (file == null) {
    return Icon(item.kind == ClipKind.sound
        ? Icons.music_note
        : Icons.movie_outlined);
  }
  return Image.file(File(file),
      fit: BoxFit.cover,
      cacheHeight: 96,
      errorBuilder: (context, error, stack) =>
          const Icon(Icons.broken_image_outlined));
}

/// For example "Video · 01:23.4 · 1920×1080 · 12.3 MB".
String _mediaDetails(Media item) {
  final file = File(item.path);
  return [
    switch (item.kind) {
      ClipKind.video => 'Video',
      ClipKind.picture => 'Photo',
      ClipKind.sound => 'Audio',
    },
    if (item.seconds > 0) formatTime(item.seconds),
    if (item.width > 0) '${item.width}×${item.height}',
    file.existsSync()
        ? '${(file.lengthSync() / (1024 * 1024)).toStringAsFixed(1)} MB'
        : 'missing',
  ].join(' · ');
}
