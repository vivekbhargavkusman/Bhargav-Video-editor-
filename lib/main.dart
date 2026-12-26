import 'dart:io';

import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit_config.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

void main() => runApp(MaterialApp(
      title: 'Bhargav Video Editor',
      theme: ThemeData(brightness: Brightness.dark, colorSchemeSeed: Colors.amber),
      home: const Editor(),
    ));

class Editor extends StatefulWidget {
  const Editor({super.key});

  @override
  State<Editor> createState() => _EditorState();
}

class _EditorState extends State<Editor> {
  String? input;
  final start = TextEditingController(text: '0');
  final end = TextEditingController(text: '10');
  String status = 'Video import karein';
  bool busy = false;

  Future<void> pick() async {
    final path = Platform.isAndroid
        ? await FFmpegKitConfig.selectDocumentForRead('video/*')
        : (await openFile(acceptedTypeGroups: const [
            XTypeGroup(label: 'Video', extensions: ['mp4', 'mkv', 'mov']),
          ]))
            ?.path;
    if (path != null) {
      setState(() {
        input = path;
        status = 'Video chun li gayi';
      });
    }
  }

  Future<void> export(bool hd) async {
    final s = double.tryParse(start.text);
    final e = double.tryParse(end.text);
    if (input == null || s == null || e == null || s < 0 || e <= s) {
      setState(() => status = 'Video chunein aur sahi start/end likhein');
      return;
    }

    final String source;
    final String target;
    if (Platform.isAndroid) {
      final uri = await FFmpegKitConfig.selectDocumentForWrite('edited.mp4', 'video/mp4');
      if (uri == null) return;
      source = (await FFmpegKitConfig.getSafParameterForRead(input!))!;
      target = (await FFmpegKitConfig.getSafParameterForWrite(uri))!;
    } else {
      final location = await getSaveLocation(suggestedName: 'edited.mp4');
      if (location == null) return;
      if (location.path == input) {
        setState(() => status = 'Output ka naam alag rakhein');
        return;
      }
      source = input!;
      target = location.path;
    }

    setState(() {
      busy = true;
      status = 'Export ho raha hai...';
    });

    final session = await FFmpegKit.executeWithArguments([
      '-y',
      '-ss', '$s',
      '-i', source,
      '-t', '${e - s}',
      if (hd) ...[
        '-vf', "scale='if(gt(iw,ih),-2,720)':'if(gt(iw,ih),720,-2)'",
        '-c:v', 'libx264',
        '-preset', 'veryfast',
        '-crf', '23',
        '-c:a', 'aac',
      ] else ...[
        '-c', 'copy',
      ],
      target,
    ]);

    final ok = ReturnCode.isSuccess(await session.getReturnCode());
    final log = ok ? '' : (await session.getOutput()) ?? '';
    setState(() {
      busy = false;
      status = ok
          ? 'Export ho gaya'
          : 'Export fail hua:\n${log.substring(log.length > 600 ? log.length - 600 : 0)}';
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Bhargav Video Editor')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          FilledButton(onPressed: busy ? null : pick, child: const Text('Video import karein')),
          for (final (controller, label) in [(start, 'Start (second)'), (end, 'End (second)')])
            TextField(
              controller: controller,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(labelText: label),
            ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: busy ? null : () => export(false),
            child: const Text('Fast trim'),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: busy ? null : () => export(true),
            child: const Text('Trim + 720p export'),
          ),
          const SizedBox(height: 16),
          if (busy) const LinearProgressIndicator(),
          SelectableText(status),
        ],
      ),
    );
  }
}
