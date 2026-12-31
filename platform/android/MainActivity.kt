// Copied into the generated Android project by .github/workflows/build.yml.
package com.example.bhargav_video_editor

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.media.projection.MediaProjectionManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

private const val PERMISSIONS = 7001
private const val CONSENT = 7002

/** Answers lib/recorder.dart. */
class MainActivity : FlutterActivity() {
    private var waiting: MethodChannel.Result? = null
    private var withMic = true

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "bve/recorder")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> start(call.argument<Boolean>("microphone") ?: true, result)
                    "stop" -> {
                        ScreenRecordService.stopNow()
                        result.success(null)
                    }
                    "state" -> result.success(
                        mapOf(
                            "recording" to ScreenRecordService.recording,
                            "file" to ScreenRecordService.takeFinished(),
                            "error" to ScreenRecordService.takeError(),
                        ),
                    )
                    else -> result.notImplemented()
                }
            }
    }

    private fun start(microphone: Boolean, result: MethodChannel.Result) {
        if (ScreenRecordService.recording || waiting != null) {
            result.error("busy", "A recording is already running", null)
            return
        }
        waiting = result
        withMic = microphone
        val wanted = mutableListOf<String>()
        if (microphone) wanted += Manifest.permission.RECORD_AUDIO
        // The notification is where the recording is stopped from other apps.
        if (Build.VERSION.SDK_INT >= 33) wanted += Manifest.permission.POST_NOTIFICATIONS
        val missing = wanted.filter { checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }
        if (missing.isEmpty()) askConsent() else requestPermissions(missing.toTypedArray(), PERMISSIONS)
    }

    // Android's own question; a recording never starts without it.
    private fun askConsent() {
        val manager = getSystemService(MediaProjectionManager::class.java)
        startActivityForResult(manager.createScreenCaptureIntent(), CONSENT)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != PERMISSIONS) return
        if (withMic && checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            reply { error("permission", "Allow the microphone to record your voice", null) }
        } else {
            askConsent()
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != CONSENT) return
        if (resultCode != Activity.RESULT_OK || data == null) {
            reply { success(false) }
            return
        }
        val service = Intent(this, ScreenRecordService::class.java)
            .putExtra("code", resultCode)
            .putExtra("data", data)
            .putExtra("mic", withMic)
        if (Build.VERSION.SDK_INT >= 26) startForegroundService(service) else startService(service)
        reply { success(true) }
    }

    private fun reply(answer: MethodChannel.Result.() -> Unit) {
        waiting?.answer()
        waiting = null
    }
}
