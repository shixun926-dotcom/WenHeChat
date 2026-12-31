package com.wenheblue.chat_app

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.app.DownloadManager
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.security.MessageDigest
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    companion object {
        private const val REQ_FILE = 825
        private const val REQ_NOTIF_PERM = 826
        private const val REQ_CALL_PERM = 827
        private const val REQ_INSTALL_PERM = 828
        private const val REQ_CAPTURE = 829
        private const val REQ_QR_SCAN = 830
        private const val REQ_VOICE_PERM = 831
    }

    private val worker = Executors.newSingleThreadExecutor()
    private val mediaWorker = Executors.newFixedThreadPool(2)
    private val mainHandler = Handler(Looper.getMainLooper())
    private var channel: MethodChannel? = null
    private var picker: MethodChannel.Result? = null
    private var captureResult: MethodChannel.Result? = null
    private var qrScanResult: MethodChannel.Result? = null
    private var voiceHelper: VoiceAudioHelper? = null
    private var saveBytes: ByteArray? = null
    private var call: CallWindow? = null

    private var pendingInstallApk: File? = null
    private var pendingOpenConvId: Long = 0L
    private var lastInstallLaunchAt: Long = 0L

    private var dmWatchVersion: String = ""
    private var dmWatchSha: String = ""
    private var dmPoller: Runnable? = null
    private var dmReceiver: BroadcastReceiver? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        registerDownloadCompleteReceiver()
        handleLaunchIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleLaunchIntent(intent)
    }

    private fun registerDownloadCompleteReceiver() {
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(ctx: Context?, intent: Intent?) {
                if (intent?.action != DownloadManager.ACTION_DOWNLOAD_COMPLETE) return
                val prefs = getSharedPreferences("wenhe_update", MODE_PRIVATE)
                val expectedId = prefs.getLong("dmId", -1L)
                val completedId = intent.getLongExtra(DownloadManager.EXTRA_DOWNLOAD_ID, -2L)
                if (expectedId <= 0L || completedId != expectedId) return
                val ver = prefs.getString("dmVersion", "") ?: ""
                val sha = prefs.getString("dmSha", "") ?: ""
                if (ver.isEmpty() || sha.length != 64) return
                worker.execute {
                    val st = UpdateDownloadService.inspectState(this@MainActivity, ver, sha)
                    if (st["dmFailed"] == true) {
                        val fallbackUrl = (st["dmUrl"] as? String) ?: ""
                        if (fallbackUrl.startsWith("https://")) {
                            runOnUiThread {
                                try {
                                    UpdateDownloadService.startFallbackService(
                                        this@MainActivity, fallbackUrl, sha, ver, ""
                                    )
                                } catch (_: Exception) {
                                    UpdateDownloadService.emitPayload(st)
                                }
                            }
                            return@execute
                        }
                    }
                    UpdateDownloadService.emitPayload(st)
                    if (st["state"] == "ready") {
                        val apk = UpdateDownloadService.findVerifiedApk(this@MainActivity, ver, sha)
                        if (apk != null) {
                            if (ChatNotifyService.activityResumed) {
                                runOnUiThread { launchApkInstaller(apk) }
                            } else {
                                UpdateDownloadService.postReadyNotification(this@MainActivity, ver)
                            }
                        }
                    }
                }
            }
        }
        val filter = IntentFilter(DownloadManager.ACTION_DOWNLOAD_COMPLETE)
        if (Build.VERSION.SDK_INT >= 33) {
            registerReceiver(receiver, filter, Context.RECEIVER_EXPORTED)
        } else {
            @Suppress("DEPRECATION")
            registerReceiver(receiver, filter)
        }
        dmReceiver = receiver
    }

    private fun startDmPolling(version: String, sha: String) {
        dmWatchVersion = version
        dmWatchSha = sha.lowercase()
        stopDmPolling()
        val task = object : Runnable {
            override fun run() {
                if (!ChatNotifyService.activityResumed || dmWatchVersion.isEmpty()) return
                val ver = dmWatchVersion
                val s = dmWatchSha
                worker.execute {
                    val st = UpdateDownloadService.querySystemDownload(this@MainActivity, ver, s)
                    if (st != null) {
                        if (st["dmFailed"] == true) {
                            val fallbackUrl = (st["dmUrl"] as? String) ?: ""
                            if (fallbackUrl.startsWith("https://")) {
                                runOnUiThread {
                                    stopDmPolling()
                                    try {
                                        UpdateDownloadService.startFallbackService(
                                            this@MainActivity, fallbackUrl, s, ver, ""
                                        )
                                    } catch (_: Exception) {
                                        UpdateDownloadService.emitPayload(st)
                                    }
                                }
                                return@execute
                            }
                        }
                        UpdateDownloadService.emitPayload(st)
                        val state = st["state"] as? String
                        if (state == "downloading" || state == "paused") {
                            mainHandler.postDelayed(this, 450L)
                        }
                    } else {
                        val current = UpdateDownloadService.inspectState(this@MainActivity, ver, s)
                        UpdateDownloadService.emitPayload(current)
                    }
                }
            }
        }
        dmPoller = task
        mainHandler.postDelayed(task, 350L)
    }

    private fun stopDmPolling() {
        dmPoller?.let { mainHandler.removeCallbacks(it) }
        dmPoller = null
    }

    private fun handleLaunchIntent(intent: Intent?) {
        if (intent == null) return
        val convId = intent.getLongExtra("openConversationId", 0L)
        if (convId > 0L) {
            intent.removeExtra("openConversationId")
            val ch = channel
            if (ch != null) {
                ch.invokeMethod("openConversation", convId)
            } else {
                pendingOpenConvId = convId
            }
        }
        val readyVer = intent.getStringExtra("installReadyVersion")
        if (!readyVer.isNullOrEmpty()) {
            intent.removeExtra("installReadyVersion")
            val candidates = listOfNotNull(
                UpdateDownloadService.extUpdatesDir(this)?.let { File(it, "WenHeChat-$readyVer.apk") },
                File(UpdateDownloadService.cacheUpdatesDir(this), "WenHeChat-$readyVer.apk")
            )
            candidates.firstOrNull { it.isFile }?.let { launchApkInstaller(it) }
        }
    }

    override fun onResume() {
        super.onResume()
        val now = System.currentTimeMillis()
        ChatNotifyService.lastResumedAt = now
        ChatNotifyService.activityResumed = true
        // 若此前在后台超过 12 秒，且切回时原生服务已停止或已掉线，标记系统曾限制后台
        val pausedAt = ChatNotifyService.lastPausedAt
        val creds = UnreadJob.readCreds(this)
        if (creds.alerts && creds.bgKeepalive && creds.token.isNotBlank() && pausedAt > 0L && (now - pausedAt) >= 12_000L) {
            if (!ChatNotifyService.isRunning || !ChatNotifyService.wsConnected) {
                ChatNotifyService.bgFreezeDetected = true
            }
        }
        ChatNotifyService.kickReconnect(this)
        // 若此前跳转系统设置开启「安装未知应用」权限，返回后自动拉起安装，无需重下或重复点击
        val pending = pendingInstallApk
        if (pending != null && pending.isFile && canInstallPackages()) {
            pendingInstallApk = null
            launchApkInstaller(pending)
        }
        // 切回前台时恢复系统 DownloadManager 进度同步
        val prefs = getSharedPreferences("wenhe_update", MODE_PRIVATE)
        val dmId = prefs.getLong("dmId", -1L)
        val ver = prefs.getString("dmVersion", "") ?: ""
        val sha = prefs.getString("dmSha", "") ?: ""
        if (dmId > 0L && ver.isNotEmpty() && sha.length == 64) {
            startDmPolling(ver, sha)
        }
    }

    override fun onPause() {
        ChatNotifyService.lastPausedAt = System.currentTimeMillis()
        ChatNotifyService.activityResumed = false
        val creds = UnreadJob.readCreds(this)
        if (creds.alerts && creds.token.isNotBlank()) {
            KeepaliveReceiver.schedule(this)
        }
        stopDmPolling()
        super.onPause()
    }

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        val ch = MethodChannel(engine.dartExecutor.binaryMessenger, "wenhe/chat")
        channel = ch
        voiceHelper?.release()
        voiceHelper = VoiceAudioHelper(this) { payload ->
            channel?.invokeMethod("voicePlayback", payload)
        }

        UpdateDownloadService.setListener { payload ->
            ch.invokeMethod("updateState", payload)
            val pct = payload["progress"] as? Int
            if (pct != null) ch.invokeMethod("updateProgress", pct)
        }

        if (pendingOpenConvId > 0L) {
            val cid = pendingOpenConvId
            pendingOpenConvId = 0L
            ch.invokeMethod("openConversation", cid)
        }

        ch.setMethodCallHandler { method, result ->
            when (method.method) {
                "moveToBackground" -> {
                    moveTaskToBack(true)
                    result.success(true)
                }
                "appDataDir" -> {
                    result.success(filesDir.absolutePath)
                }
                "setActiveConversation" -> {
                    ChatNotifyService.activeConversationId = (method.arguments as? Number)?.toLong() ?: 0L
                    result.success(null)
                }
                "syncNativeAuth" -> {
                    val args = method.arguments as? Map<*, *>
                    if (args != null) {
                        val token = (args["token"] as? String) ?: ""
                        val baseUrl = (args["baseUrl"] as? String) ?: ""
                        val myPid = (args["myPid"] as? String) ?: ""
                        val proxy = (args["proxy"] as? String) ?: ""
                        val alerts = args["alerts"] == true
                        val bgKeepalive = if (args.containsKey("bgKeepalive")) args["bgKeepalive"] == true else null
                        if (token.isBlank()) {
                            UnreadJob.clearNativeCreds(this)
                            ChatNotifyService.stop(this)
                            UnreadJob.schedule(this, false)
                        } else {
                            UnreadJob.saveNativeCreds(this, token, baseUrl, myPid, proxy, alerts, bgKeepalive)
                            UnreadJob.schedule(this, alerts)
                            ChatNotifyService.sync(this, alerts)
                        }
                    }
                    result.success(null)
                }
                "syncConversationsMeta" -> {
                    val args = method.arguments as? Map<*, *>
                    if (args != null) {
                        val muted = (args["mutedIds"] as? List<*>)
                            ?.mapNotNull { (it as? Number)?.toLong() } ?: emptyList()
                        val groups = (args["groupIds"] as? List<*>)
                            ?.mapNotNull { (it as? Number)?.toLong() } ?: emptyList()
                        val titles = mutableMapOf<Long, String>()
                        (args["titles"] as? Map<*, *>)?.forEach { (k, v) ->
                            val id = k?.toString()?.toLongOrNull()
                            val name = v?.toString()?.trim()
                            if (id != null && !name.isNullOrEmpty()) titles[id] = name
                        }
                        val unread = mutableMapOf<Long, Int>()
                        (args["unreadByConv"] as? Map<*, *>)?.forEach { (k, v) ->
                            val id = k?.toString()?.toLongOrNull()
                            val n = (v as? Number)?.toInt()
                            if (id != null && n != null) unread[id] = n
                        }
                        UnreadJob.syncConversationsMeta(this, muted, groups, titles, unread)
                    }
                    result.success(null)
                }
                "pick", "save" -> {
                    if (picker != null) {
                        result.error("busy", "请先完成文件操作", null)
                        return@setMethodCallHandler
                    }
                    val save = method.method == "save"
                    val intent = Intent(if (save) Intent.ACTION_CREATE_DOCUMENT else Intent.ACTION_OPEN_DOCUMENT)
                    intent.addCategory(Intent.CATEGORY_OPENABLE)
                    intent.type = if (save) "application/octet-stream" else "*/*"
                    if (save) {
                        intent.putExtra(Intent.EXTRA_TITLE, method.argument<String>("name"))
                        saveBytes = method.argument<ByteArray>("bytes")
                    }
                    picker = result
                    try {
                        startActivityForResult(intent, REQ_FILE)
                    } catch (_: Exception) {
                        saveBytes = null
                        picker = null
                        result.error("picker", "设备没有可用的文件管理器", null)
                    }
                }
                "notifications" -> {
                    val enabled = method.arguments == true
                    val creds = UnreadJob.readCreds(this)
                    UnreadJob.saveNativeCreds(this, creds.token, creds.baseUrl, creds.myPid, creds.proxy, enabled)
                    UnreadJob.schedule(this, enabled)
                    if (enabled && Build.VERSION.SDK_INT >= 33 &&
                        checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != 0) {
                        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQ_NOTIF_PERM)
                    }
                    ChatNotifyService.sync(this, enabled)
                    result.success(null)
                }
                "notificationStatus" -> {
                    val creds = UnreadJob.readCreds(this)
                    result.success(
                        mapOf(
                            "permitted" to UnreadJob.notificationsPermitted(this),
                            "ignoringBattery" to UnreadJob.isIgnoringBatteryOptimizations(this),
                            "serviceRunning" to ChatNotifyService.isRunning,
                            "bgConnected" to ChatNotifyService.wsConnected,
                            "bgKeepalive" to creds.bgKeepalive,
                            "keepaliveChannelVisible" to ChatNotifyService.isKeepaliveChannelVisible(this),
                            "bgFreezeDetected" to ChatNotifyService.bgFreezeDetected,
                            "manufacturer" to (Build.MANUFACTURER ?: ""),
                            "oemHint" to oemBackgroundHint(),
                        )
                    )
                }
                "openKeepaliveChannelSettings" -> {
                    try {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            val intent = Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS).apply {
                                putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                                putExtra(Settings.EXTRA_CHANNEL_ID, ChatNotifyService.KEEPALIVE_CHANNEL)
                            }
                            startActivity(intent)
                        } else {
                            startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")))
                        }
                    } catch (_: Exception) {
                        try {
                            val intent = Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                                putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                            }
                            startActivity(intent)
                        } catch (_: Exception) {}
                    }
                    result.success(null)
                }
                "openOemBackgroundSettings" -> {
                    openOemBackgroundSettings()
                    result.success(null)
                }
                "openNotificationSettings" -> {
                    try {
                        val intent = Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                            putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                        }
                        startActivity(intent)
                    } catch (_: Exception) {
                        try {
                            startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")))
                        } catch (_: Exception) {}
                    }
                    result.success(null)
                }
                "requestIgnoreBattery" -> {
                    requestIgnoreBatteryOptimizations()
                    result.success(null)
                }
                "wsAlive" -> {
                    result.success(null)
                }
                "clearNotification" -> {
                    val cid = (method.arguments as? Number)?.toLong() ?: 0L
                    UnreadJob.cancelConversation(this, cid)
                    result.success(null)
                }
                "notify" -> {
                    val args = method.arguments
                    if (args is Map<*, *>) {
                        val title = (args["title"] as? String)?.ifBlank { "WenHeChat" } ?: "WenHeChat"
                        val body = (args["body"] as? String) ?: ""
                        val convId = (args["conversationId"] as? Number)?.toLong() ?: 0L
                        val msgId = (args["messageId"] as? Number)?.toLong() ?: 0L
                        if (body.isNotBlank()) {
                            UnreadJob.notifyMessage(this, msgId, title, body, convId)
                        }
                    } else if (args is String && args.isNotBlank()) {
                        UnreadJob.notify(this, args)
                    }
                    result.success(null)
                }
                "startCall" -> {
                    val config = JSONObject(method.arguments as String)
                    call?.close()
                    call = CallWindow(this, config) { payload ->
                        ch.invokeMethod("signal", payload)
                    }
                    result.success(null)
                }
                "signal" -> {
                    call?.receive(method.arguments as String)
                    result.success(null)
                }
                "closeCall" -> {
                    call?.close()
                    call = null
                    result.success(null)
                }
                "getUpdateState" -> {
                    val version = method.argument<String>("version") ?: ""
                    val sha = method.argument<String>("sha256") ?: ""
                    worker.execute {
                        val st = UpdateDownloadService.inspectState(this, version, sha)
                        val enriched = HashMap(st).apply {
                            put("canInstall", canInstallPackages())
                        }
                        runOnUiThread {
                            if (st["viaDm"] == true && (st["state"] == "downloading" || st["state"] == "paused")) {
                                startDmPolling(version, sha)
                            }
                            result.success(enriched)
                        }
                    }
                }
                "downloadUpdate" -> {
                    val url = method.argument<String>("url") ?: ""
                    val sha = method.argument<String>("sha256") ?: ""
                    val version = method.argument<String>("version") ?: ""
                    val proxy = method.argument<String>("proxy") ?: ""
                    val preferFallback = method.argument<Boolean>("preferFallback") == true
                    if (!url.startsWith("https://") || !sha.matches(Regex("^[0-9a-fA-F]{64}$"))
                        || !version.matches(Regex("^[0-9]+\\.[0-9]+\\.[0-9]+(?:-[0-9A-Za-z.-]+)?$"))) {
                        result.error("update", "更新参数无效", null)
                        return@setMethodCallHandler
                    }
                    worker.execute {
                        val cached = UpdateDownloadService.findVerifiedApk(this, version, sha.lowercase())
                        if (cached != null) {
                            runOnUiThread { result.success(launchApkInstaller(cached)) }
                            return@execute
                        }
                        // 无代理优先使用 Android 系统 DownloadManager，切出应用绝对不会中断下载；
                        // 若用户从系统暂停态手动点击「继续下载」(preferFallback=true)，切换至本应用 Range 续传通道。
                        var startedByDm = false
                        if (proxy.isBlank() && !preferFallback) {
                            startedByDm = try {
                                UpdateDownloadService.startOrAttachSystemDownload(this, url, sha, version)
                            } catch (_: Exception) {
                                false
                            }
                        } else if (preferFallback) {
                            UpdateDownloadService.cancelSystemDownload(this)
                        }
                        runOnUiThread {
                            if (startedByDm) {
                                startDmPolling(version, sha)
                                result.success("downloading")
                            } else {
                                stopDmPolling()
                                try {
                                    UpdateDownloadService.startFallbackService(this, url, sha, version, proxy)
                                    result.success("downloading")
                                } catch (ex: Exception) {
                                    result.error("update", "无法启动下载服务：${ex.message ?: "请重试"}", null)
                                }
                            }
                        }
                    }
                }
                "installCachedUpdate" -> {
                    val version = method.argument<String>("version") ?: ""
                    val sha = method.argument<String>("sha256") ?: ""
                    worker.execute {
                        val cached = UpdateDownloadService.findVerifiedApk(this, version, sha.lowercase())
                        runOnUiThread {
                            if (cached == null) {
                                result.success("missing")
                            } else {
                                result.success(launchApkInstaller(cached))
                            }
                        }
                    }
                }
                "captureMedia" -> {
                    captureResult?.success(null)
                    captureResult = result
                    try {
                        @Suppress("DEPRECATION")
                        startActivityForResult(Intent(this, CameraCaptureActivity::class.java), REQ_CAPTURE)
                    } catch (ex: Exception) {
                        captureResult = null
                        result.error("camera", "无法启动相机：${ex.message ?: "请重试"}", null)
                    }
                }
                "scanQrCode" -> {
                    qrScanResult?.success(null)
                    qrScanResult = result
                    try {
                        @Suppress("DEPRECATION")
                        startActivityForResult(Intent(this, QrScanActivity::class.java), REQ_QR_SCAN)
                    } catch (ex: Exception) {
                        qrScanResult = null
                        result.error("qr", "无法启动扫一扫：${ex.message ?: "请重试"}", null)
                    }
                }
                "playVideo" -> {
                    val url = method.argument<String>("url") ?: ""
                    val title = method.argument<String>("title") ?: "视频播放"
                    if (url.isBlank()) {
                        result.error("video", "视频地址为空", null)
                    } else {
                        try {
                            val intent = Intent(this, VideoPlayerActivity::class.java).apply {
                                putExtra("url", url)
                                putExtra("title", title)
                            }
                            startActivity(intent)
                            result.success(true)
                        } catch (ex: Exception) {
                            result.error("video", "无法打开视频播放器：${ex.message ?: ""}", null)
                        }
                    }
                }
                "inspectVideo" -> {
                    val path = method.argument<String>("path") ?: ""
                    mediaWorker.execute {
                        val info = inspectLocalVideo(path)
                        runOnUiThread { result.success(info) }
                    }
                }
                "videoThumb" -> {
                    val url = method.argument<String>("url") ?: ""
                    mediaWorker.execute {
                        val thumbPath = extractVideoThumb(url)
                        runOnUiThread { result.success(thumbPath) }
                    }
                }
                "compressLargeImage" -> {
                    val path = method.argument<String>("path") ?: ""
                    val maxDim = method.argument<Int>("maxDim") ?: 3200
                    val quality = method.argument<Int>("quality") ?: 92
                    mediaWorker.execute {
                        val outPath = compressLargeImageFile(path, maxDim, quality)
                        runOnUiThread { result.success(outPath) }
                    }
                }
                "startVoiceRecord" -> {
                    if (Build.VERSION.SDK_INT >= 23 &&
                        checkSelfPermission(Manifest.permission.RECORD_AUDIO) != android.content.pm.PackageManager.PERMISSION_GRANTED
                    ) {
                        requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), REQ_VOICE_PERM)
                        result.success(mapOf("started" to false, "needsPermission" to true))
                    } else {
                        try {
                            val res = voiceHelper?.startRecording() ?: mapOf("started" to false)
                            result.success(res)
                        } catch (ex: Exception) {
                            result.error("voice", "无法开始录音：${ex.message ?: "请检查麦克风权限"}", null)
                        }
                    }
                }
                "voiceAmplitude" -> {
                    result.success(voiceHelper?.currentAmplitude() ?: 0.0)
                }
                "stopVoiceRecord" -> {
                    val cancel = method.argument<Boolean>("cancel") == true
                    result.success(voiceHelper?.stopRecording(cancel) ?: mapOf("cancelled" to true))
                }
                "playVoice" -> {
                    val url = method.argument<String>("url") ?: ""
                    val id = method.argument<String>("id") ?: ""
                    if (url.isBlank() || id.isBlank()) {
                        result.error("voice", "语音参数无效", null)
                    } else {
                        voiceHelper?.playVoice(url, id)
                        result.success(true)
                    }
                }
                "stopVoicePlay" -> {
                    voiceHelper?.stopPlayback()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun canInstallPackages(): Boolean {
        return Build.VERSION.SDK_INT < Build.VERSION_CODES.O || packageManager.canRequestPackageInstalls()
    }

    private fun launchApkInstaller(apk: File): String {
        val now = System.currentTimeMillis()
        if (!canInstallPackages()) {
            val alreadyPrompted = pendingInstallApk != null && (now - lastInstallLaunchAt < 2500L)
            pendingInstallApk = apk
            if (!alreadyPrompted) {
                lastInstallLaunchAt = now
                try {
                    startActivityForResult(
                        Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName")),
                        REQ_INSTALL_PERM
                    )
                } catch (_: Exception) {}
            }
            return "need_permission"
        }
        pendingInstallApk = null
        if (now - lastInstallLaunchAt < 2500L) {
            return "installing"
        }
        lastInstallLaunchAt = now
        return try {
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", apk)
            val install = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(install)
            "installing"
        } catch (_: Exception) {
            lastInstallLaunchAt = 0L
            "install_error"
        }
    }

    @SuppressLint("BatteryLife")
    private fun requestIgnoreBatteryOptimizations() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return
        if (UnreadJob.isIgnoringBatteryOptimizations(this)) return
        try {
            startActivity(
                Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:$packageName"))
            )
        } catch (_: Exception) {
            try {
                startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
            } catch (_: Exception) {}
        }
    }

    private fun oemBackgroundHint(): String {
        val brand = "${Build.MANUFACTURER} ${Build.BRAND}".lowercase()
        return when {
            brand.contains("honor") || brand.contains("huawei") ->
                "关闭「自动管理」，开启「允许自启动」与「允许后台活动」"
            brand.contains("xiaomi") || brand.contains("redmi") || brand.contains("poco") ->
                "省电策略设为「无限制」，并开启「自启动」"
            brand.contains("oppo") || brand.contains("oneplus") || brand.contains("realme") ->
                "开启「允许自启动」与「允许完全后台行为」"
            brand.contains("vivo") || brand.contains("iqoo") ->
                "开启「允许自启动」与「允许后台高耗电」"
            else ->
                "电池设为「不受限制」，允许后台运行"
        }
    }

    private fun openOemBackgroundSettings() {
        val brand = "${Build.MANUFACTURER} ${Build.BRAND}".lowercase()
        val candidates = mutableListOf<Intent>()
        when {
            brand.contains("honor") -> {
                candidates += Intent().setComponent(ComponentName("com.hihonor.systemmanager", "com.hihonor.systemmanager.startupmgr.ui.StartupNormalAppListActivity"))
                candidates += Intent().setComponent(ComponentName("com.hihonor.systemmanager", "com.hihonor.systemmanager.appcontrol.activity.StartupAppControlActivity"))
                candidates += Intent().setComponent(ComponentName("com.huawei.systemmanager", "com.huawei.systemmanager.startupmgr.ui.StartupNormalAppListActivity"))
                candidates += Intent().setComponent(ComponentName("com.huawei.systemmanager", "com.huawei.systemmanager.appcontrol.activity.StartupAppControlActivity"))
                candidates += Intent().setComponent(ComponentName("com.huawei.systemmanager", "com.huawei.systemmanager.optimize.process.ProtectActivity"))
            }
            brand.contains("huawei") -> {
                candidates += Intent().setComponent(ComponentName("com.huawei.systemmanager", "com.huawei.systemmanager.startupmgr.ui.StartupNormalAppListActivity"))
                candidates += Intent().setComponent(ComponentName("com.huawei.systemmanager", "com.huawei.systemmanager.appcontrol.activity.StartupAppControlActivity"))
                candidates += Intent().setComponent(ComponentName("com.huawei.systemmanager", "com.huawei.systemmanager.optimize.process.ProtectActivity"))
            }
            brand.contains("xiaomi") || brand.contains("redmi") || brand.contains("poco") -> {
                candidates += Intent().setComponent(ComponentName("com.miui.powerkeeper", "com.miui.powerkeeper.ui.HiddenAppsConfigActivity")).apply {
                    putExtra("package_name", packageName)
                    putExtra("package_label", "WenHeChat")
                }
                candidates += Intent().setComponent(ComponentName("com.miui.securitycenter", "com.miui.permcenter.autostart.AutoStartManagementActivity"))
            }
            brand.contains("oppo") || brand.contains("oneplus") || brand.contains("realme") -> {
                candidates += Intent().setComponent(ComponentName("com.coloros.safecenter", "com.coloros.safecenter.startupapp.StartupAppListActivity"))
                candidates += Intent().setComponent(ComponentName("com.oplus.safecenter", "com.oplus.safecenter.startupapp.StartupAppListActivity"))
                candidates += Intent().setComponent(ComponentName("com.coloros.oppoguardelf", "com.coloros.powermanager.fuelgaue.PowerUsageModelActivity"))
            }
            brand.contains("vivo") || brand.contains("iqoo") -> {
                candidates += Intent().setComponent(ComponentName("com.iqoo.powersaving", "com.iqoo.powersaving.PowerSavingManagerActivity"))
                candidates += Intent().setComponent(ComponentName("com.vivo.permissionmanager", "com.vivo.permissionmanager.activity.BgStartUpManagerActivity"))
            }
        }
        candidates += Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName"))

        for (intent in candidates) {
            try {
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                startActivity(intent)
                return
            } catch (_: Exception) {}
        }
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, grants: IntArray) {
        super.onRequestPermissionsResult(code, permissions, grants)
        if (code == REQ_CALL_PERM) call?.permissionsResult()
        if (code == REQ_NOTIF_PERM) {
            val creds = UnreadJob.readCreds(this)
            if (creds.alerts) {
                ChatNotifyService.sync(this, true)
            }
        }
    }

    override fun onActivityResult(code: Int, status: Int, data: Intent?) {
        if (code == REQ_INSTALL_PERM) {
            val pending = pendingInstallApk
            if (pending != null && pending.isFile && canInstallPackages()) {
                pendingInstallApk = null
                launchApkInstaller(pending)
            }
            return
        }
        if (code == REQ_CAPTURE) {
            val cb = captureResult
            captureResult = null
            if (cb != null) {
                if (status == Activity.RESULT_OK && data != null) {
                    cb.success(
                        mapOf(
                            "kind" to (data.getStringExtra("kind") ?: ""),
                            "path" to (data.getStringExtra("path") ?: ""),
                            "original" to data.getBooleanExtra("original", false),
                            "durationSec" to data.getIntExtra("durationSec", 0)
                        )
                    )
                } else {
                    cb.success(null)
                }
            }
            return
        }
        if (code == REQ_QR_SCAN) {
            val cb = qrScanResult
            qrScanResult = null
            if (cb != null) {
                if (status == Activity.RESULT_OK && data != null) {
                    cb.success(
                        mapOf(
                            "text" to (data.getStringExtra("text") ?: ""),
                            "format" to (data.getStringExtra("format") ?: "QR_CODE")
                        )
                    )
                } else {
                    cb.success(null)
                }
            }
            return
        }
        if (code != REQ_FILE) return super.onActivityResult(code, status, data)
        val result = picker ?: return
        val bytes = saveBytes
        picker = null
        saveBytes = null
        val uri = data?.data
        if (status != Activity.RESULT_OK || uri == null || uri.scheme != "content") {
            result.success(null)
            return
        }
        worker.execute {
            try {
                val value: Any = if (bytes == null) readFile(uri) else {
                    requireNotNull(contentResolver.openOutputStream(uri, "wt")).use { it.write(bytes) }
                    true
                }
                runOnUiThread { result.success(value) }
            } catch (ex: Exception) {
                val message = if (ex is SizeLimit) "请选择 1 字节至 20 MB 的文件" else "读写文件失败"
                runOnUiThread { result.error("file", message, null) }
            }
        }
    }

    private class SizeLimit : Exception()

    private fun readFile(uri: Uri): Map<String, Any> {
        val name = contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { if (it.moveToFirst()) it.getString(0) else null } ?: "attachment.bin"
        val output = ByteArrayOutputStream()
        requireNotNull(contentResolver.openInputStream(uri)).use { input ->
            val buf = ByteArray(65536)
            while (true) {
                val n = input.read(buf)
                if (n < 0) break
                if (n + output.size() > 20 * 1024 * 1024) throw SizeLimit()
                output.write(buf, 0, n)
            }
        }
        if (output.size() == 0) throw SizeLimit()
        return mapOf("name" to name, "bytes" to output.toByteArray())
    }

    private fun sha256Short(input: String): String {
        val md = MessageDigest.getInstance("SHA-256")
        return md.digest(input.toByteArray(Charsets.UTF_8)).joinToString("") { "%02x".format(it) }.take(24)
    }

    private fun saveThumbBitmap(bmp: Bitmap, key: String): String? {
        return try {
            val dir = File(cacheDir, "vthumbs").apply { mkdirs() }
            val out = File(dir, "$key.jpg")
            val maxEdge = 640
            val w = bmp.width
            val h = bmp.height
            val scaled = if (w > maxEdge || h > maxEdge) {
                val ratio = maxEdge.toFloat() / maxOf(w, h).toFloat()
                Bitmap.createScaledBitmap(bmp, maxOf(1, (w * ratio).toInt()), maxOf(1, (h * ratio).toInt()), true)
            } else bmp
            FileOutputStream(out).use { fos ->
                scaled.compress(Bitmap.CompressFormat.JPEG, 88, fos)
            }
            if (scaled !== bmp) scaled.recycle()
            out.absolutePath
        } catch (_: Exception) {
            null
        }
    }

    private fun inspectLocalVideo(path: String): Map<String, Any?> {
        val f = File(path)
        if (!f.isFile) return mapOf("durationSec" to 0, "sizeBytes" to 0L, "thumbPath" to null)
        val retriever = MediaMetadataRetriever()
        return try {
            retriever.setDataSource(path)
            val durMs = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L
            val rawW = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toIntOrNull() ?: 0
            val rawH = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull() ?: 0
            val rot = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull() ?: 0
            val w = if (rot == 90 || rot == 270) rawH else rawW
            val h = if (rot == 90 || rot == 270) rawW else rawH
            val frame = retriever.getFrameAtTime(0, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
            val thumbPath = frame?.let {
                val p = saveThumbBitmap(it, "local_${sha256Short("${f.absolutePath}|${f.length()}")}")
                it.recycle()
                p
            }
            mapOf(
                "durationSec" to ((durMs + 499L) / 1000L).toInt().coerceAtLeast(if (durMs > 0) 1 else 0),
                "durationMs" to durMs,
                "width" to w,
                "height" to h,
                "sizeBytes" to f.length(),
                "thumbPath" to thumbPath
            )
        } catch (_: Exception) {
            mapOf("durationSec" to 0, "sizeBytes" to f.length(), "thumbPath" to null)
        } finally {
            try { retriever.release() } catch (_: Exception) {}
        }
    }

    private fun extractVideoThumb(url: String): String? {
        if (url.isBlank()) return null
        val dir = File(cacheDir, "vthumbs").apply { mkdirs() }
        val key = sha256Short(url)
        val cached = File(dir, "$key.jpg")
        if (cached.isFile && cached.length() > 100L) return cached.absolutePath
        val retriever = MediaMetadataRetriever()
        return try {
            val isRemote = url.startsWith("http://", ignoreCase = true) || url.startsWith("https://", ignoreCase = true)
            if (isRemote) {
                val localVid = VideoPlayerActivity.cacheFileForUrl(this, url)
                if (localVid.isFile && localVid.length() > 1024L) {
                    retriever.setDataSource(localVid.absolutePath)
                } else {
                    retriever.setDataSource(url, HashMap())
                }
            } else {
                retriever.setDataSource(url)
            }
            val frame = retriever.getFrameAtTime(0, MediaMetadataRetriever.OPTION_CLOSEST_SYNC) ?: return null
            val p = saveThumbBitmap(frame, key)
            frame.recycle()
            p
        } catch (_: Exception) {
            null
        } finally {
            try { retriever.release() } catch (_: Exception) {}
        }
    }

    private fun compressLargeImageFile(path: String, maxDim: Int, quality: Int): String? {
        return try {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(path, bounds)
            if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
            var sample = 1
            while ((bounds.outWidth / sample) > maxDim * 2 || (bounds.outHeight / sample) > maxDim * 2) {
                sample *= 2
            }
            val opts = BitmapFactory.Options().apply { inSampleSize = sample }
            val raw = BitmapFactory.decodeFile(path, opts) ?: return null
            val scale = minOf(1f, maxDim.toFloat() / maxOf(raw.width, raw.height).toFloat())
            val bmp = if (scale < 0.99f) {
                Bitmap.createScaledBitmap(raw, maxOf(1, (raw.width * scale).toInt()), maxOf(1, (raw.height * scale).toInt()), true)
            } else raw
            val out = File(cacheDir, "chat_hd_${System.currentTimeMillis()}.jpg")
            FileOutputStream(out).use { fos ->
                bmp.compress(Bitmap.CompressFormat.JPEG, quality.coerceIn(75, 98), fos)
            }
            if (bmp !== raw) bmp.recycle()
            raw.recycle()
            out.absolutePath
        } catch (_: Exception) {
            null
        }
    }

    override fun onDestroy() {
        stopDmPolling()
        dmReceiver?.let { try { unregisterReceiver(it) } catch (_: Exception) {} }
        dmReceiver = null
        UpdateDownloadService.setListener(null)
        voiceHelper?.release()
        voiceHelper = null
        channel = null
        call?.close()
        worker.shutdown()
        mediaWorker.shutdown()
        super.onDestroy()
    }
}
