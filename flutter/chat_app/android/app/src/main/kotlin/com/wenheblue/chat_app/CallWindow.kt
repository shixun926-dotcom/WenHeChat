package com.wenheblue.chat_app

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.app.Dialog
import android.content.Context
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Build
import android.view.WindowManager
import android.webkit.*
import org.json.JSONObject
import java.io.ByteArrayInputStream

/** Only bundled RTC assets run here. The page never receives a site token. */
@SuppressLint("SetJavaScriptEnabled")
class CallWindow(private val activity: Activity, private val config: JSONObject,
                 private val dispatch: (String) -> Unit) {
    private val dialog = Dialog(activity, android.R.style.Theme_Material_NoActionBar_Fullscreen)
    private val web = WebView(activity)
    private val origin = "https://call.invalid"
    private val audio = activity.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private var previousAudioMode = AudioManager.MODE_NORMAL
    private var previousSpeaker = false
    private var focusRequest: AudioFocusRequest? = null
    private var request: PermissionRequest? = null
    private val queue = mutableListOf(config.toString())
    private var loaded = false
    private var closed = false

    init {
        enterCallAudio(config.optBoolean("video"))
        web.settings.apply {
            javaScriptEnabled = true
            mediaPlaybackRequiresUserGesture = false
            allowFileAccess = false
            allowContentAccess = false
            javaScriptCanOpenWindowsAutomatically = false
            setSupportMultipleWindows(false)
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

            @JavascriptInterface
            fun setSpeaker(enabled: Boolean) {
                activity.runOnUiThread {
                    if (!closed) applySpeaker(enabled)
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

    private fun enterCallAudio(speakerDefault: Boolean) {
        previousAudioMode = audio.mode
        @Suppress("DEPRECATION")
        previousSpeaker = audio.isSpeakerphoneOn
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val attrs = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                .build()
            val req = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
                .setAudioAttributes(attrs)
                .setWillPauseWhenDucked(false)
                .build()
            focusRequest = req
            audio.requestAudioFocus(req)
        } else {
            @Suppress("DEPRECATION")
            audio.requestAudioFocus(null, AudioManager.STREAM_VOICE_CALL, AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
        }
        audio.mode = AudioManager.MODE_IN_COMMUNICATION
        applySpeaker(speakerDefault)
    }

    private fun applySpeaker(enabled: Boolean) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            if (enabled) {
                val speaker = audio.availableCommunicationDevices.firstOrNull {
                    it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER
                }
                if (speaker != null) audio.setCommunicationDevice(speaker)
            } else {
                val earpiece = audio.availableCommunicationDevices.firstOrNull {
                    it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO ||
                        it.type == AudioDeviceInfo.TYPE_WIRED_HEADSET ||
                        it.type == AudioDeviceInfo.TYPE_BUILTIN_EARPIECE
                }
                if (earpiece != null) audio.setCommunicationDevice(earpiece)
                else audio.clearCommunicationDevice()
            }
        } else {
            @Suppress("DEPRECATION")
            audio.isSpeakerphoneOn = enabled
        }
    }

    private fun restoreAudio() {
        runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                audio.clearCommunicationDevice()
            } else {
                @Suppress("DEPRECATION")
                audio.isSpeakerphoneOn = previousSpeaker
            }
            audio.mode = previousAudioMode
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                focusRequest?.let { audio.abandonAudioFocusRequest(it) }
                focusRequest = null
            } else {
                @Suppress("DEPRECATION")
                audio.abandonAudioFocus(null)
            }
        }
    }

    private fun permissions(): List<String> {
        val required = mutableListOf(Manifest.permission.RECORD_AUDIO)
        if (config.optBoolean("video")) required.add(Manifest.permission.CAMERA)
        return required
    }

    fun permissionsResult() {
        val req = request ?: return
        request = null
        val micOk = activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == 0
        if (!micOk) {
            req.deny()
            return
        }
        val camOk = !config.optBoolean("video") || activity.checkSelfPermission(Manifest.permission.CAMERA) == 0
        if (camOk) {
            req.grant(req.resources)
        } else if (req.resources.contains(PermissionRequest.RESOURCE_AUDIO_CAPTURE)) {
            // 用户拒绝摄像头时仍放行麦克风，配合 call.js 自动降级为语音通话
            req.grant(arrayOf(PermissionRequest.RESOURCE_AUDIO_CAPTURE))
        } else {
            req.deny()
        }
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
        restoreAudio()
        runCatching { if (dialog.isShowing) dialog.dismiss() }
        web.removeJavascriptInterface("AndroidCall")
        web.destroy()
    }
}
