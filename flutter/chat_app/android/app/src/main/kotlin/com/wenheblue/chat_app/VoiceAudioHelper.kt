package com.wenheblue.chat_app

import android.content.Context
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.os.Build
import android.os.Handler
import android.os.Looper
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.URL
import java.security.MessageDigest
import java.util.concurrent.Executors

/**
 * 原生语音录制与播放助手：
 * - 录制输出通用 AAC/M4A（MPEG_4 + AAC，Android/iOS/Windows Edge 全端兼容）
 * - 播放自动走应用代理下载至本地磁盘缓存，复用秒播且不受代理阻断
 */
class VoiceAudioHelper(
    private val context: Context,
    private val onPlaybackEvent: (Map<String, Any?>) -> Unit,
) {
    private val io = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    private var recorder: MediaRecorder? = null
    private var recordingFile: File? = null
    private var recordingStartedAt: Long = 0L

    private var player: MediaPlayer? = null
    private var playingId: String = ""
    private var playSeq: Int = 0

    @Synchronized
    fun startRecording(): Map<String, Any?> {
        stopPlayback()
        cancelRecordingQuietly()
        val dir = File(context.cacheDir, "voice_rec").apply { mkdirs() }
        val outFile = File(dir, "voice_${System.currentTimeMillis()}.m4a")
        val mr = if (Build.VERSION.SDK_INT >= 31) {
            MediaRecorder(context)
        } else {
            @Suppress("DEPRECATION")
            MediaRecorder()
        }
        try {
            mr.setAudioSource(MediaRecorder.AudioSource.MIC)
            mr.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
            mr.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
            mr.setAudioEncodingBitRate(64000)
            mr.setAudioSamplingRate(44100)
            mr.setMaxDuration(60_000)
            mr.setOutputFile(outFile.absolutePath)
            mr.prepare()
            mr.start()
            recorder = mr
            recordingFile = outFile
            recordingStartedAt = System.currentTimeMillis()
            return mapOf("started" to true, "path" to outFile.absolutePath)
        } catch (ex: Exception) {
            try { mr.release() } catch (_: Exception) {}
            try { outFile.delete() } catch (_: Exception) {}
            throw ex
        }
    }

    @Synchronized
    fun currentAmplitude(): Double {
        val mr = recorder ?: return 0.0
        return try {
            val raw = mr.maxAmplitude.coerceIn(0, 32767)
            (raw.toDouble() / 16000.0).coerceIn(0.0, 1.0)
        } catch (_: Exception) {
            0.0
        }
    }

    @Synchronized
    fun stopRecording(cancel: Boolean): Map<String, Any?> {
        val mr = recorder
        val file = recordingFile
        val started = recordingStartedAt
        recorder = null
        recordingFile = null
        recordingStartedAt = 0L

        if (mr == null || file == null) {
            return mapOf("cancelled" to true)
        }
        val elapsedMs = (System.currentTimeMillis() - started).coerceAtLeast(0L)
        var stoppedOk = false
        try {
            mr.stop()
            stoppedOk = true
        } catch (_: Exception) {
        } finally {
            try { mr.release() } catch (_: Exception) {}
        }

        if (cancel || !stoppedOk || elapsedMs < 700L || !file.isFile || file.length() < 256L) {
            try { file.delete() } catch (_: Exception) {}
            return mapOf(
                "cancelled" to true,
                "tooShort" to (!cancel && elapsedMs < 700L),
                "durationMs" to elapsedMs,
            )
        }
        val durationSec = ((elapsedMs + 499L) / 1000L).toInt().coerceIn(1, 60)
        return mapOf(
            "cancelled" to false,
            "path" to file.absolutePath,
            "durationSec" to durationSec,
            "durationMs" to elapsedMs,
            "sizeBytes" to file.length(),
        )
    }

    private fun cancelRecordingQuietly() {
        val mr = recorder
        val file = recordingFile
        recorder = null
        recordingFile = null
        recordingStartedAt = 0L
        if (mr != null) {
            try { mr.stop() } catch (_: Exception) {}
            try { mr.release() } catch (_: Exception) {}
        }
        if (file != null) {
            try { file.delete() } catch (_: Exception) {}
        }
    }

    @Synchronized
    fun stopPlayback() {
        playSeq++
        val prevId = playingId
        playingId = ""
        val mp = player
        player = null
        if (mp != null) {
            try { if (mp.isPlaying) mp.stop() } catch (_: Exception) {}
            try { mp.release() } catch (_: Exception) {}
        }
        if (prevId.isNotEmpty()) {
            emit(mapOf("id" to prevId, "playing" to false))
        }
    }

    fun playVoice(url: String, id: String) {
        val trimmed = url.trim()
        if (trimmed.isEmpty()) return
        val seq: Int
        synchronized(this) {
            if (playingId == id && player != null) {
                stopPlayback()
                return
            }
            stopPlayback()
            playingId = id
            seq = ++playSeq
        }
        emit(mapOf("id" to id, "playing" to true, "loading" to true))
        io.execute {
            try {
                val localFile = resolveAudioFile(trimmed)
                synchronized(this) {
                    if (seq != playSeq) return@execute
                }
                main.post { startMediaPlayer(localFile, id, seq) }
            } catch (ex: Exception) {
                synchronized(this) {
                    if (seq != playSeq) return@execute
                    playingId = ""
                }
                emit(mapOf("id" to id, "playing" to false, "error" to (ex.message ?: "语音播放失败")))
            }
        }
    }

    private fun startMediaPlayer(file: File, id: String, seq: Int) {
        synchronized(this) {
            if (seq != playSeq) return
        }
        val mp = MediaPlayer()
        try {
            mp.setAudioAttributes(
                AudioAttributes.Builder()
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .build()
            )
            mp.setDataSource(file.absolutePath)
            mp.setOnPreparedListener { ready ->
                synchronized(this) {
                    if (seq != playSeq) {
                        try { ready.release() } catch (_: Exception) {}
                        return@setOnPreparedListener
                    }
                }
                ready.start()
                emit(mapOf("id" to id, "playing" to true, "loading" to false))
            }
            mp.setOnCompletionListener {
                synchronized(this) {
                    if (seq == playSeq) {
                        playingId = ""
                        player = null
                    }
                }
                try { it.release() } catch (_: Exception) {}
                emit(mapOf("id" to id, "playing" to false))
            }
            mp.setOnErrorListener { failed, _, _ ->
                synchronized(this) {
                    if (seq == playSeq) {
                        playingId = ""
                        player = null
                    }
                }
                try { failed.release() } catch (_: Exception) {}
                emit(mapOf("id" to id, "playing" to false, "error" to "语音解码失败"))
                true
            }
            synchronized(this) {
                if (seq != playSeq) {
                    try { mp.release() } catch (_: Exception) {}
                    return
                }
                player = mp
            }
            mp.prepareAsync()
        } catch (ex: Exception) {
            try { mp.release() } catch (_: Exception) {}
            synchronized(this) {
                if (seq == playSeq) {
                    playingId = ""
                    player = null
                }
            }
            emit(mapOf("id" to id, "playing" to false, "error" to (ex.message ?: "无法播放语音")))
        }
    }

    private fun resolveAudioFile(source: String): File {
        if (!source.startsWith("http://", ignoreCase = true) &&
            !source.startsWith("https://", ignoreCase = true)
        ) {
            val local = File(source)
            if (!local.isFile || local.length() <= 0L) throw IllegalStateException("本地语音文件不存在")
            return local
        }
        val dir = File(context.cacheDir, "voice_cache").apply { mkdirs() }
        val ext = when {
            source.contains(".webm", ignoreCase = true) -> "webm"
            source.contains(".ogg", ignoreCase = true) -> "ogg"
            source.contains(".mp3", ignoreCase = true) -> "mp3"
            source.contains(".wav", ignoreCase = true) -> "wav"
            source.contains(".amr", ignoreCase = true) -> "amr"
            else -> "m4a"
        }
        val key = sha256Short(source)
        val cached = File(dir, "$key.$ext")
        if (cached.isFile && cached.length() > 128L) return cached

        val tmp = File(dir, "$key.$ext.part")
        val creds = UnreadJob.readCreds(context)
        val proxy = parseProxy(creds.proxy)
        val conn = (if (proxy != null) URL(source).openConnection(proxy) else URL(source).openConnection()) as HttpURLConnection
        conn.connectTimeout = 15_000
        conn.readTimeout = 30_000
        conn.instanceFollowRedirects = true
        if (creds.token.isNotBlank() && creds.baseUrl.isNotBlank() && source.startsWith(creds.baseUrl)) {
            conn.setRequestProperty("Authorization", creds.token)
        }
        try {
            val code = conn.responseCode
            if (code !in 200..299) throw IllegalStateException("语音下载失败（HTTP $code）")
            conn.inputStream.use { input ->
                FileOutputStream(tmp).use { output ->
                    val buf = ByteArray(16384)
                    while (true) {
                        val n = input.read(buf)
                        if (n < 0) break
                        output.write(buf, 0, n)
                    }
                }
            }
            if (tmp.length() < 64L) {
                tmp.delete()
                throw IllegalStateException("语音文件损坏")
            }
            if (cached.exists()) cached.delete()
            if (!tmp.renameTo(cached)) {
                tmp.copyTo(cached, overwrite = true)
                tmp.delete()
            }
            return cached
        } finally {
            conn.disconnect()
        }
    }

    private fun parseProxy(raw: String): Proxy? {
        val parts = raw.trim().split(":")
        if (parts.size != 2) return null
        val port = parts[1].toIntOrNull() ?: return null
        if (parts[0].isBlank() || port <= 0 || port > 65535) return null
        return Proxy(Proxy.Type.HTTP, InetSocketAddress(parts[0], port))
    }

    private fun sha256Short(input: String): String {
        val md = MessageDigest.getInstance("SHA-256")
        return md.digest(input.toByteArray(Charsets.UTF_8)).joinToString("") { "%02x".format(it) }.take(24)
    }

    private fun emit(payload: Map<String, Any?>) {
        main.post { onPlaybackEvent(payload) }
    }

    fun release() {
        cancelRecordingQuietly()
        stopPlayback()
        io.shutdownNow()
    }
}
