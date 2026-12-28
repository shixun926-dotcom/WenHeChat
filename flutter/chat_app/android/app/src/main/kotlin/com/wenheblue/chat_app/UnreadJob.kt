package com.wenheblue.chat_app

import android.Manifest
import android.app.*
import android.app.job.*
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.BitmapFactory
import android.os.Build
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.URL
import javax.net.ssl.HttpsURLConnection
import org.json.JSONObject

/** Best-effort catch-up when Android has reclaimed the app process. */
class UnreadJob : JobService() {
    companion object {
        private const val ID = 5197
        private const val CHANNEL = "messages"
        fun schedule(context: Context, enabled: Boolean) {
            val scheduler = context.getSystemService(JobScheduler::class.java)
            if (!enabled) {
                scheduler.cancel(ID)
                context.getSystemService(NotificationManager::class.java).cancel(ID)
                return
            }
            if (scheduler.getPendingJob(ID) == null) {
                scheduler.schedule(JobInfo.Builder(ID, ComponentName(context, UnreadJob::class.java))
                    .setPeriodic(15 * 60 * 1000L).setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY).build())
            }
        }

        fun notify(context: Context, title: String) {
            if (Build.VERSION.SDK_INT >= 33 && context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != 0) return
            val manager = context.getSystemService(NotificationManager::class.java)
            val builder = if (Build.VERSION.SDK_INT >= 26) {
                manager.createNotificationChannel(NotificationChannel(CHANNEL, "新消息", NotificationManager.IMPORTANCE_DEFAULT))
                Notification.Builder(context, CHANNEL)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(context)
            }
            val open = PendingIntent.getActivity(context, ID, Intent(context, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            manager.notify(ID, builder.setContentTitle("WenHeChat").setContentText(title)
                .setSmallIcon(android.R.drawable.stat_notify_chat)
                .setLargeIcon(BitmapFactory.decodeResource(context.resources, R.drawable.chat_icon))
                .setContentIntent(open)
                .setVisibility(Notification.VISIBILITY_PRIVATE).setAutoCancel(true).build())
        }
    }
    @Volatile private var stopped = false

    override fun onStartJob(params: JobParameters): Boolean {
        stopped = false
        Thread {
            try { checkUnread() } catch (_: Exception) {
                // Offline or token expired. Never print the token or the private message list.
            } finally { if (!stopped) jobFinished(params, false) }
        }.start()
        return true
    }

    private fun checkUnread() {
        val prefs = getSharedPreferences("FlutterSharedPreferences", MODE_PRIVATE)
        fun value(key: String) = prefs.getString("flutter.chat.$key", "") ?: ""
        val token = value("token")
        val server = value("baseUrl")
        if (token.isBlank() || !server.startsWith("https://") || !prefs.getBoolean("flutter.chat.alerts", false)) return
        val proxy = value("proxy").trim()
        val route = if (proxy.isEmpty()) Proxy.NO_PROXY else {
            val port = proxy.substringAfter(':', "").toIntOrNull()
            if (port == null || port !in 1..65535) return
            Proxy(Proxy.Type.HTTP, InetSocketAddress(proxy.substringBefore(':'), port))
        }
        val conn = URL("$server/api/chat/conversations").openConnection(route) as HttpsURLConnection
        try {
            conn.instanceFollowRedirects = false
            conn.connectTimeout = 10000
            conn.readTimeout = 10000
            conn.setRequestProperty("Authorization", token)
            if (conn.responseCode != 200) return
            val data = JSONObject(conn.inputStream.bufferedReader().use { it.readText() }).getJSONArray("data")
            var count = 0
            val stamp = StringBuilder(value("myPid"))
            for (i in 0 until data.length()) {
                val row = data.getJSONObject(i)
                val n = row.optInt("unread")
                if (n > 0) {
                    count += n
                    stamp.append('|').append(row.optLong("id")).append(':').append(row.optString("lastMessageAt"))
                }
            }
            if (stopped || token != value("token") || !prefs.getBoolean("flutter.chat.alerts", false)) return
            val cache = getSharedPreferences("notification", MODE_PRIVATE)
            if (count > 0 && cache.getString("stamp", "") != stamp.toString()) {
                notify(this, "你有 $count 条未读消息")
            }
            cache.edit().putString("stamp", stamp.toString()).apply()
        } finally { conn.disconnect() }
    }

    override fun onStopJob(params: JobParameters): Boolean {
        stopped = true
        return false
    }
}
