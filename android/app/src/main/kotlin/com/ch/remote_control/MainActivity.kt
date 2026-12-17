package com.ch.remote_control

import android.content.Intent
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.os.Bundle
import android.view.WindowManager
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.Executors

class MainActivity : FlutterFragmentActivity() {
    private val channelName = "com.ch.remote_control/install"
    private val audioChannelName = "com.ch.remote_control/audio"

    private var audioTrack: AudioTrack? = null
    private val audioQueue = ArrayBlockingQueue<ByteArray>(24)
    private val audioExecutor = Executors.newSingleThreadExecutor()
    @Volatile private var audioRunning = false
    @Volatile private var writtenBytes = 0L
    @Volatile private var writeErrors = 0
    @Volatile private var lastWriteRet = 0

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    }

    @Volatile private var writerStarted = false

    private fun ensureWriter() {
        if (writerStarted) return
        writerStarted = true
        audioExecutor.execute {
            while (true) {
                val chunk = try {
                    audioQueue.take()
                } catch (e: InterruptedException) {
                    break
                }
                val track = audioTrack
                if (!audioRunning || track == null) continue
                try {
                    val ret = track.write(chunk, 0, chunk.size, AudioTrack.WRITE_BLOCKING)
                    lastWriteRet = ret
                    if (ret > 0) writtenBytes += ret else writeErrors++
                } catch (e: Exception) {
                    writeErrors++
                }
            }
        }
    }

    private fun startAudio(sampleRate: Int) {
        stopAudio()
        ensureWriter()
        val minBuf = AudioTrack.getMinBufferSize(
            sampleRate,
            AudioFormat.CHANNEL_OUT_STEREO,
            AudioFormat.ENCODING_PCM_16BIT
        )
        val track = AudioTrack.Builder()
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                    .build()
            )
            .setAudioFormat(
                AudioFormat.Builder()
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setSampleRate(sampleRate)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_STEREO)
                    .build()
            )
            .setBufferSizeInBytes(((maxOf(minBuf * 2, sampleRate / 2) + 3) / 4) * 4)
            .setTransferMode(AudioTrack.MODE_STREAM)
            .build()
        audioTrack = track
        audioRunning = true
        track.setVolume(1.0f)
        track.play()
    }

    private fun stopAudio() {
        audioRunning = false
        audioQueue.clear()
        try {
            audioTrack?.pause()
            audioTrack?.flush()
            audioTrack?.stop()
            audioTrack?.release()
        } catch (e: Exception) {
        }
        audioTrack = null
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                if (call.method == "installApk") {
                    val path = call.argument<String>("path")
                    if (path.isNullOrEmpty()) {
                        result.error("bad_args", "missing apk path", null)
                        return@setMethodCallHandler
                    }
                    try {
                        val uri = FileProvider.getUriForFile(
                            this, "$packageName.fileprovider", File(path)
                        )
                        val intent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(uri, "application/vnd.android.package-archive")
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("install_failed", e.message, null)
                    }
                } else {
                    result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, audioChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> {
                        val rate = call.argument<Int>("sampleRate") ?: 44100
                        try {
                            startAudio(rate)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("audio_start_failed", e.message, null)
                        }
                    }
                    "write" -> {
                        val raw = call.argument<ByteArray>("bytes")
                        if (raw != null && audioRunning) {
                            // 模拟器原始电平偏低（峰值约 16%），放大 3 倍并限幅
                            val bytes = ByteArray(raw.size)
                            var i = 0
                            while (i + 1 < raw.size) {
                                var v = (raw[i].toInt() and 0xff) or (raw[i + 1].toInt() shl 8)
                                if (v > 32767) v -= 65536
                                v = (v * 3).coerceIn(-32768, 32767)
                                bytes[i] = (v and 0xff).toByte()
                                bytes[i + 1] = ((v shr 8) and 0xff).toByte()
                                i += 2
                            }
                            // 队列满丢最旧的，贴回实时不积延迟
                            while (!audioQueue.offer(bytes)) {
                                audioQueue.poll()
                            }
                        }
                        result.success(audioQueue.size)
                    }
                    "stats" -> {
                        val t = audioTrack
                        result.success(
                            "state=${t?.state} play=${t?.playState} head=${t?.playbackHeadPosition} " +
                            "written=$writtenBytes ret=$lastWriteRet err=$writeErrors queue=${audioQueue.size} running=$audioRunning"
                        )
                    }
                    "testTone" -> {
                        try {
                            if (!audioRunning) startAudio(44100)
                            val rate = 44100
                            val buf = ByteArray(rate * 4)
                            for (i in 0 until rate) {
                                val v = (kotlin.math.sin(2 * Math.PI * 440 * i / rate) * 16000).toInt()
                                buf[i * 4] = (v and 0xff).toByte()
                                buf[i * 4 + 1] = ((v shr 8) and 0xff).toByte()
                                buf[i * 4 + 2] = (v and 0xff).toByte()
                                buf[i * 4 + 3] = ((v shr 8) and 0xff).toByte()
                            }
                            audioQueue.clear()
                            audioQueue.offer(buf)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("tone_failed", e.message, null)
                        }
                    }
                    "stop" -> {
                        stopAudio()
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onDestroy() {
        stopAudio()
        audioExecutor.shutdownNow()
        super.onDestroy()
    }
}
