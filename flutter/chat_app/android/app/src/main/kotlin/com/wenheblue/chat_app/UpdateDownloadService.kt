package com.wenheblue.chat_app

import android.app.DownloadManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.net.URL
import java.security.MessageDigest
import java.util.concurrent.Executors
import javax.net.ssl.HttpsURLConnection

/**
 * 双层抗切换应用更新下载引擎：
 * 1. 直连默认走 Android 系统 DownloadManager（运行在系统下载进程，切到任何软件/锁屏均不会中断，系统原生续传）。
 * 2. 若配置了自定义 HTTP 代理或系统 DownloadManager 不可用，则降级至本前台服务 + .part HTTP Range 断点续传；
 *    切后台若被 ROM 限制网络则自动暂停保留已下进度，返回应用或点击「继续下载」从断点无缝续传，绝不重头下载。
 * 3. 已通过 SHA-256 校验的 APK 长期缓存在应用私有目录，授完安装权限返回直接复用安装。
 */
class UpdateDownloadService : Service() {

    companion object {
        private const val CHANNEL_ID = "updates_v1"
        private const val NOTIF_ID = 5201
        private const val NOTIF_DONE_ID = 5202
        private const val UPDATE_PREFS = "wenhe_update"

        const val EXTRA_URL = "url"
        const val EXTRA_SHA = "sha256"
        const val EXTRA_VERSION = "version"
        const val EXTRA_PROXY = "proxy"

        private val mainHandler = Handler(Looper.getMainLooper())
        private val lock = Any()

        @Volatile var state: String = "idle" // idle | downloading | paused | ready | error
        @Volatile var activeVersion: String = ""
        @Volatile var activeSha: String = ""
        @Volatile var progress: Int = 0
        @Volatile var downloadedBytes: Long = 0L
        @Volatile var totalBytes: Long = 0L
        @Volatile var lastError: String? = null
        @Volatile var readyApkPath: String? = null

        private var listener: ((Map<String, Any?>) -> Unit)? = null

        fun setListener(cb: ((Map<String, Any?>) -> Unit)?) {
            synchronized(lock) { listener = cb }
        }

        fun emitPayload(payload: Map<String, Any?>) {
            mainHandler.post {
                val cb = synchronized(lock) { listener }
                cb?.invoke(payload)
            }
        }

        private fun emit() {
            emitPayload(
                mapOf(
                    "state" to state,
                    "progress" to progress,
                    "downloadedBytes" to downloadedBytes,
                    "totalBytes" to totalBytes,
                    "version" to activeVersion,
                    "error" to lastError,
                    "cached" to (state == "ready"),
                )
            )
        }

        fun cacheUpdatesDir(context: Context): File = File(context.cacheDir, "updates").apply { mkdirs() }

        fun extUpdatesDir(context: Context): File? {
            val base = context.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS) ?: return null
            return File(base, "updates").apply { mkdirs() }
        }

        fun sha256Of(file: File): String {
            val digest = MessageDigest.getInstance("SHA-256")
            FileInputStream(file).use { input ->
                val buf = ByteArray(65536)
                while (true) {
                    val n = input.read(buf)
                    if (n < 0) break
                    digest.update(buf, 0, n)
                }
            }
            return digest.digest().joinToString("") { "%02x".format(it) }
        }

        fun findVerifiedApk(context: Context, version: String, expectedSha: String): File? {
            if (!version.matches(Regex("^[0-9]+\\.[0-9]+\\.[0-9]+(?:-[0-9A-Za-z.-]+)?$"))) return null
            if (!expectedSha.matches(Regex("^[0-9a-fA-F]{64}$"))) return null
            val name = "WenHeChat-$version.apk"
            val candidates = listOfNotNull(
                extUpdatesDir(context)?.let { File(it, name) },
                File(cacheUpdatesDir(context), name),
            )
            for (apk in candidates) {
                if (apk.isFile && apk.length() > 0L) {
                    try {
                        if (sha256Of(apk).equals(expectedSha, ignoreCase = true)) {
                            readyApkPath = apk.absolutePath
                            return apk
                        }
                    } catch (_: Exception) {}
                }
            }
            return null
        }

        fun cleanupOldApks(context: Context, keepVersion: String) {
            val keepApk = "WenHeChat-$keepVersion.apk"
            val keepPart = "$keepApk.part"
            listOfNotNull(cacheUpdatesDir(context), extUpdatesDir(context)).forEach { dir ->
                dir.listFiles()?.forEach { file ->
                    if (file.name != keepApk && file.name != keepPart) {
                        try { file.delete() } catch (_: Exception) {}
                    }
                }
            }
        }

        /** 查询系统 DownloadManager 任务或本地断点/缓存状态，保证切回应用永不丢进度。 */
        fun inspectState(context: Context, version: String, sha256: String): Map<String, Any?> {
            val cleanSha = sha256.lowercase()
            // 1. 优先检查已有完整校验包
            val verified = findVerifiedApk(context, version, cleanSha)
            if (verified != null) {
                return mapOf(
                    "state" to "ready",
                    "progress" to 100,
                    "downloadedBytes" to verified.length(),
                    "totalBytes" to verified.length(),
                    "version" to version,
                    "error" to null,
                    "cached" to true,
                )
            }

            // 2. 检查系统 DownloadManager 任务
            val dmStatus = querySystemDownload(context, version, cleanSha)
            if (dmStatus != null) return dmStatus

            // 3. 检查前台降级下载服务或 .part 断点文件
            val part = File(cacheUpdatesDir(context), "WenHeChat-$version.apk.part")
            val partSize = if (part.isFile) part.length() else 0L
            if (state == "downloading" && activeVersion == version) {
                return mapOf(
                    "state" to "downloading",
                    "progress" to progress,
                    "downloadedBytes" to maxOf(downloadedBytes, partSize),
                    "totalBytes" to totalBytes,
                    "version" to version,
                    "error" to null,
                    "cached" to false,
                )
            }
            if (partSize > 0L) {
                val pct = if (totalBytes > 0L) ((partSize * 100L) / totalBytes).toInt().coerceIn(1, 99) else progress
                return mapOf(
                    "state" to if (state == "error") "error" else "paused",
                    "progress" to pct,
                    "downloadedBytes" to partSize,
                    "totalBytes" to totalBytes,
                    "version" to version,
                    "error" to lastError,
                    "cached" to false,
                )
            }
            return mapOf(
                "state" to "idle",
                "progress" to 0,
                "downloadedBytes" to 0L,
                "totalBytes" to 0L,
                "version" to version,
                "error" to if (activeVersion == version) lastError else null,
                "cached" to false,
            )
        }

        fun querySystemDownload(context: Context, version: String, expectedSha: String): Map<String, Any?>? {
            val prefs = context.getSharedPreferences(UPDATE_PREFS, Context.MODE_PRIVATE)
            val dmId = prefs.getLong("dmId", -1L)
            val dmVer = prefs.getString("dmVersion", "") ?: ""
            val dmSha = prefs.getString("dmSha", "") ?: ""
            val dmPath = prefs.getString("dmPath", "") ?: ""
            if (dmId <= 0L || dmVer != version || !dmSha.equals(expectedSha, ignoreCase = true)) return null
            val dm = context.getSystemService(DownloadManager::class.java) ?: return null
            val cursor = try {
                dm.query(DownloadManager.Query().setFilterById(dmId))
            } catch (_: Exception) {
                return null
            } ?: return null
            cursor.use { c ->
                if (!c.moveToFirst()) {
                    clearSystemDownload(context)
                    return null
                }
                val st = c.getInt(c.getColumnIndexOrThrow(DownloadManager.COLUMN_STATUS))
                val dl = c.getLong(c.getColumnIndexOrThrow(DownloadManager.COLUMN_BYTES_DOWNLOADED_SO_FAR)).coerceAtLeast(0L)
                val tot = c.getLong(c.getColumnIndexOrThrow(DownloadManager.COLUMN_TOTAL_SIZE_BYTES)).coerceAtLeast(0L)
                val pct = if (tot > 0L) ((dl * 100L) / tot).toInt().coerceIn(0, 99) else 0
                return when (st) {
                    DownloadManager.STATUS_RUNNING, DownloadManager.STATUS_PENDING -> mapOf(
                        "state" to "downloading",
                        "progress" to pct,
                        "downloadedBytes" to dl,
                        "totalBytes" to tot,
                        "version" to version,
                        "error" to null,
                        "cached" to false,
                        "viaDm" to true,
                    )
                    DownloadManager.STATUS_PAUSED -> mapOf(
                        "state" to "paused",
                        "progress" to pct,
                        "downloadedBytes" to dl,
                        "totalBytes" to tot,
                        "version" to version,
                        "error" to null,
                        "cached" to false,
                        "viaDm" to true,
                    )
                    DownloadManager.STATUS_SUCCESSFUL -> {
                        val file = File(dmPath)
                        if (file.isFile && sha256Of(file).equals(expectedSha, ignoreCase = true)) {
                            readyApkPath = file.absolutePath
                            clearSystemDownload(context)
                            mapOf(
                                "state" to "ready",
                                "progress" to 100,
                                "downloadedBytes" to file.length(),
                                "totalBytes" to file.length(),
                                "version" to version,
                                "error" to null,
                                "cached" to true,
                            )
                        } else {
                            try { file.delete() } catch (_: Exception) {}
                            clearSystemDownload(context)
                            mapOf(
                                "state" to "error",
                                "progress" to 0,
                                "downloadedBytes" to 0L,
                                "totalBytes" to 0L,
                                "version" to version,
                                "error" to "安装包 SHA-256 校验失败，请重试",
                                "cached" to false,
                            )
                        }
                    }
                    DownloadManager.STATUS_FAILED -> {
                        val dmUrl = prefs.getString("dmUrl", "") ?: ""
                        clearSystemDownload(context)
                        mapOf(
                            "state" to "error",
                            "progress" to pct,
                            "downloadedBytes" to 0L,
                            "totalBytes" to tot,
                            "version" to version,
                            "error" to "系统下载中断，正在切换续传通道",
                            "cached" to false,
                            "dmFailed" to true,
                            "dmUrl" to dmUrl,
                        )
                    }
                    else -> {
                        clearSystemDownload(context)
                        null
                    }
                }
            }
        }

        fun clearSystemDownload(context: Context) {
            context.getSharedPreferences(UPDATE_PREFS, Context.MODE_PRIVATE).edit()
                .remove("dmId")
                .remove("dmVersion")
                .remove("dmSha")
                .remove("dmPath")
                .remove("dmUrl")
                .apply()
        }

        fun cancelSystemDownload(context: Context) {
            val prefs = context.getSharedPreferences(UPDATE_PREFS, Context.MODE_PRIVATE)
            val oldId = prefs.getLong("dmId", -1L)
            if (oldId > 0L) {
                try {
                    context.getSystemService(DownloadManager::class.java)?.remove(oldId)
                } catch (_: Exception) {}
            }
            clearSystemDownload(context)
        }

        /** 优先走系统 DownloadManager（无代理时），返回 true 表示已交由系统下载器托管。 */
        fun startOrAttachSystemDownload(
            context: Context,
            url: String,
            sha256: String,
            version: String,
        ): Boolean {
            val dm = context.getSystemService(DownloadManager::class.java) ?: return false
            val dir = extUpdatesDir(context) ?: return false
            val cleanSha = sha256.lowercase()
            val prefs = context.getSharedPreferences(UPDATE_PREFS, Context.MODE_PRIVATE)
            val prevUrl = prefs.getString("dmUrl", "") ?: ""

            // 若同一版本同一地址已在系统下载队列中运行，直接复用（绝不重复新建下载）
            if (prevUrl == url) {
                val existing = querySystemDownload(context, version, cleanSha)
                if (existing != null && (existing["state"] == "downloading" || existing["state"] == "ready")) {
                    emitPayload(existing)
                    return true
                }
            }

            // 清理其他旧版本或失效残余文件
            cleanupOldApks(context, version)
            val dest = File(dir, "WenHeChat-$version.apk")
            if (dest.exists()) dest.delete()

            val oldId = prefs.getLong("dmId", -1L)
            if (oldId > 0L) {
                try { dm.remove(oldId) } catch (_: Exception) {}
            }

            val req = DownloadManager.Request(Uri.parse(url))
                .setTitle("WenHeChat v$version")
                .setDescription("正在下载更新包")
                .setMimeType("application/vnd.android.package-archive")
                .setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED)
                .setAllowedOverMetered(true)
                .setAllowedOverRoaming(true)
                .setDestinationInExternalFilesDir(
                    context,
                    Environment.DIRECTORY_DOWNLOADS,
                    "updates/WenHeChat-$version.apk"
                )
            val id = dm.enqueue(req)
            prefs.edit()
                .putLong("dmId", id)
                .putString("dmVersion", version)
                .putString("dmSha", cleanSha)
                .putString("dmPath", dest.absolutePath)
                .putString("dmUrl", url)
                .apply()
            emitPayload(
                mapOf(
                    "state" to "downloading",
                    "progress" to 0,
                    "downloadedBytes" to 0L,
                    "totalBytes" to 0L,
                    "version" to version,
                    "error" to null,
                    "cached" to false,
                    "viaDm" to true,
                )
            )
            return true
        }

        fun postReadyNotification(context: Context, version: String) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val mgr = context.getSystemService(NotificationManager::class.java)
                val ch = NotificationChannel(CHANNEL_ID, "应用更新下载", NotificationManager.IMPORTANCE_LOW).apply {
                    setShowBadge(false)
                    enableVibration(false)
                    setSound(null, null)
                }
                mgr.createNotificationChannel(ch)
            }
            val mgr = context.getSystemService(NotificationManager::class.java)
            val open = PendingIntent.getActivity(
                context, NOTIF_DONE_ID,
                Intent(context, MainActivity::class.java).apply {
                    addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
                    putExtra("installReadyVersion", version)
                },
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            )
            val b = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(context, CHANNEL_ID)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(context)
            }
            mgr.notify(
                NOTIF_DONE_ID,
                b.setContentTitle("WenHeChat v$version 已就绪")
                    .setContentText("点击立即安装更新")
                    .setSmallIcon(android.R.drawable.stat_sys_download_done)
                    .setAutoCancel(true)
                    .setContentIntent(open)
                    .build()
            )
        }

        fun startFallbackService(context: Context, url: String, sha256: String, version: String, proxy: String) {
            val intent = Intent(context, UpdateDownloadService::class.java).apply {
                putExtra(EXTRA_URL, url)
                putExtra(EXTRA_SHA, sha256.lowercase())
                putExtra(EXTRA_VERSION, version)
                putExtra(EXTRA_PROXY, proxy.trim())
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }
    }

    private val worker = Executors.newSingleThreadExecutor()
    @Volatile private var running = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val url = intent?.getStringExtra(EXTRA_URL) ?: ""
        val sha = intent?.getStringExtra(EXTRA_SHA) ?: ""
        val version = intent?.getStringExtra(EXTRA_VERSION) ?: ""
        val proxy = intent?.getStringExtra(EXTRA_PROXY) ?: ""

        if (!url.startsWith("https://") || sha.length != 64 || version.isEmpty()) {
            stopSelf()
            return START_NOT_STICKY
        }

        ensureChannel()
        startAsForeground(buildProgressNotification("正在下载 WenHeChat v$version", progress, progress <= 0))

        synchronized(lock) {
            if (running && activeVersion == version && activeSha == sha) {
                emit()
                return START_NOT_STICKY
            }
            running = true
            state = "downloading"
            activeVersion = version
            activeSha = sha
            lastError = null
        }
        emit()

        worker.execute {
            try {
                downloadWithResume(url, sha, version, proxy)
            } finally {
                synchronized(lock) { running = false }
                stopForegroundCompat()
                stopSelf()
            }
        }
        return START_NOT_STICKY
    }

    private fun startAsForeground(notification: Notification) {
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(NOTIF_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else {
            startForeground(NOTIF_ID, notification)
        }
    }

    private fun stopForegroundCompat() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
    }

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val mgr = getSystemService(NotificationManager::class.java)
            val ch = NotificationChannel(CHANNEL_ID, "应用更新下载", NotificationManager.IMPORTANCE_LOW).apply {
                setShowBadge(false)
                enableVibration(false)
                setSound(null, null)
            }
            mgr.createNotificationChannel(ch)
        }
    }

    private fun buildProgressNotification(text: String, pct: Int, indeterminate: Boolean): Notification {
        val open = PendingIntent.getActivity(
            this, NOTIF_ID,
            Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val b = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        return b.setContentTitle("WenHeChat 更新")
            .setContentText(text)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setProgress(100, pct.coerceIn(0, 100), indeterminate)
            .setContentIntent(open)
            .build()
    }

    private fun postReadyNotification(version: String) {
        postReadyNotification(this, version)
    }

    private fun updateProgressUi(version: String, dl: Long, tot: Long, pct: Int) {
        downloadedBytes = dl
        if (tot > 0L) totalBytes = tot
        progress = pct
        emit()
        try {
            val mgr = getSystemService(NotificationManager::class.java)
            mgr.notify(
                NOTIF_ID,
                buildProgressNotification("正在下载 v$version · $pct%", pct, false)
            )
        } catch (_: Exception) {}
    }

    private fun downloadWithResume(url: String, expectedSha: String, version: String, proxy: String) {
        cleanupOldApks(this, version)
        val dir = cacheUpdatesDir(this)
        val apk = File(dir, "WenHeChat-$version.apk")
        val part = File(dir, "WenHeChat-$version.apk.part")

        if (findVerifiedApk(this, version, expectedSha) != null) {
            state = "ready"
            progress = 100
            lastError = null
            emit()
            return
        }

        val route = try {
            UnreadJob.parseProxy(proxy)
        } catch (ex: Exception) {
            fail("代理设置无效：${ex.message ?: ""}")
            return
        }

        var lastEx: Exception? = null
        val maxAttempts = 5
        for (attempt in 1..maxAttempts) {
            try {
                var existing = if (part.isFile) part.length() else 0L
                val conn = (URL(url).openConnection(route) as HttpsURLConnection).apply {
                    connectTimeout = 20000
                    readTimeout = 45000
                    instanceFollowRedirects = true
                    setRequestProperty("User-Agent", "WenHeChat-Android-Updater")
                    if (existing > 0L) {
                        setRequestProperty("Range", "bytes=$existing-")
                    }
                }
                try {
                    val code = conn.responseCode
                    if (code == 416) {
                        if (part.isFile && sha256Of(part).equals(expectedSha, ignoreCase = true)) {
                            finishDownload(part, apk, version)
                            return
                        }
                        part.delete()
                        existing = 0L
                        continue
                    }
                    if (code !in 200..299) {
                        throw IllegalStateException("HTTP $code")
                    }
                    val append = (code == 206 && existing > 0L)
                    if (!append) existing = 0L
                    val remaining = conn.contentLengthLong
                    val total = if (remaining > 0L) existing + remaining else totalBytes
                    if (total > 0L) totalBytes = total
                    var read = existing
                    var lastPct = if (total > 0L) ((read * 100L) / total).toInt().coerceIn(0, 99) else -1
                    if (lastPct >= 0) updateProgressUi(version, read, total, lastPct)

                    conn.inputStream.use { input ->
                        FileOutputStream(part, append).use { out ->
                            val buf = ByteArray(65536)
                            while (true) {
                                val n = input.read(buf)
                                if (n < 0) break
                                out.write(buf, 0, n)
                                read += n
                                downloadedBytes = read
                                if (total > 0L) {
                                    val pct = ((read * 100L) / total).toInt().coerceIn(0, 99)
                                    if (pct != lastPct && (pct - lastPct >= 2 || pct == 99)) {
                                        lastPct = pct
                                        updateProgressUi(version, read, total, pct)
                                    }
                                }
                            }
                        }
                    }
                } finally {
                    conn.disconnect()
                }

                val actualSha = sha256Of(part)
                if (!actualSha.equals(expectedSha, ignoreCase = true)) {
                    part.delete()
                    downloadedBytes = 0L
                    progress = 0
                    fail("安装包 SHA-256 校验失败，请重试")
                    return
                }
                finishDownload(part, apk, version)
                return
            } catch (ex: Exception) {
                lastEx = ex
                val kept = if (part.isFile) part.length() else 0L
                downloadedBytes = kept
                // 若应用在后台且已下载了部分进度，直接优雅暂停等待切回自动续传，绝不丢弃进度
                if (!ChatNotifyService.activityResumed && kept > 0L) {
                    state = "paused"
                    lastError = null
                    emit()
                    return
                }
                if (attempt < maxAttempts) {
                    try { Thread.sleep(1500L * attempt) } catch (_: InterruptedException) { break }
                }
            }
        }
        // 保留 .part 进度，状态置为 paused，用户点「继续下载」即可从断点继续
        val kept = if (part.isFile) part.length() else 0L
        downloadedBytes = kept
        if (kept > 0L) {
            state = "paused"
            lastError = "网络波动，已保留进度，点击继续下载"
            emit()
        } else {
            fail("下载中断，请检查网络后重试（${lastEx?.message ?: ""}）")
        }
    }

    private fun finishDownload(part: File, apk: File, version: String) {
        if (apk.exists()) apk.delete()
        if (!part.renameTo(apk)) {
            part.copyTo(apk, overwrite = true)
            part.delete()
        }
        state = "ready"
        progress = 100
        downloadedBytes = apk.length()
        totalBytes = apk.length()
        lastError = null
        readyApkPath = apk.absolutePath
        emit()
        postReadyNotification(version)
    }

    private fun fail(message: String) {
        state = "error"
        lastError = message
        emit()
    }

    override fun onDestroy() {
        worker.shutdownNow()
        super.onDestroy()
    }
}
