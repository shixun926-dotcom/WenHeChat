package com.wenheblue.chat_app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.Network
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.util.Base64
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.EOFException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.net.URI
import java.net.URL
import java.security.SecureRandom
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SNIHostName
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory

/**
 * 原生后台实时消息服务（remoteMessaging 前台服务）：
 * 独立于 Flutter UI 引擎运行原生 TLS WebSocket 长连接，即使切出应用、锁屏或系统暂停 Flutter 界面线程，
 * 依然保持在线实时收消息并立即弹出高优先级横幅通知；网络切换时自动重连并做一次未读补拉。
 */
class ChatNotifyService : Service() {

    companion object {
        private const val OLD_KEEPALIVE_CHANNEL = "keepalive_v1"
        private const val KEEPALIVE_CHANNEL = "keepalive_v2"
        private const val KEEPALIVE_ID = 5190
        private const val ACTION_KICK = "com.wenheblue.chat_app.KICK_WS"

        @Volatile var isRunning: Boolean = false
        @Volatile var wsConnected: Boolean = false
        @Volatile var activityResumed: Boolean = false
        @Volatile var activeConversationId: Long = 0L
        @Volatile var lastPausedAt: Long = 0L
        @Volatile var lastResumedAt: Long = 0L
        @Volatile var lastServerFrameAt: Long = 0L
        @Volatile var bgFreezeDetected: Boolean = false
        @Volatile private var kickRequestedAt: Long = 0L

        fun sync(context: Context, enabled: Boolean) {
            val creds = UnreadJob.readCreds(context)
            if (!enabled || creds.token.isBlank() || !creds.baseUrl.startsWith("https://")) {
                KeepaliveReceiver.cancel(context)
                stop(context)
                return
            }
            KeepaliveReceiver.schedule(context)
            val intent = Intent(context, ChatNotifyService::class.java)
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
            } catch (_: Exception) {}
        }

        fun kickReconnect(context: Context) {
            kickRequestedAt = System.currentTimeMillis()
            if (!isRunning) {
                val creds = UnreadJob.readCreds(context)
                if (creds.alerts && creds.token.isNotBlank()) sync(context, true)
                return
            }
            val intent = Intent(context, ChatNotifyService::class.java).setAction(ACTION_KICK)
            try {
                context.startService(intent)
            } catch (_: Exception) {}
        }

        fun stop(context: Context) {
            bgFreezeDetected = false
            KeepaliveReceiver.cancel(context)
            try {
                context.stopService(Intent(context, ChatNotifyService::class.java))
            } catch (_: Exception) {}
        }
    }

    @Volatile private var stopped = false
    @Volatile private var activeSocket: Socket? = null
    @Volatile private var activeCredsKey: String = ""
    @Volatile private var lastNetwork: Network? = null
    private var wsThread: Thread? = null
    private val wakeSignal = Object()
    private val random = SecureRandom()
    private var networkCallback: ConnectivityManager.NetworkCallback? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        registerNetworkWatcher()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val creds = UnreadJob.readCreds(this)
        if (!creds.alerts || creds.token.isBlank() || !creds.baseUrl.startsWith("https://")) {
            stopSelf()
            return START_NOT_STICKY
        }

        ensureKeepaliveChannel()
        val notif = buildKeepaliveNotification(if (wsConnected) "在线 · 实时接收新消息" else "正在连接消息服务…")
        try {
            if (Build.VERSION.SDK_INT >= 34) {
                startForeground(KEEPALIVE_ID, notif, ServiceInfo.FOREGROUND_SERVICE_TYPE_REMOTE_MESSAGING)
            } else {
                startForeground(KEEPALIVE_ID, notif)
            }
        } catch (_: Exception) {
            stopSelf()
            return START_NOT_STICKY
        }

        isRunning = true
        val newCredsKey = "${creds.token}|${creds.baseUrl}|${creds.proxy}"
        if (activeCredsKey.isNotEmpty() && activeCredsKey != newCredsKey) {
            // 代理或登录凭据变化时主动断开旧连接，立即用新配置重连
            try { activeSocket?.close() } catch (_: Exception) {}
        }
        activeCredsKey = newCredsKey

        if (intent?.action == ACTION_KICK) {
            kickRequestedAt = System.currentTimeMillis()
            synchronized(wakeSignal) { wakeSignal.notifyAll() }
            return START_STICKY
        }

        if (wsThread == null || !wsThread!!.isAlive) {
            stopped = false
            wsThread = Thread({ runWebSocketLoop() }, "wenhe-bg-ws").apply {
                isDaemon = true
                start()
            }
        } else {
            synchronized(wakeSignal) { wakeSignal.notifyAll() }
        }
        return START_STICKY
    }

    private fun registerNetworkWatcher() {
        try {
            val cm = getSystemService(ConnectivityManager::class.java) ?: return
            val cb = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    val prev = lastNetwork
                    lastNetwork = network
                    if (prev != null && prev != network) {
                        // Wi-Fi <-> 移动网络切换时立刻断开旧半开连接，不等 45 秒超时
                        try { activeSocket?.close() } catch (_: Exception) {}
                    }
                    synchronized(wakeSignal) { wakeSignal.notifyAll() }
                }

                override fun onLost(network: Network) {
                    if (lastNetwork == network) {
                        try { activeSocket?.close() } catch (_: Exception) {}
                        synchronized(wakeSignal) { wakeSignal.notifyAll() }
                    }
                }
            }
            cm.registerDefaultNetworkCallback(cb)
            networkCallback = cb
        } catch (_: Exception) {}
    }

    private fun ensureKeepaliveChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val mgr = getSystemService(NotificationManager::class.java)
            // 清理旧版 IMPORTANCE_MIN 通道，使用 IMPORTANCE_LOW（静音无弹窗但立即展示，避免被国产 ROM 当作可折叠后台服务冻结）
            try { mgr.deleteNotificationChannel(OLD_KEEPALIVE_CHANNEL) } catch (_: Exception) {}
            val ch = NotificationChannel(KEEPALIVE_CHANNEL, "后台消息连接", NotificationManager.IMPORTANCE_LOW).apply {
                description = "保持消息通道在线以实时接收新消息提醒"
                setShowBadge(false)
                enableVibration(false)
                setSound(null, null)
            }
            mgr.createNotificationChannel(ch)
        }
    }

    private fun buildKeepaliveNotification(statusText: String): Notification {
        val open = PendingIntent.getActivity(
            this, KEEPALIVE_ID,
            Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val b = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, KEEPALIVE_CHANNEL)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            b.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        return b.setContentTitle("WenHeChat")
            .setContentText(statusText)
            .setCategory(Notification.CATEGORY_SERVICE)
            .setSmallIcon(android.R.drawable.stat_notify_chat)
            .setOngoing(true)
            .setShowWhen(false)
            .setContentIntent(open)
            .build()
    }

    private fun hasActiveNetwork(): Boolean {
        return try {
            val cm = getSystemService(ConnectivityManager::class.java) ?: return false
            val net = cm.activeNetwork ?: return false
            cm.getNetworkCapabilities(net) != null
        } catch (_: Exception) {
            false
        }
    }

    private fun updateKeepaliveStatus(online: Boolean) {
        wsConnected = online
        try {
            val mgr = getSystemService(NotificationManager::class.java)
            mgr.notify(
                KEEPALIVE_ID,
                buildKeepaliveNotification(if (online) "在线 · 实时接收新消息" else "网络重连中…")
            )
        } catch (_: Exception) {}
    }

    private fun withBriefWakeLock(block: () -> Unit) {
        var wl: PowerManager.WakeLock? = null
        try {
            val pm = getSystemService(PowerManager::class.java)
            wl = pm?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "WenHeChat:BgMsg")?.apply {
                setReferenceCounted(false)
                acquire(2500L)
            }
        } catch (_: Exception) {}
        try {
            block()
        } finally {
            try {
                if (wl?.isHeld == true) wl.release()
            } catch (_: Exception) {}
        }
    }

    private fun runWebSocketLoop() {
        var attempt = 0
        var lastCatchupMs = 0L
        while (!stopped) {
            val creds = UnreadJob.readCreds(this)
            if (!creds.alerts || creds.token.isBlank() || !creds.baseUrl.startsWith("https://")) {
                stopSelf()
                return
            }
            var wasConnected = false
            var connectedAt = 0L
            try {
                val ticket = fetchWsTicket(creds)
                if (ticket == null) {
                    // 401 登录失效或无权限 -> 停止后台服务
                    stopSelf()
                    return
                }
                connectAndRead(creds, ticket) {
                    attempt = 0
                    wasConnected = true
                    connectedAt = System.currentTimeMillis()
                    lastServerFrameAt = connectedAt
                    updateKeepaliveStatus(true)
                    // 重连成功后在后台做一次未读补拉，避免断网期间漏消息
                    val now = System.currentTimeMillis()
                    if (!activityResumed && now - lastCatchupMs > 10_000L) {
                        lastCatchupMs = now
                        try { UnreadJob.pollUnreadAndNotify(this@ChatNotifyService) { stopped } } catch (_: Exception) {}
                    }
                }
            } catch (_: Exception) {
                // 若在后台且网络正常的情况下连接被强行重置（包括刚切回前台 2 秒内才解冻抛出的异常），标记为系统后台冻结
                val now = System.currentTimeMillis()
                val pausedAt = lastPausedAt
                val resumedAt = lastResumedAt
                val spentInBg = pausedAt > 0L && connectedAt in 1L..pausedAt &&
                    ((!activityResumed && now - pausedAt >= 5_000L) ||
                        (activityResumed && resumedAt > pausedAt && (resumedAt - pausedAt) >= 8_000L && (now - resumedAt) <= 2_500L))
                if (wasConnected && spentInBg && hasActiveNetwork()) {
                    bgFreezeDetected = true
                }
            } finally {
                wsConnected = false
                if (!stopped) updateKeepaliveStatus(false)
            }

            if (stopped) break
            // 断线退避期间顺带做一次未读补拉（防止偶发 WS 握手失败而 HTTP 可用）
            val now = System.currentTimeMillis()
            if (!activityResumed && now - lastCatchupMs > 15_000L) {
                lastCatchupMs = now
                try { UnreadJob.pollUnreadAndNotify(this) { stopped } } catch (_: Exception) {}
            }

            // 切回前台触发 kickReconnect 时跳过 2 秒退避立即重连
            if (now - kickRequestedAt < 3_000L) {
                attempt = 0
                continue
            }

            attempt++
            val delayMs = when (attempt) {
                1 -> 2000L
                2 -> 4000L
                3 -> 8000L
                else -> 15000L
            }
            synchronized(wakeSignal) {
                if (!stopped && System.currentTimeMillis() - kickRequestedAt >= 3_000L) {
                    try { wakeSignal.wait(delayMs) } catch (_: InterruptedException) {}
                }
            }
        }
    }

    /** 换取 60 秒一次性 WS 票据；返回 null 表示鉴权失败（401），抛异常表示网络错误。 */
    private fun fetchWsTicket(creds: UnreadJob.AuthCreds): String? {
        val route = UnreadJob.parseProxy(creds.proxy)
        val conn = URL("${creds.baseUrl}/api/chat/ws-ticket").openConnection(route) as HttpsURLConnection
        try {
            conn.requestMethod = "POST"
            conn.instanceFollowRedirects = false
            conn.connectTimeout = 12000
            conn.readTimeout = 12000
            conn.doOutput = true
            conn.setRequestProperty("Authorization", creds.token)
            conn.setRequestProperty("Content-Type", "application/json")
            conn.outputStream.use { it.write("{}".toByteArray()) }
            val code = conn.responseCode
            if (code == 401) return null
            if (code !in 200..299) throw IllegalStateException("ticket HTTP $code")
            val body = conn.inputStream.bufferedReader().use { it.readText() }
            val json = JSONObject(body)
            if (json.optInt("code", -1) != 0) {
                val msg = json.optString("message", "")
                if (msg.contains("登录") || msg.contains("未开通")) return null
                throw IllegalStateException(msg)
            }
            val ticket = json.optJSONObject("data")?.optString("ticket", "") ?: ""
            if (ticket.isBlank()) throw IllegalStateException("empty ticket")
            return ticket
        } finally {
            conn.disconnect()
        }
    }

    private fun openTlsSocket(uri: URI, proxyStr: String): SSLSocket {
        val host = uri.host
        val port = if (uri.port > 0) uri.port else 443
        val factory = SSLSocketFactory.getDefault() as SSLSocketFactory
        val ssl: SSLSocket = if (proxyStr.isNotBlank()) {
            val proxyHost = proxyStr.substringBefore(':')
            val proxyPort = proxyStr.substringAfter(':', "").toInt()
            val tunnel = Socket()
            tunnel.connect(InetSocketAddress(proxyHost, proxyPort), 12000)
            tunnel.soTimeout = 12000
            val out = tunnel.getOutputStream()
            out.write("CONNECT $host:$port HTTP/1.1\r\nHost: $host:$port\r\n\r\n".toByteArray(Charsets.US_ASCII))
            out.flush()
            val status = readAsciiLine(tunnel.getInputStream())
            if (!status.contains(" 200")) {
                tunnel.close()
                throw IllegalStateException("proxy CONNECT failed: $status")
            }
            while (readAsciiLine(tunnel.getInputStream()).isNotEmpty()) {}
            factory.createSocket(tunnel, host, port, true) as SSLSocket
        } else {
            val raw = Socket()
            raw.connect(InetSocketAddress(host, port), 12000)
            factory.createSocket(raw, host, port, true) as SSLSocket
        }
        try {
            val params = ssl.sslParameters
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                params.serverNames = listOf(SNIHostName(host))
            }
            params.endpointIdentificationAlgorithm = "HTTPS"
            ssl.sslParameters = params
            ssl.soTimeout = 15000
            ssl.startHandshake()
            if (!HttpsURLConnection.getDefaultHostnameVerifier().verify(host, ssl.session)) {
                throw IllegalStateException("hostname verification failed")
            }
            return ssl
        } catch (e: Exception) {
            try { ssl.close() } catch (_: Exception) {}
            throw e
        }
    }

    private fun connectAndRead(creds: UnreadJob.AuthCreds, ticket: String, onConnected: () -> Unit) {
        val uri = URI(creds.baseUrl)
        val host = uri.host
        val port = if (uri.port > 0) uri.port else 443
        val hostHeader = if (port == 443) host else "$host:$port"
        val ssl = openTlsSocket(uri, creds.proxy)
        activeSocket = ssl
        try {
            val keyBytes = ByteArray(16).also { random.nextBytes(it) }
            val wsKey = Base64.encodeToString(keyBytes, Base64.NO_WRAP)
            val out = ssl.getOutputStream()
            val req = "GET /ws/chat?ticket=$ticket HTTP/1.1\r\n" +
                "Host: $hostHeader\r\n" +
                "Upgrade: websocket\r\n" +
                "Connection: Upgrade\r\n" +
                "Sec-WebSocket-Key: $wsKey\r\n" +
                "Sec-WebSocket-Version: 13\r\n\r\n"
            out.write(req.toByteArray(Charsets.US_ASCII))
            out.flush()

            // 使用同一个 BufferedInputStream 读取握手头与后续 WebSocket 帧，避免缓冲字节丢失
            val input = BufferedInputStream(ssl.getInputStream(), 8192)
            val statusLine = readAsciiLine(input)
            if (!statusLine.contains(" 101")) {
                throw IllegalStateException("WS upgrade failed: $statusLine")
            }
            while (readAsciiLine(input).isNotEmpty()) {}

            // 服务端每 30 秒发一次 ping，45 秒读超时即可及时感知死链
            ssl.soTimeout = 45000
            onConnected()

            val fragBuf = ByteArrayOutputStream()
            var fragOpcode = 0
            while (!stopped) {
                val b0 = input.read()
                if (b0 < 0) break
                val b1 = input.read()
                if (b1 < 0) break
                val fin = (b0 and 0x80) != 0
                val opcode = b0 and 0x0F
                val masked = (b1 and 0x80) != 0
                var len = (b1 and 0x7F).toLong()
                if (len == 126L) {
                    val h = input.read()
                    val l = input.read()
                    if (h < 0 || l < 0) break
                    len = ((h shl 8) or l).toLong()
                } else if (len == 127L) {
                    len = 0L
                    for (i in 0 until 8) {
                        val x = input.read()
                        if (x < 0) throw EOFException()
                        len = (len shl 8) or x.toLong()
                    }
                }
                if (len < 0L || len > 256 * 1024L) break
                val mask = if (masked) ByteArray(4).also { readFully(input, it) } else null
                val payload = ByteArray(len.toInt())
                if (payload.isNotEmpty()) readFully(input, payload)
                if (mask != null) {
                    for (i in payload.indices) {
                        payload[i] = (payload[i].toInt() xor mask[i % 4].toInt()).toByte()
                    }
                }

                when (opcode) {
                    0x8 -> break // Close
                    0x9 -> withBriefWakeLock { sendFrame(out, 0xA, payload) } // WS Ping -> Pong
                    0xA -> {} // WS Pong
                    0x1 -> {
                        if (fin) {
                            handleTextFrame(creds, out, String(payload, Charsets.UTF_8))
                        } else {
                            fragBuf.reset()
                            fragBuf.write(payload)
                            fragOpcode = 0x1
                        }
                    }
                    0x0 -> {
                        if (fragOpcode == 0x1) {
                            fragBuf.write(payload)
                            if (fin) {
                                handleTextFrame(creds, out, String(fragBuf.toByteArray(), Charsets.UTF_8))
                                fragBuf.reset()
                                fragOpcode = 0
                            }
                        }
                    }
                }
            }
        } finally {
            if (activeSocket === ssl) activeSocket = null
            try { ssl.close() } catch (_: Exception) {}
        }
    }

    private fun handleTextFrame(creds: UnreadJob.AuthCreds, out: OutputStream, text: String) {
        val now = System.currentTimeMillis()
        lastServerFrameAt = now
        // 在后台超过 20 秒仍能收到服务端心跳或消息，说明系统未冻结进程，自动清除冻结告警
        if (!activityResumed && lastPausedAt > 0L && now - lastPausedAt >= 20_000L) {
            bgFreezeDetected = false
        }
        val frame = try { JSONObject(text) } catch (_: Exception) { return }
        when (frame.optString("type")) {
            "ping" -> {
                withBriefWakeLock {
                    val pong = JSONObject().apply {
                        put("type", "pong")
                        if (frame.has("ts")) put("ts", frame.get("ts"))
                    }.toString()
                    sendFrame(out, 0x1, pong.toByteArray(Charsets.UTF_8))
                }
            }
            "revoked" -> {
                stopped = true
                stopSelf()
            }
            "message" -> {
                val msg = frame.optJSONObject("message") ?: return
                val senderPid = msg.optString("senderPid", "")
                if (senderPid == creds.myPid) return
                val convId = msg.optLong("conversationId", 0L)
                val msgId = msg.optLong("id", 0L)
                if (activityResumed && activeConversationId == convId && convId > 0L) return
                val senderName = msg.optString("senderName", "").ifBlank { "WenHeChat" }
                val preview = when (msg.optString("kind", "text")) {
                    "image" -> "[图片]"
                    "file" -> "[文件]"
                    else -> "发来一条新消息"
                }
                withBriefWakeLock {
                    UnreadJob.notifyMessage(this, msgId, senderName, preview, convId)
                }
            }
            "call" -> {
                if (frame.optString("action") == "invite" && !activityResumed) {
                    val name = frame.optString("name", "好友")
                    val convId = frame.optLong("conversationId", 0L)
                    withBriefWakeLock {
                        UnreadJob.notify(this, "$name 邀请你通话", "WenHeChat", convId)
                    }
                }
            }
        }
    }

    private fun sendFrame(out: OutputStream, opcode: Int, payload: ByteArray) {
        val mask = ByteArray(4).also { random.nextBytes(it) }
        val buf = ByteArrayOutputStream(payload.size + 14)
        buf.write(0x80 or (opcode and 0x0F))
        val len = payload.size
        when {
            len < 126 -> buf.write(0x80 or len)
            len <= 65535 -> {
                buf.write(0x80 or 126)
                buf.write((len ushr 8) and 0xFF)
                buf.write(len and 0xFF)
            }
            else -> {
                buf.write(0x80 or 127)
                for (i in 7 downTo 0) buf.write(((len.toLong() ushr (i * 8)) and 0xFF).toInt())
            }
        }
        buf.write(mask)
        for (i in payload.indices) {
            buf.write((payload[i].toInt() xor mask[i % 4].toInt()) and 0xFF)
        }
        synchronized(out) {
            out.write(buf.toByteArray())
            out.flush()
        }
    }

    private fun readAsciiLine(input: InputStream): String {
        val sb = StringBuilder()
        while (true) {
            val c = input.read()
            if (c < 0) throw EOFException()
            if (c == '\n'.code) break
            if (c != '\r'.code) sb.append(c.toChar())
        }
        return sb.toString()
    }

    private fun readFully(input: InputStream, dst: ByteArray) {
        var off = 0
        while (off < dst.size) {
            val n = input.read(dst, off, dst.size - off)
            if (n < 0) throw EOFException()
            off += n
        }
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        // 用户从最近任务划掉后安排一次短延迟唤醒，若已开启自启动权限则自动恢复后台收消息
        val creds = UnreadJob.readCreds(this)
        if (creds.alerts && creds.token.isNotBlank()) {
            KeepaliveReceiver.schedule(this, 4000L)
        }
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        stopped = true
        isRunning = false
        wsConnected = false
        try { activeSocket?.close() } catch (_: Exception) {}
        synchronized(wakeSignal) { wakeSignal.notifyAll() }
        networkCallback?.let { cb ->
            try { getSystemService(ConnectivityManager::class.java)?.unregisterNetworkCallback(cb) } catch (_: Exception) {}
        }
        networkCallback = null
        super.onDestroy()
    }
}
