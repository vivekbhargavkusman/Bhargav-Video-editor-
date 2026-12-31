// Copied into the generated Android project by .github/workflows/build.yml.
package com.example.bhargav_video_editor

import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.MediaRecorder
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.util.DisplayMetrics
import android.view.Display
import java.io.File

private const val STOP = "bve.stop"

/** Records the screen (and microphone) while a notification says so. */
class ScreenRecordService : Service() {
    companion object {
        private var running: ScreenRecordService? = null
        private var finished: String? = null
        private var failure: String? = null

        val recording get() = running != null
        fun takeFinished() = finished.also { finished = null }
        fun takeError() = failure.also { failure = null }
        fun stopNow() {
            running?.finish()
        }
    }

    private var projection: MediaProjection? = null
    private var recorder: MediaRecorder? = null
    private var display: VirtualDisplay? = null
    private var file: File? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == STOP) {
            finish()
            return START_NOT_STICKY
        }
        if (intent == null || running != null) return START_NOT_STICKY
        val microphone = intent.getBooleanExtra("mic", true)
        running = this
        try {
            showNotification(microphone)
            record(intent, microphone)
        } catch (error: Exception) {
            failure = "The screen could not be recorded: ${error.message}"
            file?.delete()
            release()
            stopSelf()
        }
        return START_NOT_STICKY
    }

    private fun showNotification(microphone: Boolean) {
        val builder = if (Build.VERSION.SDK_INT >= 26) {
            getSystemService(NotificationManager::class.java).createNotificationChannel(
                NotificationChannel("rec", "Screen recording", NotificationManager.IMPORTANCE_LOW),
            )
            Notification.Builder(this, "rec")
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        val stop = PendingIntent.getService(
            this, 0, Intent(this, ScreenRecordService::class.java).setAction(STOP),
            PendingIntent.FLAG_IMMUTABLE,
        )
        val notification = builder
            .setSmallIcon(android.R.drawable.ic_menu_camera)
            .setContentTitle("Recording the screen")
            .setContentText("Tap Stop when you are done")
            .setOngoing(true)
            .addAction(Notification.Action.Builder(null, "Stop", stop).build())
            .build()
        if (Build.VERSION.SDK_INT >= 29) {
            var type = ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
            if (microphone && Build.VERSION.SDK_INT >= 30) {
                type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
            }
            startForeground(1, notification, type)
        } else {
            startForeground(1, notification)
        }
    }

    private fun record(intent: Intent, microphone: Boolean) {
        @Suppress("DEPRECATION")
        val data = intent.getParcelableExtra<Intent>("data")!!
        val manager = getSystemService(MediaProjectionManager::class.java)
        val projection = manager.getMediaProjection(intent.getIntExtra("code", Activity.RESULT_CANCELED), data)!!
        this.projection = projection
        // Required before sharing starts; also told when the system stops it.
        projection.registerCallback(
            object : MediaProjection.Callback() {
                override fun onStop() = finish()
            },
            Handler(Looper.getMainLooper()),
        )

        // The whole screen, at most 1920 on the long side, in even numbers.
        val metrics = DisplayMetrics()
        @Suppress("DEPRECATION")
        getSystemService(DisplayManager::class.java).getDisplay(Display.DEFAULT_DISPLAY).getRealMetrics(metrics)
        val scale = minOf(1f, 1920f / maxOf(metrics.widthPixels, metrics.heightPixels))
        val width = (metrics.widthPixels * scale).toInt() / 2 * 2
        val height = (metrics.heightPixels * scale).toInt() / 2 * 2

        val folder = File(filesDir, "recordings").apply { mkdirs() }
        val output = File(folder, "screen_${System.currentTimeMillis()}.mp4")
        file = output
        @Suppress("DEPRECATION")
        val recorder = if (Build.VERSION.SDK_INT >= 31) MediaRecorder(this) else MediaRecorder()
        this.recorder = recorder
        if (microphone) recorder.setAudioSource(MediaRecorder.AudioSource.MIC)
        recorder.setVideoSource(MediaRecorder.VideoSource.SURFACE)
        recorder.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
        recorder.setOutputFile(output.path)
        recorder.setVideoEncoder(MediaRecorder.VideoEncoder.H264)
        recorder.setVideoSize(width, height)
        recorder.setVideoFrameRate(30)
        recorder.setVideoEncodingBitRate(8_000_000)
        if (microphone) {
            recorder.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
            recorder.setAudioSamplingRate(48000)
            recorder.setAudioEncodingBitRate(128_000)
        }
        recorder.prepare()
        display = projection.createVirtualDisplay(
            "bve", width, height, metrics.densityDpi,
            DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR, recorder.surface, null, null,
        )
        recorder.start()
    }

    private fun finish() {
        if (running !== this) return
        val output = file
        val kept = try {
            recorder?.stop()
            recorder != null
        } catch (error: RuntimeException) {
            false // stopped before there was a single picture
        }
        release()
        if (kept && output != null) finished = output.path else output?.delete()
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    private fun release() {
        running = null
        file = null
        display?.release()
        display = null
        recorder?.release()
        recorder = null
        projection?.stop()
        projection = null
    }

    override fun onDestroy() {
        finish()
        super.onDestroy()
    }
}
