package com.wenheblue.chat_app

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ImageFormat
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.SurfaceTexture
import android.graphics.drawable.GradientDrawable
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CameraMetadata
import android.hardware.camera2.CaptureRequest
import android.media.ExifInterface
import android.media.ImageReader
import android.media.MediaRecorder
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.util.Size
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.Surface
import android.view.TextureView
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import android.widget.VideoView
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.Semaphore
import java.util.concurrent.TimeUnit
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/**
 * 微信风格一体化拍摄页：
 * - 单点快门（< 260ms）：即时拍摄高清照片，支持在预览页勾选「原图」直发
 * - 长按快门（>= 260ms）：绿色环形进度条顺时针走动录制最长 15 秒短视频，松手即止并循环预览
 * - 支持前后摄像头切换与自动方向修正；纯 Android Camera2 + MediaRecorder，零外部依赖
 */
class CameraCaptureActivity : Activity() {

    companion object {
        private const val REQ_PERMS = 9101
        private const val HOLD_THRESHOLD_MS = 260L
        private const val MIN_VIDEO_MS = 800L
        private const val MAX_VIDEO_MS = 15_000L
    }

    private lateinit var root: FrameLayout
    private lateinit var textureView: TextureView
    private lateinit var topBar: FrameLayout
    private lateinit var recBadge: TextView
    private lateinit var flipBtn: TextView
    private lateinit var captureDock: LinearLayout
    private lateinit var hintText: TextView
    private lateinit var shutterView: WeChatShutterView

    private lateinit var reviewOverlay: FrameLayout
    private lateinit var reviewImage: ImageView
    private lateinit var reviewVideo: VideoView
    private lateinit var reviewMeta: TextView
    private lateinit var origToggleBtn: TextView
    private lateinit var sendBtn: TextView

    private val uiHandler = Handler(Looper.getMainLooper())
    private var bgThread: HandlerThread? = null
    private var bgHandler: Handler? = null
    private val cameraLock = Semaphore(1)

    private var cameraDevice: CameraDevice? = null
    private var captureSession: CameraCaptureSession? = null
    private var imageReader: ImageReader? = null
    private var mediaRecorder: MediaRecorder? = null

    private var lensFacing: Int = CameraCharacteristics.LENS_FACING_BACK
    private var currentCameraId: String = ""
    private var sensorOrientation: Int = 90
    private var previewSize: Size = Size(1280, 720)
    private var photoSize: Size = Size(1920, 1080)
    private var videoSize: Size = Size(1280, 720)

    private var isRecording = false
    private var isStartingRecording = false
    private var pendingStopAfterStart = false
    private var isTakingPhoto = false
    private var recStartAt = 0L
    private var currentVideoFile: File? = null

    private var capturedKind: String = ""
    private var capturedFile: File? = null
    private var capturedDurationSec: Int = 0
    private var sendOriginal: Boolean = false
    private var reviewBitmap: Bitmap? = null

    private val recTickRunnable = object : Runnable {
        override fun run() {
            if (!isRecording) return
            val elapsed = System.currentTimeMillis() - recStartAt
            val ratio = (elapsed.toFloat() / MAX_VIDEO_MS.toFloat()).coerceIn(0f, 1f)
            shutterView.setProgress(ratio)
            val sec = (elapsed / 1000L).toInt().coerceAtMost(15)
            recBadge.text = "● 00:${sec.toString().padStart(2, '0')} / 00:15"
            if (elapsed >= MAX_VIDEO_MS) {
                stopVideoRecording(discardIfShort = false)
            } else {
                uiHandler.postDelayed(this, 33L)
            }
        }
    }

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density).toInt()

    private fun hasCameraPerm(): Boolean =
        checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED

    private fun hasAudioPerm(): Boolean =
        checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        @Suppress("DEPRECATION")
        window.statusBarColor = Color.BLACK
        @Suppress("DEPRECATION")
        window.navigationBarColor = Color.BLACK

        buildUi()
        setContentView(root)

        if (!hasCameraPerm()) {
            requestPermissions(
                arrayOf(Manifest.permission.CAMERA, Manifest.permission.RECORD_AUDIO),
                REQ_PERMS
            )
        } else if (!hasAudioPerm()) {
            // 相机已授权但麦克风未授权时顺带申请一次，拒绝仍可正常拍照
            requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), REQ_PERMS)
        }
    }

    private fun pillBg(color: Int, strokeColor: Int = Color.TRANSPARENT, radiusDp: Int = 999): GradientDrawable {
        return GradientDrawable().apply {
            setColor(color)
            cornerRadius = dp(radiusDp).toFloat()
            if (strokeColor != Color.TRANSPARENT) {
                setStroke(dp(1), strokeColor)
            }
        }
    }

    private fun buildUi() {
        root = FrameLayout(this).apply { setBackgroundColor(Color.BLACK) }

        textureView = TextureView(this)
        root.addView(
            textureView,
            FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
        )

        // 顶部栏：关闭 / 录制计时 / 前后翻转
        topBar = FrameLayout(this).apply {
            setPadding(dp(16), dp(42), dp(16), dp(12))
        }
        val closeBtn = TextView(this).apply {
            text = "✕"
            textSize = 18f
            setTextColor(Color.WHITE)
            gravity = Gravity.CENTER
            background = pillBg(0x66000000, 0x33FFFFFF)
            setOnClickListener { finishCanceled() }
        }
        topBar.addView(closeBtn, FrameLayout.LayoutParams(dp(42), dp(42), Gravity.START or Gravity.CENTER_VERTICAL))

        recBadge = TextView(this).apply {
            text = "● 00:00 / 00:15"
            textSize = 13.5f
            setTextColor(Color.WHITE)
            setPadding(dp(14), dp(6), dp(14), dp(6))
            background = pillBg(0xAA000000.toInt(), 0x44FF3B30)
            visibility = View.GONE
        }
        topBar.addView(
            recBadge,
            FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.CENTER)
        )

        flipBtn = TextView(this).apply {
            text = "翻转"
            textSize = 13f
            setTextColor(Color.WHITE)
            gravity = Gravity.CENTER
            setPadding(dp(14), 0, dp(14), 0)
            background = pillBg(0x66000000, 0x33FFFFFF)
            setOnClickListener { toggleCameraFacing() }
        }
        topBar.addView(
            flipBtn,
            FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(40), Gravity.END or Gravity.CENTER_VERTICAL)
        )
        root.addView(
            topBar,
            FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.TOP)
        )

        // 底部快门区
        captureDock = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(dp(20), dp(12), dp(20), dp(42))
        }
        hintText = TextView(this).apply {
            text = "轻触拍照，按住摄像"
            textSize = 13.5f
            setTextColor(0xE6FFFFFF.toInt())
            setShadowLayer(4f, 0f, 1f, 0xAA000000.toInt())
            setPadding(0, 0, 0, dp(16))
        }
        captureDock.addView(hintText)

        shutterView = WeChatShutterView(
            this,
            onTapPhoto = { takePhoto() },
            onHoldStartVideo = { startVideoRecording() },
            onHoldReleaseVideo = { stopVideoRecording(discardIfShort = true) }
        )
        captureDock.addView(shutterView, LinearLayout.LayoutParams(dp(116), dp(116)))
        root.addView(
            captureDock,
            FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.BOTTOM)
        )

        // 拍摄结果预览层（照片 / 视频）
        reviewOverlay = FrameLayout(this).apply {
            setBackgroundColor(Color.BLACK)
            visibility = View.GONE
        }
        reviewImage = ImageView(this).apply {
            scaleType = ImageView.ScaleType.FIT_CENTER
            visibility = View.GONE
        }
        reviewOverlay.addView(
            reviewImage,
            FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
        )
        reviewVideo = VideoView(this).apply {
            visibility = View.GONE
            setOnPreparedListener { mp ->
                mp.isLooping = true
                start()
            }
        }
        reviewOverlay.addView(
            reviewVideo,
            FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT, Gravity.CENTER)
        )

        reviewMeta = TextView(this).apply {
            textSize = 12.5f
            setTextColor(Color.WHITE)
            setPadding(dp(14), dp(6), dp(14), dp(6))
            background = pillBg(0x99000000.toInt(), 0x26FFFFFF)
        }
        reviewOverlay.addView(
            reviewMeta,
            FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.TOP or Gravity.CENTER_HORIZONTAL).apply {
                topMargin = dp(46)
            }
        )

        val reviewBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(20), dp(16), dp(20), dp(36))
            setBackgroundColor(0xAA0D0F14.toInt())
        }
        val retakeBtn = TextView(this).apply {
            text = "重拍"
            textSize = 15f
            setTextColor(Color.WHITE)
            setPadding(dp(18), dp(10), dp(18), dp(10))
            background = pillBg(0x33FFFFFF, 0x44FFFFFF)
            setOnClickListener { exitReviewToCamera() }
        }
        reviewBar.addView(retakeBtn)

        val spacerL = View(this)
        reviewBar.addView(spacerL, LinearLayout.LayoutParams(0, 1, 1f))

        origToggleBtn = TextView(this).apply {
            textSize = 13.5f
            setTextColor(Color.WHITE)
            setPadding(dp(14), dp(9), dp(14), dp(9))
            visibility = View.GONE
            setOnClickListener {
                sendOriginal = !sendOriginal
                syncOriginalToggleUi()
            }
        }
        reviewBar.addView(origToggleBtn)

        val spacerR = View(this)
        reviewBar.addView(spacerR, LinearLayout.LayoutParams(0, 1, 1f))

        sendBtn = TextView(this).apply {
            text = "发送"
            textSize = 15f
            setTextColor(Color.WHITE)
            setPadding(dp(22), dp(10), dp(22), dp(10))
            background = pillBg(0xFF07C160.toInt())
            setOnClickListener { confirmSend() }
        }
        reviewBar.addView(sendBtn)

        reviewOverlay.addView(
            reviewBar,
            FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.BOTTOM)
        )
        root.addView(
            reviewOverlay,
            FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
        )
    }

    private fun formatSize(bytes: Long): String {
        if (bytes < 1024L) return "$bytes B"
        if (bytes < 1024L * 1024L) return String.format("%.1f KB", bytes / 1024.0)
        return String.format("%.2f MB", bytes / (1024.0 * 1024.0))
    }

    private fun syncOriginalToggleUi() {
        val sz = capturedFile?.length() ?: 0L
        val sizeStr = if (sz > 0) " (${formatSize(sz)})" else ""
        if (sendOriginal) {
            origToggleBtn.text = "● 原图$sizeStr"
            origToggleBtn.background = pillBg(0xFF0A84FF.toInt(), 0x88FFFFFF.toInt())
        } else {
            origToggleBtn.text = "○ 原图$sizeStr"
            origToggleBtn.background = pillBg(0x33FFFFFF, 0x55FFFFFF)
        }
    }

    override fun onResume() {
        super.onResume()
        startBackgroundThread()
        if (reviewOverlay.visibility == View.VISIBLE) {
            if (capturedKind == "video") reviewVideo.start()
            return
        }
        if (hasCameraPerm()) {
            attachTextureAndOpen()
        }
    }

    override fun onPause() {
        if (isRecording || isStartingRecording) {
            stopVideoRecording(discardIfShort = true, reopenPreview = false)
        }
        if (reviewOverlay.visibility == View.VISIBLE && capturedKind == "video") {
            try { reviewVideo.pause() } catch (_: Exception) {}
        }
        closeCamera()
        stopBackgroundThread()
        super.onPause()
    }

    override fun onDestroy() {
        recycleReviewBitmap()
        uiHandler.removeCallbacksAndMessages(null)
        super.onDestroy()
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, grants: IntArray) {
        super.onRequestPermissionsResult(code, permissions, grants)
        if (code != REQ_PERMS) return
        if (!hasCameraPerm()) {
            Toast.makeText(this, "需要相机权限才能拍摄", Toast.LENGTH_SHORT).show()
            finishCanceled()
            return
        }
        attachTextureAndOpen()
    }

    private fun attachTextureAndOpen() {
        if (textureView.isAvailable) {
            openCamera(textureView.width, textureView.height)
        } else {
            textureView.surfaceTextureListener = object : TextureView.SurfaceTextureListener {
                override fun onSurfaceTextureAvailable(st: SurfaceTexture, w: Int, h: Int) {
                    if (hasCameraPerm() && reviewOverlay.visibility != View.VISIBLE) {
                        openCamera(w, h)
                    }
                }
                override fun onSurfaceTextureSizeChanged(st: SurfaceTexture, w: Int, h: Int) {
                    configurePreviewTransform(w, h)
                }
                override fun onSurfaceTextureDestroyed(st: SurfaceTexture): Boolean = true
                override fun onSurfaceTextureUpdated(st: SurfaceTexture) {}
            }
        }
    }

    private fun startBackgroundThread() {
        if (bgThread != null) return
        val t = HandlerThread("WenHeCameraBg").apply { start() }
        bgThread = t
        bgHandler = Handler(t.looper)
    }

    private fun stopBackgroundThread() {
        val t = bgThread ?: return
        t.quitSafely()
        try { t.join(500) } catch (_: Exception) {}
        bgThread = null
        bgHandler = null
    }

    private fun chooseBestSize(choices: Array<Size>, maxW: Int, maxH: Int, targetRatio: Double): Size {
        val eligible = choices.filter { it.width <= maxW && it.height <= maxH }
        val pool = if (eligible.isNotEmpty()) eligible else choices.toList()
        return pool.minWithOrNull(
            compareBy<Size> { abs((it.width.toDouble() / it.height.toDouble()) - targetRatio) }
                .thenByDescending { it.width.toLong() * it.height.toLong() }
        ) ?: Size(1280, 720)
    }

    @SuppressLint("MissingPermission")
    private fun openCamera(viewW: Int, viewH: Int) {
        if (!hasCameraPerm()) return
        val manager = getSystemService(Context.CAMERA_SERVICE) as CameraManager
        try {
            var chosenId: String? = null
            var chosenChars: CameraCharacteristics? = null
            for (id in manager.cameraIdList) {
                val c = manager.getCameraCharacteristics(id)
                if (c.get(CameraCharacteristics.LENS_FACING) == lensFacing) {
                    chosenId = id
                    chosenChars = c
                    break
                }
            }
            if (chosenId == null && manager.cameraIdList.isNotEmpty()) {
                chosenId = manager.cameraIdList[0]
                chosenChars = manager.getCameraCharacteristics(chosenId)
                lensFacing = chosenChars.get(CameraCharacteristics.LENS_FACING)
                    ?: CameraCharacteristics.LENS_FACING_BACK
            }
            if (chosenId == null || chosenChars == null) {
                Toast.makeText(this, "未检测到可用摄像头", Toast.LENGTH_SHORT).show()
                finishCanceled()
                return
            }
            currentCameraId = chosenId
            sensorOrientation = chosenChars.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 90
            val map = chosenChars.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
            if (map != null) {
                val screenRatio = max(viewW, viewH).toDouble() / max(1, min(viewW, viewH)).toDouble()
                val previewSizes = map.getOutputSizes(SurfaceTexture::class.java) ?: arrayOf(Size(1280, 720))
                previewSize = chooseBestSize(previewSizes, 1920, 1080, screenRatio)
                val jpegSizes = map.getOutputSizes(ImageFormat.JPEG) ?: arrayOf(Size(1920, 1080))
                photoSize = chooseBestSize(jpegSizes, 2560, 1920, previewSize.width.toDouble() / previewSize.height.toDouble())
                val recorderSizes = map.getOutputSizes(MediaRecorder::class.java) ?: arrayOf(Size(1280, 720))
                videoSize = chooseBestSize(recorderSizes, 1280, 720, 16.0 / 9.0)
            }
            uiHandler.post { configurePreviewTransform(viewW, viewH) }

            if (!cameraLock.tryAcquire(2000, TimeUnit.MILLISECONDS)) return
            manager.openCamera(chosenId, object : CameraDevice.StateCallback() {
                override fun onOpened(camera: CameraDevice) {
                    cameraLock.release()
                    cameraDevice = camera
                    startPreviewSession()
                }
                override fun onDisconnected(camera: CameraDevice) {
                    cameraLock.release()
                    camera.close()
                    cameraDevice = null
                }
                override fun onError(camera: CameraDevice, error: Int) {
                    cameraLock.release()
                    camera.close()
                    cameraDevice = null
                    uiHandler.post {
                        Toast.makeText(this@CameraCaptureActivity, "相机打开失败，请重试", Toast.LENGTH_SHORT).show()
                        finishCanceled()
                    }
                }
            }, bgHandler)
        } catch (e: Exception) {
            try { cameraLock.release() } catch (_: Exception) {}
            Toast.makeText(this, "无法启动相机：${e.message ?: "请检查权限"}", Toast.LENGTH_SHORT).show()
            finishCanceled()
        }
    }

    private fun closeCamera() {
        try {
            cameraLock.acquire()
            closeSession()
            cameraDevice?.close()
            cameraDevice = null
            imageReader?.close()
            imageReader = null
            releaseMediaRecorder()
        } catch (_: Exception) {
        } finally {
            cameraLock.release()
        }
    }

    private fun closeSession() {
        try { captureSession?.close() } catch (_: Exception) {}
        captureSession = null
    }

    private fun configurePreviewTransform(viewW: Int, viewH: Int) {
        if (viewW <= 0 || viewH <= 0) return
        val swapped = sensorOrientation == 90 || sensorOrientation == 270
        val bufW = (if (swapped) previewSize.height else previewSize.width).toFloat()
        val bufH = (if (swapped) previewSize.width else previewSize.height).toFloat()
        val scale = max(viewW / bufW, viewH / bufH)
        val scaledW = bufW * scale
        val scaledH = bufH * scale
        val dx = (viewW - scaledW) / 2f
        val dy = (viewH - scaledH) / 2f
        val matrix = Matrix().apply {
            setScale(scaledW / viewW, scaledH / viewH)
            postTranslate(dx, dy)
        }
        textureView.setTransform(matrix)
    }

    private fun startPreviewSession() {
        val cam = cameraDevice ?: return
        val st = textureView.surfaceTexture ?: return
        closeSession()
        st.setDefaultBufferSize(previewSize.width, previewSize.height)
        val previewSurface = Surface(st)

        imageReader?.close()
        val reader = ImageReader.newInstance(photoSize.width, photoSize.height, ImageFormat.JPEG, 2)
        reader.setOnImageAvailableListener({ r ->
            val img = r.acquireLatestImage() ?: return@setOnImageAvailableListener
            try {
                val buf = img.planes[0].buffer
                val bytes = ByteArray(buf.remaining())
                buf.get(bytes)
                val outFile = File(cacheDir, "cam_photo_${System.currentTimeMillis()}.jpg")
                FileOutputStream(outFile).use { it.write(bytes) }
                uiHandler.post {
                    isTakingPhoto = false
                    enterPhotoReview(outFile)
                }
            } catch (_: Exception) {
                uiHandler.post {
                    isTakingPhoto = false
                    Toast.makeText(this, "保存照片失败，请重试", Toast.LENGTH_SHORT).show()
                }
            } finally {
                img.close()
            }
        }, bgHandler)
        imageReader = reader

        try {
            @Suppress("DEPRECATION")
            cam.createCaptureSession(
                listOf(previewSurface, reader.surface),
                object : CameraCaptureSession.StateCallback() {
                    override fun onConfigured(session: CameraCaptureSession) {
                        if (cameraDevice == null) return
                        captureSession = session
                        try {
                            val req = cam.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW).apply {
                                addTarget(previewSurface)
                                set(CaptureRequest.CONTROL_MODE, CameraMetadata.CONTROL_MODE_AUTO)
                                set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE)
                            }
                            session.setRepeatingRequest(req.build(), null, bgHandler)
                        } catch (_: Exception) {}
                    }
                    override fun onConfigureFailed(session: CameraCaptureSession) {
                        uiHandler.post {
                            Toast.makeText(this@CameraCaptureActivity, "相机预览初始化失败", Toast.LENGTH_SHORT).show()
                        }
                    }
                },
                bgHandler
            )
        } catch (_: Exception) {}
    }

    private fun computeJpegAndVideoOrientation(): Int {
        @Suppress("DEPRECATION")
        val rot = windowManager.defaultDisplay?.rotation ?: Surface.ROTATION_0
        val deviceDeg = when (rot) {
            Surface.ROTATION_90 -> 90
            Surface.ROTATION_180 -> 180
            Surface.ROTATION_270 -> 270
            else -> 0
        }
        val sign = if (lensFacing == CameraCharacteristics.LENS_FACING_FRONT) 1 else -1
        return (sensorOrientation + deviceDeg * sign + 360) % 360
    }

    private fun takePhoto() {
        if (isRecording || isStartingRecording || isTakingPhoto) return
        val cam = cameraDevice ?: return
        val session = captureSession ?: return
        val reader = imageReader ?: return
        isTakingPhoto = true
        try {
            val req = cam.createCaptureRequest(CameraDevice.TEMPLATE_STILL_CAPTURE).apply {
                addTarget(reader.surface)
                set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE)
                set(CaptureRequest.CONTROL_AE_MODE, CaptureRequest.CONTROL_AE_MODE_ON_AUTO_FLASH)
                set(CaptureRequest.JPEG_ORIENTATION, computeJpegAndVideoOrientation())
                set(CaptureRequest.JPEG_QUALITY, 95.toByte())
            }
            session.capture(req.build(), null, bgHandler)
        } catch (_: Exception) {
            isTakingPhoto = false
            Toast.makeText(this, "拍照失败，请重试", Toast.LENGTH_SHORT).show()
        }
    }

    private fun createMediaRecorder(): MediaRecorder {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            MediaRecorder(this)
        } else {
            @Suppress("DEPRECATION")
            MediaRecorder()
        }
    }

    private fun releaseMediaRecorder() {
        try { mediaRecorder?.reset() } catch (_: Exception) {}
        try { mediaRecorder?.release() } catch (_: Exception) {}
        mediaRecorder = null
    }

    private fun startVideoRecording() {
        if (isRecording || isStartingRecording || isTakingPhoto) return
        val cam = cameraDevice ?: return
        val st = textureView.surfaceTexture ?: return
        isStartingRecording = true
        pendingStopAfterStart = false
        shutterView.performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
        flipBtn.visibility = View.INVISIBLE
        hintText.animate().alpha(0f).setDuration(140).start()

        val outFile = File(cacheDir, "cam_video_${System.currentTimeMillis()}.mp4")
        currentVideoFile = outFile
        val withAudio = hasAudioPerm()

        try {
            closeSession()
            releaseMediaRecorder()
            val mr = createMediaRecorder().apply {
                if (withAudio) setAudioSource(MediaRecorder.AudioSource.MIC)
                setVideoSource(MediaRecorder.VideoSource.SURFACE)
                setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
                setOutputFile(outFile.absolutePath)
                setVideoEncodingBitRate(3_200_000)
                setVideoFrameRate(30)
                setVideoSize(videoSize.width, videoSize.height)
                setVideoEncoder(MediaRecorder.VideoEncoder.H264)
                if (withAudio) {
                    setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
                    setAudioEncodingBitRate(96_000)
                    setAudioSamplingRate(44_100)
                }
                setMaxDuration(MAX_VIDEO_MS.toInt())
                setOrientationHint(computeJpegAndVideoOrientation())
                setOnInfoListener { _, what, _ ->
                    if (what == MediaRecorder.MEDIA_RECORDER_INFO_MAX_DURATION_REACHED) {
                        uiHandler.post { stopVideoRecording(discardIfShort = false) }
                    }
                }
                prepare()
            }
            mediaRecorder = mr

            st.setDefaultBufferSize(previewSize.width, previewSize.height)
            val previewSurface = Surface(st)
            val recorderSurface = mr.surface

            @Suppress("DEPRECATION")
            cam.createCaptureSession(
                listOf(previewSurface, recorderSurface),
                object : CameraCaptureSession.StateCallback() {
                    override fun onConfigured(session: CameraCaptureSession) {
                        if (cameraDevice == null) {
                            isStartingRecording = false
                            releaseMediaRecorder()
                            return
                        }
                        captureSession = session
                        try {
                            val req = cam.createCaptureRequest(CameraDevice.TEMPLATE_RECORD).apply {
                                addTarget(previewSurface)
                                addTarget(recorderSurface)
                                set(CaptureRequest.CONTROL_MODE, CameraMetadata.CONTROL_MODE_AUTO)
                                set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_VIDEO)
                            }
                            session.setRepeatingRequest(req.build(), null, bgHandler)
                            mr.start()
                            uiHandler.post {
                                isStartingRecording = false
                                isRecording = true
                                recStartAt = System.currentTimeMillis()
                                recBadge.text = "● 00:00 / 00:15"
                                recBadge.visibility = View.VISIBLE
                                shutterView.setRecordingUi(true)
                                uiHandler.post(recTickRunnable)
                                if (pendingStopAfterStart) {
                                    pendingStopAfterStart = false
                                    stopVideoRecording(discardIfShort = true)
                                }
                            }
                        } catch (_: Exception) {
                            uiHandler.post {
                                isStartingRecording = false
                                isRecording = false
                                resetCaptureControls()
                                releaseMediaRecorder()
                                outFile.delete()
                                Toast.makeText(this@CameraCaptureActivity, "录像启动失败，请重试", Toast.LENGTH_SHORT).show()
                                startPreviewSession()
                            }
                        }
                    }

                    override fun onConfigureFailed(session: CameraCaptureSession) {
                        uiHandler.post {
                            isStartingRecording = false
                            resetCaptureControls()
                            releaseMediaRecorder()
                            outFile.delete()
                            Toast.makeText(this@CameraCaptureActivity, "无法初始化录像通道", Toast.LENGTH_SHORT).show()
                            startPreviewSession()
                        }
                    }
                },
                bgHandler
            )
        } catch (_: Exception) {
            isStartingRecording = false
            resetCaptureControls()
            releaseMediaRecorder()
            outFile.delete()
            Toast.makeText(this, "无法开启录像，请检查麦克风与相机权限", Toast.LENGTH_SHORT).show()
            startPreviewSession()
        }
    }

    private fun stopVideoRecording(discardIfShort: Boolean, reopenPreview: Boolean = true) {
        if (isStartingRecording) {
            pendingStopAfterStart = true
            return
        }
        if (!isRecording) return
        isRecording = false
        uiHandler.removeCallbacks(recTickRunnable)
        val elapsedMs = System.currentTimeMillis() - recStartAt
        val outFile = currentVideoFile
        currentVideoFile = null
        resetCaptureControls()

        try { captureSession?.stopRepeating() } catch (_: Exception) {}
        try { captureSession?.abortCaptures() } catch (_: Exception) {}
        var stoppedCleanly = false
        try {
            mediaRecorder?.stop()
            stoppedCleanly = true
        } catch (_: Exception) {
            stoppedCleanly = false
        }
        releaseMediaRecorder()
        closeSession()

        if (!stoppedCleanly || outFile == null || !outFile.isFile || outFile.length() < 4096L
            || (discardIfShort && elapsedMs < MIN_VIDEO_MS)) {
            outFile?.delete()
            if (discardIfShort && elapsedMs < MIN_VIDEO_MS) {
                Toast.makeText(this, "按住时间太短，轻触可拍照", Toast.LENGTH_SHORT).show()
            }
            if (reopenPreview && cameraDevice != null) {
                startPreviewSession()
            }
            return
        }

        val sec = ((elapsedMs + 400L) / 1000L).toInt().coerceIn(1, 15)
        enterVideoReview(outFile, sec)
    }

    private fun resetCaptureControls() {
        recBadge.visibility = View.GONE
        flipBtn.visibility = View.VISIBLE
        hintText.alpha = 1f
        shutterView.setRecordingUi(false)
        shutterView.setProgress(0f)
    }

    private fun toggleCameraFacing() {
        if (isRecording || isStartingRecording || isTakingPhoto) return
        lensFacing = if (lensFacing == CameraCharacteristics.LENS_FACING_BACK) {
            CameraCharacteristics.LENS_FACING_FRONT
        } else {
            CameraCharacteristics.LENS_FACING_BACK
        }
        closeCamera()
        openCamera(textureView.width, textureView.height)
    }

    private fun recycleReviewBitmap() {
        try { reviewBitmap?.recycle() } catch (_: Exception) {}
        reviewBitmap = null
        reviewImage.setImageDrawable(null)
    }

    private fun decodeOrientedBitmap(file: File): Bitmap? {
        val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.absolutePath, opts)
        val maxSide = max(opts.outWidth, opts.outHeight)
        var sample = 1
        while (maxSide / sample > 2048) sample *= 2
        val raw = BitmapFactory.decodeFile(file.absolutePath, BitmapFactory.Options().apply {
            inSampleSize = sample
        }) ?: return null
        val ori = try {
            ExifInterface(file.absolutePath).getAttributeInt(
                ExifInterface.TAG_ORIENTATION,
                ExifInterface.ORIENTATION_NORMAL
            )
        } catch (_: Exception) {
            ExifInterface.ORIENTATION_NORMAL
        }
        val m = Matrix()
        when (ori) {
            ExifInterface.ORIENTATION_ROTATE_90 -> m.postRotate(90f)
            ExifInterface.ORIENTATION_ROTATE_180 -> m.postRotate(180f)
            ExifInterface.ORIENTATION_ROTATE_270 -> m.postRotate(270f)
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> m.postScale(-1f, 1f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> m.postScale(1f, -1f)
            else -> return raw
        }
        val rotated = Bitmap.createBitmap(raw, 0, 0, raw.width, raw.height, m, true)
        if (rotated != raw) raw.recycle()
        return rotated
    }

    private fun enterPhotoReview(file: File) {
        capturedKind = "photo"
        capturedFile = file
        capturedDurationSec = 0
        sendOriginal = false
        closeCamera()

        recycleReviewBitmap()
        val bmp = decodeOrientedBitmap(file)
        reviewBitmap = bmp
        if (bmp != null) {
            reviewImage.setImageBitmap(bmp)
            reviewMeta.text = "高清照片 · ${bmp.width}×${bmp.height} · ${formatSize(file.length())}"
        } else {
            reviewImage.setImageURI(Uri.fromFile(file))
            reviewMeta.text = "高清照片 · ${formatSize(file.length())}"
        }
        reviewImage.visibility = View.VISIBLE
        reviewVideo.visibility = View.GONE
        origToggleBtn.visibility = View.VISIBLE
        syncOriginalToggleUi()
        sendBtn.text = "发送"
        topBar.visibility = View.GONE
        captureDock.visibility = View.GONE
        reviewOverlay.visibility = View.VISIBLE
    }

    private fun enterVideoReview(file: File, durationSec: Int) {
        capturedKind = "video"
        capturedFile = file
        capturedDurationSec = durationSec
        sendOriginal = false
        closeCamera()

        reviewImage.visibility = View.GONE
        origToggleBtn.visibility = View.GONE
        reviewVideo.visibility = View.VISIBLE
        reviewVideo.setVideoPath(file.absolutePath)
        reviewMeta.text = "短视频 · 0:${durationSec.toString().padStart(2, '0')} · ${formatSize(file.length())}"
        sendBtn.text = "发送视频"
        topBar.visibility = View.GONE
        captureDock.visibility = View.GONE
        reviewOverlay.visibility = View.VISIBLE
    }

    private fun exitReviewToCamera() {
        if (capturedKind == "video") {
            try { reviewVideo.stopPlayback() } catch (_: Exception) {}
        }
        recycleReviewBitmap()
        capturedFile?.delete()
        capturedFile = null
        capturedKind = ""
        capturedDurationSec = 0
        reviewOverlay.visibility = View.GONE
        topBar.visibility = View.VISIBLE
        captureDock.visibility = View.VISIBLE
        resetCaptureControls()
        if (hasCameraPerm()) {
            attachTextureAndOpen()
        }
    }

    private fun confirmSend() {
        val f = capturedFile ?: return
        if (capturedKind == "video") {
            try { reviewVideo.stopPlayback() } catch (_: Exception) {}
        }
        val data = Intent().apply {
            putExtra("kind", capturedKind)
            putExtra("path", f.absolutePath)
            putExtra("original", sendOriginal)
            putExtra("durationSec", capturedDurationSec)
        }
        setResult(RESULT_OK, data)
        finish()
    }

    private fun finishCanceled() {
        capturedFile?.delete()
        currentVideoFile?.delete()
        setResult(RESULT_CANCELED)
        finish()
    }

    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        if (reviewOverlay.visibility == View.VISIBLE) {
            exitReviewToCamera()
            return
        }
        finishCanceled()
    }

    /** 微信风格统一快门：轻触拍照，按住 260ms 进入环形进度录像，松手完成。 */
    private class WeChatShutterView(
        context: Context,
        private val onTapPhoto: () -> Unit,
        private val onHoldStartVideo: () -> Unit,
        private val onHoldReleaseVideo: () -> Unit
    ) : View(context) {

        private val handler = Handler(Looper.getMainLooper())
        private val outerPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = 0x55FFFFFF
            style = Paint.Style.FILL
        }
        private val innerPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE
            style = Paint.Style.FILL
        }
        private val arcPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = 0xFF07C160.toInt()
            style = Paint.Style.STROKE
            strokeCap = Paint.Cap.ROUND
        }
        private val arcRect = RectF()

        private var pressing = false
        private var recordingUi = false
        private var progress = 0f
        private var longPressTriggered = false

        private val holdRunnable = Runnable {
            if (!pressing) return@Runnable
            longPressTriggered = true
            onHoldStartVideo()
        }

        fun setRecordingUi(active: Boolean) {
            recordingUi = active
            invalidate()
        }

        fun setProgress(p: Float) {
            progress = p.coerceIn(0f, 1f)
            invalidate()
        }

        override fun onDraw(canvas: Canvas) {
            super.onDraw(canvas)
            val cx = width / 2f
            val cy = height / 2f
            val base = min(width, height) / 2f
            val strokeW = base * 0.10f
            arcPaint.strokeWidth = strokeW

            val outerR = when {
                recordingUi -> base - strokeW * 0.6f
                pressing -> base * 0.78f
                else -> base * 0.74f
            }
            val innerR = when {
                recordingUi -> base * 0.34f
                pressing -> base * 0.50f
                else -> base * 0.56f
            }

            canvas.drawCircle(cx, cy, outerR, outerPaint)
            canvas.drawCircle(cx, cy, innerR, innerPaint)

            if (recordingUi && progress > 0f) {
                val r = outerR - strokeW / 2f
                arcRect.set(cx - r, cy - r, cx + r, cy + r)
                canvas.drawArc(arcRect, -90f, 360f * progress, false, arcPaint)
            }
        }

        @SuppressLint("ClickableViewAccessibility")
        override fun onTouchEvent(event: MotionEvent): Boolean {
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    pressing = true
                    longPressTriggered = false
                    invalidate()
                    handler.removeCallbacks(holdRunnable)
                    handler.postDelayed(holdRunnable, HOLD_THRESHOLD_MS)
                    return true
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    if (!pressing) return true
                    pressing = false
                    handler.removeCallbacks(holdRunnable)
                    invalidate()
                    if (longPressTriggered) {
                        onHoldReleaseVideo()
                    } else if (event.actionMasked == MotionEvent.ACTION_UP) {
                        onTapPhoto()
                    }
                    return true
                }
            }
            return super.onTouchEvent(event)
        }
    }
}
