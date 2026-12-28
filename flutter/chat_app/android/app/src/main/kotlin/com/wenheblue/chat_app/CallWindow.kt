package com.wenheblue.chat_app

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.app.Dialog
import android.webkit.*
import android.view.WindowManager
import org.json.JSONObject
import java.io.ByteArrayInputStream

/** Only bundled RTC assets run here. The page never receives a site token. */
@SuppressLint("SetJavaScriptEnabled")
class CallWindow(private val activity: Activity, private val config: JSONObject,
                 private val dispatch: (String) -> Unit) {
    private val dialog = Dialog(activity, android.R.style.Theme_Material_NoActionBar_Fullscreen)
    private val web = WebView(activity)
    private val origin = "https://call.invalid"
    private var request: PermissionRequest? = null
    private val queue = mutableListOf(config.toString())
    private var loaded = false
    private var closed = false

    init {
        web.settings.apply {
            javaScriptEnabled = true
            mediaPlaybackRequiresUserGesture = false
            allowFileAccess = false
            allowContentAccess = false
        }
        web.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView, req: WebResourceRequest) = true
            override fun shouldInterceptRequest(view: WebView, req: WebResourceRequest): WebResourceResponse {
                val name = req.url.lastPathSegment
                val mime = mapOf("index.html" to "text/html", "call.js" to "application/javascript",
                    "call.css" to "text/css")[name]
                if (mime == null || req.url.toString() != "$origin/$name") {
                    return WebResourceResponse("text/plain", "utf-8", ByteArrayInputStream(byteArrayOf()))
                }
                return WebResourceResponse(mime, "utf-8", activity.assets.open("rtc/$name"))
            }
        }
        web.webChromeClient = object : WebChromeClient() {
            override fun onPermissionRequest(req: PermissionRequest) {
                val allowed = mutableSetOf(PermissionRequest.RESOURCE_AUDIO_CAPTURE)
                if (config.optBoolean("video")) allowed.add(PermissionRequest.RESOURCE_VIDEO_CAPTURE)
                if (closed || req.origin.toString().trimEnd('/') != origin || !allowed.containsAll(req.resources.toList())) {
                    req.deny()
                    return
                }
                request = req
                val missing = permissions().filter { activity.checkSelfPermission(it) != 0 }
                if (missing.isEmpty()) permissionsResult()
                else activity.requestPermissions(missing.toTypedArray(), 827)
            }
            override fun onPermissionRequestCanceled(req: PermissionRequest) {
                if (req == request) request = null
            }
        }
        web.addJavascriptInterface(object {
            @JavascriptInterface
            fun postMessage(raw: String) {
                activity.runOnUiThread {
                    if (closed) return@runOnUiThread
                    val msg = JSONObject(raw)
                    when (msg.optString("type")) {
                        "ready" -> {
                            loaded = true
                            queue.forEach { receive(it) }
                            queue.clear()
                        }
                        "closed" -> {
                            dispatch(JSONObject().put("type", "closed").put("callId", config.getString("callId")).toString())
                            close()
                        }
                        "call" -> dispatch(raw)
                    }
                }
            }
        }, "AndroidCall")
        dialog.setContentView(web)
        dialog.window?.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        dialog.setOnCancelListener {
            val id = config.getString("callId")
            dispatch(JSONObject().put("type", "call").put("callId", id).put("action", "end").toString())
            dispatch(JSONObject().put("type", "closed").put("callId", id).toString())
            close()
        }
        dialog.show()
        web.loadUrl("$origin/index.html")
    }

    private fun permissions(): List<String> {
        val required = mutableListOf(Manifest.permission.RECORD_AUDIO)
        if (config.optBoolean("video")) required.add(Manifest.permission.CAMERA)
        return required
    }

    fun permissionsResult() {
        val req = request ?: return
        request = null
        if (permissions().all { activity.checkSelfPermission(it) == 0 }) req.grant(req.resources)
        else req.deny()
    }

    fun receive(raw: String) {
        if (closed) return
        if (loaded) web.evaluateJavascript("window.receiveCall(JSON.parse(" + JSONObject.quote(raw) + "))", null)
        else queue.add(raw)
    }

    fun close() {
        if (closed) return
        closed = true
        request?.deny()
        request = null
        runCatching { if (dialog.isShowing) dialog.dismiss() }
        web.removeJavascriptInterface("AndroidCall")
        web.destroy()
    }
}
