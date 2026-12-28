package com.wenheblue.chat_app

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors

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

    override fun onDestroy() {
        call?.close()
        worker.shutdown()
        super.onDestroy()
    }
}
