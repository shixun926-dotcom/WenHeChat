package com.wenheblue.chat_app

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.URL
import java.security.MessageDigest
import java.util.concurrent.Executors
import javax.net.ssl.HttpsURLConnection

class MainActivity : FlutterActivity() {
    private val worker = Executors.newSingleThreadExecutor()
    private var picker: MethodChannel.Result? = null
    private var saveBytes: ByteArray? = null
    private var call: CallWindow? = null

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "wenhe/chat")
        channel.setMethodCallHandler { method, result ->
            when (method.method) {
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
                        startActivityForResult(intent, 825)
                    } catch (e: Exception) {
                        saveBytes = null
                        picker = null
                        result.error("picker", "设备没有可用的文件管理器", null)
                    }
                }
                "notifications" -> {
                    val enabled = method.arguments == true
                    UnreadJob.schedule(this, enabled)
                    if (enabled && Build.VERSION.SDK_INT >= 33 &&
                        checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != 0) {
                        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 826)
                    }
                    result.success(null)
                }
                "notify" -> {
                    UnreadJob.notify(this, method.arguments as String)
                    result.success(null)
                }
                "startCall" -> {
                    val config = JSONObject(method.arguments as String)
                    call?.close()
                    call = CallWindow(this, config) { payload ->
                        channel.invokeMethod("signal", payload)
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
                "downloadUpdate" -> {
                    val url = method.argument<String>("url") ?: ""
                    val sha = method.argument<String>("sha256") ?: ""
                    val version = method.argument<String>("version") ?: ""
                    val proxy = method.argument<String>("proxy") ?: ""
                    if (!url.startsWith("https://") || !sha.matches(Regex("^[0-9a-fA-F]{64}$"))
                        || !version.matches(Regex("^[0-9]+\\.[0-9]+\\.[0-9]+(?:-[0-9A-Za-z.-]+)?$"))) {
                        result.error("update", "更新参数无效", null)
                        return@setMethodCallHandler
                    }
                    worker.execute {
                        installUpdate(channel, url, sha.lowercase(), version, proxy.trim(), result)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, grants: IntArray) {
        super.onRequestPermissionsResult(code, permissions, grants)
        if (code == 827) call?.permissionsResult()
    }

    override fun onActivityResult(code: Int, status: Int, data: Intent?) {
        if (code != 825) return super.onActivityResult(code, status, data)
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

    private fun installUpdate(channel: MethodChannel, url: String, expectedSha: String,
                              version: String, proxy: String, result: MethodChannel.Result) {
        val dir = File(cacheDir, "updates").apply { mkdirs() }
        val apk = File(dir, "WenHeChat-$version.apk")
        try {
            if (apk.exists()) apk.delete()
            val route = if (proxy.isEmpty()) Proxy.NO_PROXY else {
                val port = proxy.substringAfter(':', "").toIntOrNull()
                    ?: throw IllegalArgumentException("代理端口无效")
                Proxy(Proxy.Type.HTTP, InetSocketAddress(proxy.substringBefore(':'), port))
            }
            val conn = (URL(url).openConnection(route) as HttpsURLConnection).apply {
                connectTimeout = 15000
                readTimeout = 60000
                instanceFollowRedirects = true
                setRequestProperty("User-Agent", "WenHeChat-Android-Updater")
            }
            try {
                if (conn.responseCode !in 200..299) throw IllegalStateException("HTTP ${conn.responseCode}")
                val total = conn.contentLengthLong
                val digest = MessageDigest.getInstance("SHA-256")
                var read = 0L
                var lastPct = -1
                conn.inputStream.use { input ->
                    apk.outputStream().use { out ->
                        val buf = ByteArray(32768)
                        while (true) {
                            val n = input.read(buf)
                            if (n < 0) break
                            out.write(buf, 0, n)
                            digest.update(buf, 0, n)
                            read += n
                            if (total > 0) {
                                val pct = ((read * 100L) / total).toInt().coerceIn(0, 99)
                                if (pct != lastPct && (pct - lastPct >= 2 || pct == 99)) {
                                    lastPct = pct
                                    runOnUiThread { channel.invokeMethod("updateProgress", pct) }
                                }
                            }
                        }
                    }
                }
                val actualSha = digest.digest().joinToString("") { "%02x".format(it) }
                if (actualSha != expectedSha) {
                    apk.delete()
                    runOnUiThread { result.error("update", "安装包 SHA-256 校验失败，已放弃安装", null) }
                    return
                }
            } finally {
                conn.disconnect()
            }
            runOnUiThread {
                channel.invokeMethod("updateProgress", 100)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !packageManager.canRequestPackageInstalls()) {
                    try {
                        startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName")))
                    } catch (_: Exception) {}
                    result.error("permission", "请先允许「安装未知应用」权限后重试安装", null)
                    return@runOnUiThread
                }
                try {
                    val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", apk)
                    val install = Intent(Intent.ACTION_VIEW).apply {
                        setDataAndType(uri, "application/vnd.android.package-archive")
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                    }
                    startActivity(install)
                    result.success(true)
                } catch (ex: Exception) {
                    result.error("install", "无法调起系统安装器：${ex.message ?: "请手动安装"}", null)
                }
            }
        } catch (ex: Exception) {
            if (apk.exists()) apk.delete()
            runOnUiThread { result.error("update", "下载更新失败：${ex.message ?: "请检查网络"}", null) }
        }
    }

    override fun onDestroy() {
        call?.close()
        worker.shutdown()
        super.onDestroy()
    }
}
