// Screen recording. The native side is in platform/android.
import 'dart:io';

import 'package:flutter/services.dart';

class ScreenRecorder {
  static const _channel = MethodChannel('bve/recorder');

  /// Windows has no screen recording yet.
  static bool get supported => Platform.isAndroid;

  /// Asks for permission and starts; false when the user said no.
  static Future<bool> start({required bool microphone}) async =>
      await _channel.invokeMethod<bool>('start', {'microphone': microphone}) ??
      false;

  static Future<void> stop() => _channel.invokeMethod<void>('stop');

  /// Whether a recording is running, and one that finished (stopped here or
  /// from the notification) but was not taken yet.
  static Future<({bool recording, String? file, String? error})> state() async {
    final map = await _channel.invokeMapMethod<String, Object?>('state') ?? {};
    return (
      recording: map['recording'] == true,
      file: map['file'] as String?,
      error: map['error'] as String?,
    );
  }
}
