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
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    companion object {
        private const val REQ_FILE = 825
        private const val REQ_NOTIF_PERM = 826
        private const val REQ_CALL_PERM = 827
        private const val REQ_INSTALL_PERM = 828
    }

    private val worker = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    private var channel: MethodChannel? = null
    private var picker: MethodChannel.Result? = null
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
        if (creds.alerts && creds.token.isNotBlank() && pausedAt > 0L && (now - pausedAt) >= 12_000L) {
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
                        if (token.isBlank()) {
                            UnreadJob.clearNativeCreds(this)
                            ChatNotifyService.stop(this)
                            UnreadJob.schedule(this, false)
                        } else {
                            UnreadJob.saveNativeCreds(this, token, baseUrl, myPid, proxy, alerts)
                            UnreadJob.schedule(this, alerts)
                            ChatNotifyService.sync(this, alerts)
                        }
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
                    result.success(
                        mapOf(
                            "permitted" to UnreadJob.notificationsPermitted(this),
                            "ignoringBattery" to UnreadJob.isIgnoringBatteryOptimizations(this),
                            "serviceRunning" to ChatNotifyService.isRunning,
                            "bgConnected" to ChatNotifyService.wsConnected,
                            "bgFreezeDetected" to ChatNotifyService.bgFreezeDetected,
                            "manufacturer" to (Build.MANUFACTURER ?: ""),
                            "oemHint" to oemBackgroundHint(),
                        )
                    )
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

    override fun onDestroy() {
        stopDmPolling()
        dmReceiver?.let { try { unregisterReceiver(it) } catch (_: Exception) {} }
        dmReceiver = null
        UpdateDownloadService.setListener(null)
        channel = null
        call?.close()
        worker.shutdown()
        super.onDestroy()
    }
}
