package com.wenheblue.chat_app

import android.app.Activity
import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.SurfaceTexture
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.media.AudioAttributes
import android.media.MediaMetadataRetriever
import android.media.MediaPlayer
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.text.TextUtils
import android.view.Gravity
import android.view.Surface
import android.view.TextureView
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.SeekBar
import android.widget.TextView
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import javax.net.ssl.HttpsURLConnection

/**
 * 微信风格原生全屏短视频播放器：
 * 1. 远端 HTTPS 视频先经 Java HttpURLConnection（支持应用代理与本地磁盘缓存）下载至本地，彻底规避 Android
 *    Stagefright/MediaHTTPConnection 直连 HTTPS 代理失效或长期黑屏转圈问题；
 * 2. 使用硬件加速 TextureView + MediaPlayer 播放本地文件，依据旋转元数据精准等比适配竖屏/横屏画面，
 *    支持点按暂停/继续、进度条拖拽、静音切换与一键重试。
 */
class VideoPlayerActivity : Activity(), TextureView.SurfaceTextureListener {

    companion object {
        fun cacheFileForUrl(context: Context, url: String): File {
            val dir = File(context.cacheDir, "videos").apply { mkdirs() }
            val ext = if (url.lowercase().contains(".webm")) "webm" else "mp4"
            val md = MessageDigest.getInstance("SHA-256")
            val key = md.digest(url.toByteArray(Charsets.UTF_8))
                .joinToString("") { "%02x".format(it) }
                .take(24)
            return File(dir, "$key.$ext")
        }
    }

    private lateinit var root: FrameLayout
    private lateinit var videoContainer: FrameLayout
    private lateinit var textureView: TextureView
    private lateinit var loadingWrap: LinearLayout
    private lateinit var loadingRing: VideoRingView
    private lateinit var loadingLabel: TextView
    private lateinit var errorWrap: LinearLayout
    private lateinit var errorText: TextView
    private lateinit var centerPlayBadge: TextView
    private lateinit var bottomBar: LinearLayout
    private lateinit var playPauseBtn: TextView
    private lateinit var timeCurView: TextView
    private lateinit var timeTotalView: TextView
    private lateinit var seekBar: SeekBar
    private lateinit var muteBtn: TextView

    private val mainHandler = Handler(Looper.getMainLooper())
    private var mediaPlayer: MediaPlayer? = null
    private var renderSurface: Surface? = null
    private var surfaceReady = false
    private var readyFile: File? = null
    private var prepared = false
    private var seeking = false
    private var muted = false
    private var videoDispW = 0
    private var videoDispH = 0
    private var rawUrl = ""

    @Volatile private var destroyed = false
    @Volatile private var activeConn: HttpURLConnection? = null

    private val tickRunnable = object : Runnable {
        override fun run() {
            if (destroyed) return
            val mp = mediaPlayer
            if (prepared && mp != null && !seeking) {
                try {
                    val pos = mp.currentPosition.coerceAtLeast(0)
                    val dur = mp.duration.coerceAtLeast(1)
                    seekBar.max = dur
                    seekBar.progress = pos.coerceAtMost(dur)
                    timeCurView.text = formatMs(pos)
                    timeTotalView.text = formatMs(dur)
                } catch (_: Exception) {}
            }
            mainHandler.postDelayed(this, 200L)
        }
    }

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density).toInt()

    private fun statusBarPx(): Int {
        val id = resources.getIdentifier("status_bar_height", "dimen", "android")
        return if (id > 0) resources.getDimensionPixelSize(id) else dp(28)
    }

    private fun navBarPx(): Int {
        val id = resources.getIdentifier("navigation_bar_height", "dimen", "android")
        return if (id > 0) resources.getDimensionPixelSize(id) else dp(16)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        window.statusBarColor = Color.BLACK
        window.navigationBarColor = Color.BLACK
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            window.insetsController?.setSystemBarsAppearance(0, android.view.WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS)
        }

        rawUrl = intent.getStringExtra("url")?.trim() ?: ""
        val title = intent.getStringExtra("title")?.trim().takeUnless { it.isNullOrEmpty() } ?: "短视频"

        buildUi(title)
        setContentView(root)

        if (rawUrl.isEmpty()) {
            showError("视频地址为空")
            return
        }
        startLoadOrPlay()
    }

    private fun circleBg(fillColor: Int, strokeColor: Int = Color.TRANSPARENT): GradientDrawable {
        return GradientDrawable().apply {
            shape = GradientDrawable.OVAL
            setColor(fillColor)
            if (strokeColor != Color.TRANSPARENT) {
                setStroke(dp(1), strokeColor)
            }
        }
    }

    private fun buildUi(title: String) {
        root = FrameLayout(this).apply {
            setBackgroundColor(Color.BLACK)
            layoutParams = ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT
            )
        }

        videoContainer = FrameLayout(this).apply {
            setBackgroundColor(Color.BLACK)
            layoutParams = FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT
            )
            setOnClickListener { togglePlayPause() }
            addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> updateVideoBounds() }
        }

        textureView = TextureView(this).apply {
            surfaceTextureListener = this@VideoPlayerActivity
            layoutParams = FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT,
                Gravity.CENTER
            )
        }
        videoContainer.addView(textureView)
        root.addView(videoContainer)

        // 暂停时中央提示播放图标
        centerPlayBadge = TextView(this).apply {
            text = "▶"
            setTextColor(Color.WHITE)
            textSize = 24f
            gravity = Gravity.CENTER
            setPadding(dp(4), 0, 0, 0)
            background = circleBg(0x66000000, 0xCCFFFFFF.toInt())
            visibility = View.GONE
            layoutParams = FrameLayout.LayoutParams(dp(58), dp(58), Gravity.CENTER)
            setOnClickListener { togglePlayPause() }
        }
        root.addView(centerPlayBadge)

        // 微信风格圆形下载加载环
        loadingWrap = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            layoutParams = FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.WRAP_CONTENT,
                FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.CENTER
            )
        }
        loadingRing = VideoRingView(this).apply {
            layoutParams = LinearLayout.LayoutParams(dp(50), dp(50))
        }
        loadingLabel = TextView(this).apply {
            text = "加载视频中…"
            setTextColor(0xCCFFFFFF.toInt())
            textSize = 12.5f
            setPadding(0, dp(10), 0, 0)
        }
        loadingWrap.addView(loadingRing)
        loadingWrap.addView(loadingLabel)
        root.addView(loadingWrap)

        // 错误提示 + 重试按钮
        errorWrap = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            visibility = View.GONE
            setPadding(dp(28), dp(18), dp(28), dp(18))
            layoutParams = FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.WRAP_CONTENT,
                FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.CENTER
            )
        }
        errorText = TextView(this).apply {
            setTextColor(0xFFE5E7EB.toInt())
            textSize = 14.5f
            gravity = Gravity.CENTER
        }
        val retryBtn = TextView(this).apply {
            text = "重新加载"
            setTextColor(Color.WHITE)
            textSize = 14f
            setTypeface(null, Typeface.BOLD)
            setPadding(dp(22), dp(9), dp(22), dp(9))
            background = GradientDrawable().apply {
                setColor(0xFF007AFF.toInt())
                cornerRadius = dp(999).toFloat()
            }
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(14) }
            setOnClickListener { startLoadOrPlay(forceRedownload = true) }
        }
        errorWrap.addView(errorText)
        errorWrap.addView(retryBtn)
        root.addView(errorWrap)

        // 顶部柔和渐变栏
        val topPad = statusBarPx() + dp(8)
        val topBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(14), topPad, dp(14), dp(12))
            background = GradientDrawable(
                GradientDrawable.Orientation.TOP_BOTTOM,
                intArrayOf(0xAA000000.toInt(), 0x00000000)
            )
            layoutParams = FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.TOP
            )
        }
        val closeBtn = TextView(this).apply {
            text = "✕"
            setTextColor(Color.WHITE)
            textSize = 16f
            gravity = Gravity.CENTER
            background = circleBg(0x6622252B)
            layoutParams = LinearLayout.LayoutParams(dp(38), dp(38))
            setOnClickListener { finish() }
        }
        val titleView = TextView(this).apply {
            text = title
            setTextColor(0xEEFFFFFF.toInt())
            textSize = 15f
            setTypeface(null, Typeface.BOLD)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            setPadding(dp(12), 0, dp(12), 0)
            layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
        }
        topBar.addView(closeBtn)
        topBar.addView(titleView)
        root.addView(topBar)

        // 底部微信风格播放控制栏
        val botPad = navBarPx() + dp(14)
        bottomBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(14), dp(18), dp(14), botPad)
            background = GradientDrawable(
                GradientDrawable.Orientation.BOTTOM_TOP,
                intArrayOf(0xCC000000.toInt(), 0x00000000)
            )
            layoutParams = FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.BOTTOM
            )
        }
        playPauseBtn = TextView(this).apply {
            text = "❚❚"
            setTextColor(Color.WHITE)
            textSize = 13.5f
            gravity = Gravity.CENTER
            background = circleBg(0x44FFFFFF)
            layoutParams = LinearLayout.LayoutParams(dp(34), dp(34))
            setOnClickListener { togglePlayPause() }
        }
        timeCurView = TextView(this).apply {
            text = "0:00"
            setTextColor(Color.WHITE)
            textSize = 12f
            setPadding(dp(10), 0, dp(6), 0)
        }
        seekBar = SeekBar(this).apply {
            max = 1000
            progress = 0
            layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
            setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
                override fun onProgressChanged(sb: SeekBar?, progress: Int, fromUser: Boolean) {
                    if (fromUser) timeCurView.text = formatMs(progress)
                }

                override fun onStartTrackingTouch(sb: SeekBar?) {
                    seeking = true
                }

                override fun onStopTrackingTouch(sb: SeekBar?) {
                    seeking = false
                    try {
                        mediaPlayer?.seekTo(sb?.progress ?: 0)
                    } catch (_: Exception) {}
                }
            })
        }
        timeTotalView = TextView(this).apply {
            text = "0:00"
            setTextColor(0xCCFFFFFF.toInt())
            textSize = 12f
            setPadding(dp(6), 0, dp(10), 0)
        }
        muteBtn = TextView(this).apply {
            text = "🔊"
            setTextColor(Color.WHITE)
            textSize = 14f
            gravity = Gravity.CENTER
            background = circleBg(0x33FFFFFF)
            layoutParams = LinearLayout.LayoutParams(dp(34), dp(34))
            setOnClickListener { toggleMute() }
        }
        bottomBar.addView(playPauseBtn)
        bottomBar.addView(timeCurView)
        bottomBar.addView(seekBar)
        bottomBar.addView(timeTotalView)
        bottomBar.addView(muteBtn)
        root.addView(bottomBar)
    }

    private fun startLoadOrPlay(forceRedownload: Boolean = false) {
        errorWrap.visibility = View.GONE
        centerPlayBadge.visibility = View.GONE
        loadingWrap.visibility = View.VISIBLE
        loadingRing.setProgress(0.08f)
        loadingLabel.text = "加载视频中…"

        if (!rawUrl.startsWith("http://", ignoreCase = true) && !rawUrl.startsWith("https://", ignoreCase = true)) {
            val local = File(rawUrl)
            if (!local.isFile || local.length() <= 0L) {
                showError("本地视频文件不存在")
                return
            }
            onLocalVideoReady(local)
            return
        }

        val cached = cacheFileForUrl(this, rawUrl)
        if (!forceRedownload && cached.isFile && cached.length() > 1024L) {
            onLocalVideoReady(cached)
            return
        }

        Thread({
            var conn: HttpURLConnection? = null
            val part = File(cached.parentFile, "${cached.name}.part")
            try {
                val creds = UnreadJob.readCreds(this)
                val proxy = try { UnreadJob.parseProxy(creds.proxy) } catch (_: Exception) { java.net.Proxy.NO_PROXY }
                val urlObj = URL(rawUrl)
                conn = (urlObj.openConnection(proxy) as HttpURLConnection).apply {
                    instanceFollowRedirects = true
                    connectTimeout = 15000
                    readTimeout = 25000
                    setRequestProperty("User-Agent", "WenHeChat-Android")
                    if (creds.token.isNotBlank() && creds.baseUrl.isNotBlank() && rawUrl.startsWith(creds.baseUrl)) {
                        setRequestProperty("Authorization", creds.token)
                    }
                }
                activeConn = conn
                val code = conn.responseCode
                if (code !in 200..299) {
                    throw IllegalStateException("视频下载失败（HTTP $code）")
                }
                val total = conn.contentLengthLong
                if (total > 35L * 1024L * 1024L) {
                    throw IllegalStateException("视频体积超出播放缓存限制")
                }
                var downloaded = 0L
                var lastUiMs = 0L
                conn.inputStream.use { input ->
                    FileOutputStream(part).use { out ->
                        val buf = ByteArray(32 * 1024)
                        while (!destroyed) {
                            val n = input.read(buf)
                            if (n < 0) break
                            out.write(buf, 0, n)
                            downloaded += n
                            val now = System.currentTimeMillis()
                            if (total > 0L && (now - lastUiMs >= 60L || downloaded >= total)) {
                                lastUiMs = now
                                val ratio = (downloaded.toFloat() / total.toFloat()).coerceIn(0.08f, 0.99f)
                                val pct = (ratio * 100f).toInt()
                                mainHandler.post {
                                    if (!destroyed) {
                                        loadingRing.setProgress(ratio)
                                        loadingLabel.text = "加载视频 $pct%"
                                    }
                                }
                            }
                        }
                    }
                }
                if (destroyed) {
                    part.delete()
                    return@Thread
                }
                if (downloaded <= 512L) {
                    part.delete()
                    throw IllegalStateException("视频文件内容为空")
                }
                if (cached.exists()) cached.delete()
                if (!part.renameTo(cached)) {
                    part.copyTo(cached, overwrite = true)
                    part.delete()
                }
                mainHandler.post {
                    if (!destroyed) onLocalVideoReady(cached)
                }
            } catch (ex: Exception) {
                try { part.delete() } catch (_: Exception) {}
                if (!destroyed) {
                    val msg = ex.message?.takeIf { it.isNotBlank() } ?: "视频加载失败，请检查网络后重试"
                    mainHandler.post { showError(msg) }
                }
            } finally {
                if (activeConn === conn) activeConn = null
                try { conn?.disconnect() } catch (_: Exception) {}
            }
        }, "wenhe-video-dl").start()
    }

    private fun onLocalVideoReady(file: File) {
        readyFile = file
        // 先异步读取精确旋转后分辨率，确保竖屏/横屏视频绝不拉伸变形
        Thread({
            var w = 0
            var h = 0
            val retriever = MediaMetadataRetriever()
            try {
                retriever.setDataSource(file.absolutePath)
                val rawW = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toIntOrNull() ?: 0
                val rawH = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull() ?: 0
                val rot = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull() ?: 0
                w = if (rot == 90 || rot == 270) rawH else rawW
                h = if (rot == 90 || rot == 270) rawW else rawH
            } catch (_: Exception) {
            } finally {
                try { retriever.release() } catch (_: Exception) {}
            }
            mainHandler.post {
                if (destroyed) return@post
                if (w > 0 && h > 0) {
                    videoDispW = w
                    videoDispH = h
                    updateVideoBounds()
                }
                maybeStartPlayer()
            }
        }, "wenhe-video-meta").start()
    }

    private fun maybeStartPlayer() {
        val file = readyFile ?: return
        if (!surfaceReady || renderSurface == null || destroyed) return
        releasePlayer()
        prepared = false
        try {
            val mp = MediaPlayer().apply {
                setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                        .build()
                )
                setSurface(renderSurface)
                setDataSource(file.absolutePath)
                isLooping = true
                setOnVideoSizeChangedListener { _, width, height ->
                    if (videoDispW <= 0 || videoDispH <= 0) {
                        videoDispW = width
                        videoDispH = height
                    }
                    updateVideoBounds()
                }
                setOnPreparedListener { player ->
                    if (destroyed) return@setOnPreparedListener
                    prepared = true
                    loadingWrap.visibility = View.GONE
                    errorWrap.visibility = View.GONE
                    centerPlayBadge.visibility = View.GONE
                    if (videoDispW <= 0 || videoDispH <= 0) {
                        videoDispW = player.videoWidth
                        videoDispH = player.videoHeight
                    }
                    updateVideoBounds()
                    val vol = if (muted) 0f else 1f
                    player.setVolume(vol, vol)
                    val dur = player.duration.coerceAtLeast(0)
                    seekBar.max = dur.coerceAtLeast(1)
                    timeTotalView.text = formatMs(dur)
                    player.start()
                    playPauseBtn.text = "❚❚"
                    mainHandler.removeCallbacks(tickRunnable)
                    mainHandler.post(tickRunnable)
                }
                setOnErrorListener { _, what, extra ->
                    if (!destroyed) {
                        showError("视频解码失败（$what/$extra），点击重试")
                    }
                    true
                }
                prepareAsync()
            }
            mediaPlayer = mp
        } catch (ex: Exception) {
            showError("无法播放视频：${ex.message ?: "请重试"}")
        }
    }

    private fun updateVideoBounds() {
        val cw = videoContainer.width
        val ch = videoContainer.height
        if (cw <= 0 || ch <= 0 || videoDispW <= 0 || videoDispH <= 0) return
        val scale = minOf(cw.toFloat() / videoDispW.toFloat(), ch.toFloat() / videoDispH.toFloat())
        val targetW = (videoDispW * scale).toInt().coerceAtLeast(1)
        val targetH = (videoDispH * scale).toInt().coerceAtLeast(1)
        val lp = textureView.layoutParams as? FrameLayout.LayoutParams ?: return
        if (lp.width != targetW || lp.height != targetH) {
            lp.width = targetW
            lp.height = targetH
            lp.gravity = Gravity.CENTER
            textureView.layoutParams = lp
        }
    }

    private fun togglePlayPause() {
        val mp = mediaPlayer ?: return
        if (!prepared) return
        try {
            if (mp.isPlaying) {
                mp.pause()
                playPauseBtn.text = "▶"
                centerPlayBadge.visibility = View.VISIBLE
            } else {
                mp.start()
                playPauseBtn.text = "❚❚"
                centerPlayBadge.visibility = View.GONE
            }
        } catch (_: Exception) {}
    }

    private fun toggleMute() {
        muted = !muted
        muteBtn.text = if (muted) "🔇" else "🔊"
        val vol = if (muted) 0f else 1f
        try {
            mediaPlayer?.setVolume(vol, vol)
        } catch (_: Exception) {}
    }

    private fun showError(msg: String) {
        loadingWrap.visibility = View.GONE
        centerPlayBadge.visibility = View.GONE
        errorText.text = msg
        errorWrap.visibility = View.VISIBLE
    }

    private fun formatMs(ms: Int): String {
        val totalSec = (ms / 1000).coerceAtLeast(0)
        val m = totalSec / 60
        val s = totalSec % 60
        return "$m:${s.toString().padLeft(2, '0')}"
    }

    private fun String.padLeft(len: Int, ch: Char): String = padStart(len, ch)

    override fun onSurfaceTextureAvailable(surface: SurfaceTexture, width: Int, height: Int) {
        surfaceReady = true
        renderSurface?.release()
        renderSurface = Surface(surface)
        maybeStartPlayer()
    }

    override fun onSurfaceTextureSizeChanged(surface: SurfaceTexture, width: Int, height: Int) {
        updateVideoBounds()
    }

    override fun onSurfaceTextureDestroyed(surface: SurfaceTexture): Boolean {
        surfaceReady = false
        releasePlayer()
        renderSurface?.release()
        renderSurface = null
        return true
    }

    override fun onSurfaceTextureUpdated(surface: SurfaceTexture) {}

    private fun releasePlayer() {
        mainHandler.removeCallbacks(tickRunnable)
        prepared = false
        try { mediaPlayer?.stop() } catch (_: Exception) {}
        try { mediaPlayer?.release() } catch (_: Exception) {}
        mediaPlayer = null
    }

    override fun onPause() {
        super.onPause()
        try {
            if (prepared && mediaPlayer?.isPlaying == true) {
                mediaPlayer?.pause()
                playPauseBtn.text = "▶"
                centerPlayBadge.visibility = View.VISIBLE
            }
        } catch (_: Exception) {}
    }

    override fun onDestroy() {
        destroyed = true
        try { activeConn?.disconnect() } catch (_: Exception) {}
        releasePlayer()
        renderSurface?.release()
        renderSurface = null
        super.onDestroy()
    }

    private class VideoRingView(context: Context) : View(context) {
        private var progress = 0.08f
        private val density = context.resources.displayMetrics.density
        private val trackPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = 0x55FFFFFF
            style = Paint.Style.STROKE
            strokeWidth = 3.2f * density
        }
        private val arcPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE
            style = Paint.Style.STROKE
            strokeWidth = 3.2f * density
            strokeCap = Paint.Cap.ROUND
        }
        private val oval = RectF()

        fun setProgress(value: Float) {
            progress = value.coerceIn(0.06f, 1f)
            invalidate()
        }

        override fun onDraw(canvas: Canvas) {
            super.onDraw(canvas)
            val pad = 3.2f * density
            oval.set(pad, pad, width - pad, height - pad)
            canvas.drawOval(oval, trackPaint)
            canvas.drawArc(oval, -90f, 360f * progress, false, arcPaint)
        }
    }
}
