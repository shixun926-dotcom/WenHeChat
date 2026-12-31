package com.wenheblue.chat_app

import android.Manifest
import android.animation.ValueAnimator
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ImageFormat
import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.SurfaceTexture
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CaptureRequest
import android.media.Image
import android.media.ImageReader
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.util.Size
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.Surface
import android.view.TextureView
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.view.animation.LinearInterpolator
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.MultiFormatReader
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.RGBLuminanceSource
import com.google.zxing.common.HybridBinarizer
import java.util.EnumMap
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.abs

/**
 * 微信风格原生「扫一扫」二维码扫描页（Camera2 + ZXing Core，无 GMS 依赖，支持手电筒与相册识码）：
 * 为后续 PC/Web 扫码登录、群二维码入群、好友名片与通用链接识别提供原生底层支持。
 */
class QrScanActivity : Activity() {
    companion object {
        private const val REQ_CAMERA = 9401
        private const val REQ_GALLERY = 9402
    }

    private lateinit var root: FrameLayout
    private lateinit var textureView: TextureView
    private lateinit var scanOverlay: WeChatScanOverlayView
    private lateinit var torchBtn: TextView

    private val mainHandler = Handler(Looper.getMainLooper())
    private var bgThread: HandlerThread? = null
    private var bgHandler: Handler? = null

    private var cameraDevice: CameraDevice? = null
    private var captureSession: CameraCaptureSession? = null
    private var previewBuilder: CaptureRequest.Builder? = null
    private var imageReader: ImageReader? = null
    private var previewSize: Size = Size(1280, 720)
    private var sensorOrientation: Int = 90
    private var hasFlash: Boolean = false
    private var torchOn: Boolean = false
    private var lastDecodeMs: Long = 0L
    private val finished = AtomicBoolean(false)

    private val qrReader: MultiFormatReader by lazy {
        MultiFormatReader().apply {
            val hints = EnumMap<DecodeHintType, Any>(DecodeHintType::class.java)
            hints[DecodeHintType.POSSIBLE_FORMATS] = listOf(
                BarcodeFormat.QR_CODE,
                BarcodeFormat.DATA_MATRIX,
                BarcodeFormat.CODE_128,
                BarcodeFormat.EAN_13
            )
            hints[DecodeHintType.CHARACTER_SET] = "UTF-8"
            hints[DecodeHintType.TRY_HARDER] = true
            setHints(hints)
        }
    }

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density).toInt()

    private fun statusBarPx(): Int {
        val id = resources.getIdentifier("status_bar_height", "dimen", "android")
        return if (id > 0) resources.getDimensionPixelSize(id) else dp(28)
    }

    private fun navBarPx(): Int {
        val id = resources.getIdentifier("navigation_bar_height", "dimen", "android")
        return if (id > 0) resources.getDimensionPixelSize(id) else dp(18)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        window.statusBarColor = Color.TRANSPARENT
        window.navigationBarColor = Color.BLACK
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            window.insetsController?.setSystemBarsAppearance(
                0,
                android.view.WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS
            )
        }
        buildUi()
        setContentView(root)

        if (!hasCameraPerm()) {
            requestPermissions(arrayOf(Manifest.permission.CAMERA), REQ_CAMERA)
        }
    }

    private fun hasCameraPerm(): Boolean {
        return checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
    }

    private fun circleBg(fillColor: Int, strokeColor: Int = Color.TRANSPARENT): GradientDrawable {
        return GradientDrawable().apply {
            shape = GradientDrawable.OVAL
            setColor(fillColor)
            if (strokeColor != Color.TRANSPARENT) setStroke(dp(1), strokeColor)
        }
    }

    private fun buildUi() {
        root = FrameLayout(this).apply {
            setBackgroundColor(Color.BLACK)
            layoutParams = ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT
            )
        }

        textureView = TextureView(this).apply {
            layoutParams = FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT
            )
            surfaceTextureListener = object : TextureView.SurfaceTextureListener {
                override fun onSurfaceTextureAvailable(st: SurfaceTexture, w: Int, h: Int) {
                    if (hasCameraPerm()) openCamera()
                }
                override fun onSurfaceTextureSizeChanged(st: SurfaceTexture, w: Int, h: Int) {
                    configurePreviewTransform(w, h)
                }
                override fun onSurfaceTextureDestroyed(st: SurfaceTexture): Boolean = true
                override fun onSurfaceTextureUpdated(st: SurfaceTexture) {}
            }
        }
        root.addView(textureView)

        scanOverlay = WeChatScanOverlayView(this).apply {
            layoutParams = FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT
            )
        }
        root.addView(scanOverlay)

        // 顶部栏：关闭 + 扫一扫标题
        val topBar = FrameLayout(this).apply {
            setPadding(dp(16), statusBarPx() + dp(10), dp(16), dp(12))
            layoutParams = FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.TOP
            )
        }
        val closeBtn = TextView(this).apply {
            text = "✕"
            textSize = 17f
            setTextColor(Color.WHITE)
            gravity = Gravity.CENTER
            background = circleBg(0x66000000, 0x33FFFFFF)
            setOnClickListener {
                setResult(RESULT_CANCELED)
                finish()
            }
        }
        topBar.addView(closeBtn, FrameLayout.LayoutParams(dp(40), dp(40), Gravity.START or Gravity.CENTER_VERTICAL))

        val titleView = TextView(this).apply {
            text = "扫一扫"
            textSize = 17f
            setTextColor(Color.WHITE)
            setTypeface(null, Typeface.BOLD)
            gravity = Gravity.CENTER
        }
        topBar.addView(titleView, FrameLayout.LayoutParams(FrameLayout.LayoutParams.WRAP_CONTENT, FrameLayout.LayoutParams.WRAP_CONTENT, Gravity.CENTER))
        root.addView(topBar)

        // 底部工具栏：手电筒 + 相册识码
        val bottomDock = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
            setPadding(dp(32), dp(12), dp(32), navBarPx() + dp(28))
            layoutParams = FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.BOTTOM
            )
        }

        val torchWrap = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(dp(24), 0, dp(24), 0)
            setOnClickListener { toggleTorch() }
        }
        torchBtn = TextView(this).apply {
            text = "⚡"
            textSize = 20f
            setTextColor(Color.WHITE)
            gravity = Gravity.CENTER
            background = circleBg(0x66000000, 0x44FFFFFF)
        }
        val torchLabel = TextView(this).apply {
            text = "轻触照亮"
            textSize = 12f
            setTextColor(0xDDFFFFFF.toInt())
            setPadding(0, dp(8), 0, 0)
        }
        torchWrap.addView(torchBtn, LinearLayout.LayoutParams(dp(52), dp(52)))
        torchWrap.addView(torchLabel)

        val galleryWrap = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(dp(24), 0, dp(24), 0)
            setOnClickListener { pickFromGallery() }
        }
        val galleryBtn = TextView(this).apply {
            text = "🖼"
            textSize = 19f
            setTextColor(Color.WHITE)
            gravity = Gravity.CENTER
            background = circleBg(0x66000000, 0x44FFFFFF)
        }
        val galleryLabel = TextView(this).apply {
            text = "相册"
            textSize = 12f
            setTextColor(0xDDFFFFFF.toInt())
            setPadding(0, dp(8), 0, 0)
        }
        galleryWrap.addView(galleryBtn, LinearLayout.LayoutParams(dp(52), dp(52)))
        galleryWrap.addView(galleryLabel)

        bottomDock.addView(torchWrap)
        bottomDock.addView(galleryWrap)
        root.addView(bottomDock)
    }

    private fun startBgThread() {
        if (bgThread != null) return
        bgThread = HandlerThread("wenhe-qr-cam").also {
            it.start()
            bgHandler = Handler(it.looper)
        }
    }

    private fun stopBgThread() {
        bgThread?.quitSafely()
        try { bgThread?.join(500) } catch (_: Exception) {}
        bgThread = null
        bgHandler = null
    }

    override fun onResume() {
        super.onResume()
        startBgThread()
        scanOverlay.startAnim()
        if (hasCameraPerm() && textureView.isAvailable && cameraDevice == null) {
            openCamera()
        }
    }

    override fun onPause() {
        scanOverlay.stopAnim()
        closeCamera()
        stopBgThread()
        super.onPause()
    }

    override fun onRequestPermissionsResult(code: Int, perms: Array<out String>, grants: IntArray) {
        super.onRequestPermissionsResult(code, perms, grants)
        if (code == REQ_CAMERA) {
            if (grants.isNotEmpty() && grants[0] == PackageManager.PERMISSION_GRANTED) {
                if (textureView.isAvailable) openCamera()
            } else {
                Toast.makeText(this, "需要相机权限才能使用扫一扫，也可以点击右下角从相册识码", Toast.LENGTH_SHORT).show()
            }
        }
    }

    private fun pickFromGallery() {
        try {
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "image/*"
            }
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQ_GALLERY)
        } catch (_: Exception) {
            Toast.makeText(this, "无法打开相册", Toast.LENGTH_SHORT).show()
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQ_GALLERY && resultCode == RESULT_OK) {
            val uri = data?.data ?: return
            decodeGalleryImage(uri)
        }
    }

    private fun decodeGalleryImage(uri: Uri) {
        Thread({
            try {
                val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, opts) }
                val maxDim = maxOf(opts.outWidth, opts.outHeight)
                var sample = 1
                while (maxDim / sample > 1400) sample *= 2
                val decodeOpts = BitmapFactory.Options().apply { inSampleSize = sample }
                val bmp: Bitmap = contentResolver.openInputStream(uri)?.use {
                    BitmapFactory.decodeStream(it, null, decodeOpts)
                } ?: throw IllegalStateException("无法读取图片")
                try {
                    val w = bmp.width
                    val h = bmp.height
                    val pixels = IntArray(w * h)
                    bmp.getPixels(pixels, 0, w, 0, 0, w, h)
                    val source = RGBLuminanceSource(w, h, pixels)
                    val bitmap = BinaryBitmap(HybridBinarizer(source))
                    val res = qrReader.decodeWithState(bitmap)
                    qrReader.reset()
                    deliverResult(res.text, res.barcodeFormat.name)
                } finally {
                    bmp.recycle()
                }
            } catch (_: Exception) {
                qrReader.reset()
                mainHandler.post {
                    Toast.makeText(this, "未在所选图片中识别到二维码", Toast.LENGTH_SHORT).show()
                }
            }
        }, "wenhe-qr-gallery").start()
    }

    private fun toggleTorch() {
        val builder = previewBuilder ?: return
        val session = captureSession ?: return
        if (!hasFlash) {
            Toast.makeText(this, "当前设备不支持闪光灯", Toast.LENGTH_SHORT).show()
            return
        }
        torchOn = !torchOn
        try {
            builder.set(
                CaptureRequest.FLASH_MODE,
                if (torchOn) CaptureRequest.FLASH_MODE_TORCH else CaptureRequest.FLASH_MODE_OFF
            )
            session.setRepeatingRequest(builder.build(), null, bgHandler)
            torchBtn.background = circleBg(
                if (torchOn) 0xFF07C160.toInt() else 0x66000000,
                if (torchOn) Color.WHITE else 0x44FFFFFF
            )
        } catch (_: Exception) {}
    }

    private fun openCamera() {
        if (!hasCameraPerm()) return
        val mgr = getSystemService(Context.CAMERA_SERVICE) as? CameraManager ?: return
        try {
            var chosenId: String? = null
            for (id in mgr.cameraIdList) {
                val chars = mgr.getCameraCharacteristics(id)
                val facing = chars.get(CameraCharacteristics.LENS_FACING)
                if (facing == CameraCharacteristics.LENS_FACING_BACK) {
                    chosenId = id
                    break
                }
            }
            if (chosenId == null) chosenId = mgr.cameraIdList.firstOrNull() ?: return
            val chars = mgr.getCameraCharacteristics(chosenId)
            sensorOrientation = chars.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 90
            hasFlash = chars.get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true
            val map = chars.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP) ?: return

            val previewSizes = map.getOutputSizes(SurfaceTexture::class.java) ?: emptyArray()
            previewSize = pickBestSize(previewSizes, 1280, 720)
            val yuvSizes = map.getOutputSizes(ImageFormat.YUV_420_888) ?: emptyArray()
            val scanSize = pickBestSize(yuvSizes, 960, 720)

            imageReader?.close()
            imageReader = ImageReader.newInstance(scanSize.width, scanSize.height, ImageFormat.YUV_420_888, 2).apply {
                setOnImageAvailableListener({ reader ->
                    val img = reader.acquireLatestImage() ?: return@setOnImageAvailableListener
                    try {
                        processYuvFrame(img)
                    } finally {
                        img.close()
                    }
                }, bgHandler)
            }

            mainHandler.post { configurePreviewTransform(textureView.width, textureView.height) }

            mgr.openCamera(chosenId, object : CameraDevice.StateCallback() {
                override fun onOpened(camera: CameraDevice) {
                    cameraDevice = camera
                    startPreviewSession(camera)
                }
                override fun onDisconnected(camera: CameraDevice) {
                    camera.close()
                    if (cameraDevice === camera) cameraDevice = null
                }
                override fun onError(camera: CameraDevice, error: Int) {
                    camera.close()
                    if (cameraDevice === camera) cameraDevice = null
                }
            }, bgHandler)
        } catch (_: Exception) {
            Toast.makeText(this, "无法启动相机，请检查系统权限", Toast.LENGTH_SHORT).show()
        }
    }

    private fun pickBestSize(sizes: Array<Size>, targetW: Int, targetH: Int): Size {
        if (sizes.isEmpty()) return Size(targetW, targetH)
        return sizes.minByOrNull { s ->
            val areaDiff = abs(s.width * s.height - targetW * targetH)
            areaDiff
        } ?: Size(targetW, targetH)
    }

    private fun configurePreviewTransform(viewW: Int, viewH: Int) {
        if (viewW <= 0 || viewH <= 0) return
        val bufW = if (sensorOrientation == 90 || sensorOrientation == 270) previewSize.height else previewSize.width
        val bufH = if (sensorOrientation == 90 || sensorOrientation == 270) previewSize.width else previewSize.height
        val scaleX = viewW.toFloat() / bufW.toFloat()
        val scaleY = viewH.toFloat() / bufH.toFloat()
        val fillScale = maxOf(scaleX, scaleY)
        val matrix = Matrix()
        val cx = viewW / 2f
        val cy = viewH / 2f
        matrix.setScale(bufW * fillScale / viewW, bufH * fillScale / viewH, cx, cy)
        textureView.setTransform(matrix)
    }

    @Suppress("DEPRECATION")
    private fun startPreviewSession(camera: CameraDevice) {
        val st = textureView.surfaceTexture ?: return
        val readerSurface = imageReader?.surface ?: return
        st.setDefaultBufferSize(previewSize.width, previewSize.height)
        val previewSurface = Surface(st)
        try {
            val builder = camera.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW).apply {
                addTarget(previewSurface)
                addTarget(readerSurface)
                set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE)
                set(CaptureRequest.CONTROL_AE_MODE, CaptureRequest.CONTROL_AE_MODE_ON)
                if (torchOn && hasFlash) set(CaptureRequest.FLASH_MODE, CaptureRequest.FLASH_MODE_TORCH)
            }
            previewBuilder = builder
            camera.createCaptureSession(
                listOf(previewSurface, readerSurface),
                object : CameraCaptureSession.StateCallback() {
                    override fun onConfigured(session: CameraCaptureSession) {
                        if (cameraDevice == null) return
                        captureSession = session
                        try {
                            session.setRepeatingRequest(builder.build(), null, bgHandler)
                        } catch (_: Exception) {}
                    }
                    override fun onConfigureFailed(session: CameraCaptureSession) {}
                },
                bgHandler
            )
        } catch (_: Exception) {}
    }

    private fun processYuvFrame(image: Image) {
        if (finished.get()) return
        val now = System.currentTimeMillis()
        if (now - lastDecodeMs < 130L) return
        lastDecodeMs = now

        val yPlane = image.planes.firstOrNull() ?: return
        val w = image.width
        val h = image.height
        val rowStride = yPlane.rowStride
        val buf = yPlane.buffer
        val yBytes = ByteArray(w * h)
        if (rowStride == w) {
            buf.get(yBytes, 0, w * h)
        } else {
            for (row in 0 until h) {
                buf.position(row * rowStride)
                buf.get(yBytes, row * w, w)
            }
        }

        // 先扫中心区域（更快、抗边缘干扰），若未命中再顺带扫旋转 90°（应对竖屏条码）
        val cropSize = (minOf(w, h) * 0.75f).toInt().coerceAtLeast(160)
        val left = ((w - cropSize) / 2).coerceAtLeast(0)
        val top = ((h - cropSize) / 2).coerceAtLeast(0)
        try {
            val source = PlanarYUVLuminanceSource(yBytes, w, h, left, top, cropSize, cropSize, false)
            val res = qrReader.decodeWithState(BinaryBitmap(HybridBinarizer(source)))
            qrReader.reset()
            deliverResult(res.text, res.barcodeFormat.name)
            return
        } catch (_: Exception) {
            qrReader.reset()
        }
        // 全画面兜底（应对离镜头较近的大二维码）
        try {
            val fullSource = PlanarYUVLuminanceSource(yBytes, w, h, 0, 0, w, h, false)
            val res = qrReader.decodeWithState(BinaryBitmap(HybridBinarizer(fullSource)))
            qrReader.reset()
            deliverResult(res.text, res.barcodeFormat.name)
        } catch (_: Exception) {
            qrReader.reset()
        }
    }

    private fun deliverResult(text: String, format: String) {
        if (!finished.compareAndSet(false, true)) return
        mainHandler.post {
            try { root.performHapticFeedback(HapticFeedbackConstants.CONFIRM) } catch (_: Exception) {}
            val data = Intent().apply {
                putExtra("text", text)
                putExtra("format", format)
            }
            setResult(RESULT_OK, data)
            finish()
        }
    }

    private fun closeCamera() {
        try { captureSession?.close() } catch (_: Exception) {}
        captureSession = null
        try { cameraDevice?.close() } catch (_: Exception) {}
        cameraDevice = null
        try { imageReader?.close() } catch (_: Exception) {}
        imageReader = null
        previewBuilder = null
    }

    private class WeChatScanOverlayView(context: Context) : View(context) {
        private val density = context.resources.displayMetrics.density
        private val scrimPaint = Paint().apply { color = 0x88000000.toInt() }
        private val borderPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = 0x44FFFFFF
            style = Paint.Style.STROKE
            strokeWidth = 1f * density
        }
        private val cornerPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = 0xFF07C160.toInt()
            style = Paint.Style.STROKE
            strokeWidth = 3.5f * density
            strokeCap = Paint.Cap.ROUND
        }
        private val hintPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = 0xDDFFFFFF.toInt()
            textSize = 13.5f * density
            textAlign = Paint.Align.CENTER
        }
        private val laserPaint = Paint(Paint.ANTI_ALIAS_FLAG)
        private val frameRect = RectF()
        private var laserRatio = 0f

        private val anim = ValueAnimator.ofFloat(0f, 1f).apply {
            duration = 2100L
            repeatCount = ValueAnimator.INFINITE
            interpolator = LinearInterpolator()
            addUpdateListener {
                laserRatio = it.animatedValue as Float
                invalidate()
            }
        }

        fun startAnim() {
            if (!anim.isStarted) anim.start()
        }

        fun stopAnim() {
            anim.cancel()
        }

        override fun onDraw(canvas: Canvas) {
            super.onDraw(canvas)
            val w = width.toFloat()
            val h = height.toFloat()
            val boxSize = (minOf(w, h) * 0.68f).coerceIn(220f * density, 320f * density)
            val left = (w - boxSize) / 2f
            val top = (h - boxSize) / 2f - 28f * density
            val right = left + boxSize
            val bottom = top + boxSize
            frameRect.set(left, top, right, bottom)

            // 四周半透明遮罩（不破坏相机预览透明通道）
            canvas.drawRect(0f, 0f, w, top, scrimPaint)
            canvas.drawRect(0f, bottom, w, h, scrimPaint)
            canvas.drawRect(0f, top, left, bottom, scrimPaint)
            canvas.drawRect(right, top, w, bottom, scrimPaint)

            // 细边框 + 四个微信绿角标
            canvas.drawRect(frameRect, borderPaint)
            val cl = 22f * density
            // 左上
            canvas.drawLine(left, top, left + cl, top, cornerPaint)
            canvas.drawLine(left, top, left, top + cl, cornerPaint)
            // 右上
            canvas.drawLine(right - cl, top, right, top, cornerPaint)
            canvas.drawLine(right, top, right, top + cl, cornerPaint)
            // 左下
            canvas.drawLine(left, bottom - cl, left, bottom, cornerPaint)
            canvas.drawLine(left, bottom, left + cl, bottom, cornerPaint)
            // 右下
            canvas.drawLine(right - cl, bottom, right, bottom, cornerPaint)
            canvas.drawLine(right, bottom - cl, right, bottom, cornerPaint)

            // 微信绿扫描光束
            val laserY = top + 8f * density + (boxSize - 16f * density) * laserRatio
            laserPaint.shader = LinearGradient(
                left + 12f * density, laserY, right - 12f * density, laserY,
                intArrayOf(0x0007C160, 0xEE07C160.toInt(), 0x0007C160),
                floatArrayOf(0f, 0.5f, 1f),
                Shader.TileMode.CLAMP
            )
            laserPaint.strokeWidth = 2.6f * density
            canvas.drawLine(left + 12f * density, laserY, right - 12f * density, laserY, laserPaint)

            // 框下提示文字
            canvas.drawText("将二维码放入框内，即可自动扫描", w / 2f, bottom + 30f * density, hintPaint)
        }
    }
}
