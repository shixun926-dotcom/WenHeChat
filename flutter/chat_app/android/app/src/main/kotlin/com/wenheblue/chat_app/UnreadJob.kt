package com.wenheblue.chat_app

import android.Manifest
import android.app.*
import android.app.job.*
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.BitmapFactory
import android.os.Build
import android.os.PowerManager
import org.json.JSONObject
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.URL
import java.util.Collections
import java.util.LinkedHashMap
import javax.net.ssl.HttpsURLConnection

/** 统一本地凭据读取 + 高优先级消息横幅通知 + 去重 + 进程被杀后的 JobScheduler 兜底。 */
class UnreadJob : JobService() {
    data class AuthCreds(
        val token: String,
        val baseUrl: String,
        val myPid: String,
        val proxy: String,
        val alerts: Boolean,
    )

    companion object {
        private const val JOB_ID = 5197
        private const val SUMMARY_NOTIF_ID = 5197
        private const val CHANNEL = "messages_v2"
        private const val NATIVE_PREFS = "wenhe_native"

        // 最近 200 条已通知消息 ID 去重集合，避免原生 WS 与 Flutter WS 重复弹通知
        private val notifiedMsgIds: MutableSet<Long> = Collections.synchronizedSet(
            Collections.newSetFromMap(object : LinkedHashMap<Long, Boolean>(256, 0.75f, true) {
                override fun removeEldestEntry(eldest: MutableMap.MutableEntry<Long, Boolean>?): Boolean {
                    return size > 200
                }
            })
        )

        fun saveNativeCreds(
            context: Context,
            token: String,
            baseUrl: String,
            myPid: String,
            proxy: String,
            alerts: Boolean,
        ) {
            context.getSharedPreferences(NATIVE_PREFS, Context.MODE_PRIVATE).edit()
                .putString("token", token)
                .putString("baseUrl", baseUrl.trimEnd('/'))
                .putString("myPid", myPid)
                .putString("proxy", proxy.trim())
                .putBoolean("alerts", alerts)
                .apply()
        }

        fun clearNativeCreds(context: Context) {
            context.getSharedPreferences(NATIVE_PREFS, Context.MODE_PRIVATE).edit()
                .remove("token")
                .remove("myPid")
                .apply()
        }

        fun readCreds(context: Context): AuthCreds {
            val native = context.getSharedPreferences(NATIVE_PREFS, Context.MODE_PRIVATE)
            val flutter = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)

            fun pickStr(nativeKey: String, flutterKey: String): String {
                val v = native.getString(nativeKey, null)
                if (!v.isNullOrBlank()) return v
                return flutter.getString(flutterKey, "") ?: ""
            }

            val alerts = if (native.contains("alerts")) {
                native.getBoolean("alerts", false)
            } else {
                flutter.getBoolean("flutter.chat.alerts", false)
            }
            return AuthCreds(
                token = pickStr("token", "flutter.chat.token").trim(),
                baseUrl = pickStr("baseUrl", "flutter.chat.baseUrl").trim().trimEnd('/'),
                myPid = pickStr("myPid", "flutter.chat.myPid").trim(),
                proxy = pickStr("proxy", "flutter.chat.proxy").trim(),
                alerts = alerts,
            )
        }

        fun markMessageNotified(messageId: Long): Boolean {
            if (messageId <= 0L) return true
            return notifiedMsgIds.add(messageId)
        }

        fun schedule(context: Context, enabled: Boolean) {
            val scheduler = context.getSystemService(JobScheduler::class.java)
            if (!enabled) {
                scheduler.cancel(JOB_ID)
                cancelAllMessages(context)
                return
            }
            if (scheduler.getPendingJob(JOB_ID) == null) {
                scheduler.schedule(
                    JobInfo.Builder(JOB_ID, ComponentName(context, UnreadJob::class.java))
                        .setPeriodic(15 * 60 * 1000L)
                        .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                        .setPersisted(true)
                        .build()
                )
            }
        }

        fun notificationsPermitted(context: Context): Boolean {
            val manager = context.getSystemService(NotificationManager::class.java)
            if (!manager.areNotificationsEnabled()) return false
            if (Build.VERSION.SDK_INT >= 33 &&
                context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != 0) {
                return false
            }
            return true
        }

        fun isIgnoringBatteryOptimizations(context: Context): Boolean {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return true
            val pm = context.getSystemService(PowerManager::class.java)
            return pm?.isIgnoringBatteryOptimizations(context.packageName) ?: true
        }

        private fun notifIdFor(conversationId: Long): Int {
            return if (conversationId > 0L) 6000 + (conversationId % 1000L).toInt() else SUMMARY_NOTIF_ID
        }

        fun cancelConversation(context: Context, conversationId: Long) {
            val manager = context.getSystemService(NotificationManager::class.java)
            if (conversationId > 0L) {
                manager.cancel(notifIdFor(conversationId))
            }
            manager.cancel(SUMMARY_NOTIF_ID)
        }

        fun cancelAllMessages(context: Context) {
            val manager = context.getSystemService(NotificationManager::class.java)
            manager.cancel(SUMMARY_NOTIF_ID)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                manager.activeNotifications?.forEach { active ->
                    if (active.id in 6000..6999 || active.id == SUMMARY_NOTIF_ID) {
                        manager.cancel(active.id)
                    }
                }
            }
        }

        fun notifyMessage(
            context: Context,
            messageId: Long,
            title: String,
            body: String,
            conversationId: Long,
        ) {
            if (!markMessageNotified(messageId)) return
            notify(context, body, title.ifBlank { "WenHeChat" }, conversationId)
        }

        fun notify(context: Context, text: String, title: String = "WenHeChat", conversationId: Long = 0L) {
            if (!notificationsPermitted(context)) return
            val manager = context.getSystemService(NotificationManager::class.java)
            val builder = if (Build.VERSION.SDK_INT >= 26) {
                val ch = NotificationChannel(CHANNEL, "新消息提醒", NotificationManager.IMPORTANCE_HIGH).apply {
                    description = "实时接收好友消息与通话邀请"
                    enableVibration(true)
                    enableLights(true)
                    setShowBadge(true)
                    lockscreenVisibility = Notification.VISIBILITY_PRIVATE
                }
                manager.createNotificationChannel(ch)
                Notification.Builder(context, CHANNEL)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(context)
                    .setPriority(Notification.PRIORITY_HIGH)
                    .setDefaults(Notification.DEFAULT_ALL)
            }
            val notifId = notifIdFor(conversationId)
            val launch = Intent(context, MainActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
                if (conversationId > 0L) putExtra("openConversationId", conversationId)
            }
            val open = PendingIntent.getActivity(
                context, notifId, launch,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            )
            manager.notify(
                notifId,
                builder.setContentTitle(title)
                    .setContentText(text)
                    .setCategory(Notification.CATEGORY_MESSAGE)
                    .setSmallIcon(android.R.drawable.stat_notify_chat)
                    .setLargeIcon(BitmapFactory.decodeResource(context.resources, R.drawable.chat_icon))
                    .setContentIntent(open)
                    .setVisibility(Notification.VISIBILITY_PRIVATE)
                    .setAutoCancel(true)
                    .build()
            )
        }

        fun parseProxy(proxy: String): Proxy {
            if (proxy.isBlank()) return Proxy.NO_PROXY
            val port = proxy.substringAfter(':', "").toIntOrNull()
                ?: throw IllegalArgumentException("代理端口无效")
            if (port !in 1..65535) throw IllegalArgumentException("代理端口无效")
            return Proxy(Proxy.Type.HTTP, InetSocketAddress(proxy.substringBefore(':'), port))
        }

        fun pollUnreadAndNotify(context: Context, isStopped: () -> Boolean = { false }) {
            val creds = readCreds(context)
            if (creds.token.isBlank() || !creds.baseUrl.startsWith("https://") || !creds.alerts) return
            val route = try { parseProxy(creds.proxy) } catch (_: Exception) { return }
            val conn = URL("${creds.baseUrl}/api/chat/conversations").openConnection(route) as HttpsURLConnection
            try {
                conn.instanceFollowRedirects = false
                conn.connectTimeout = 10000
                conn.readTimeout = 10000
                conn.setRequestProperty("Authorization", creds.token)
                if (conn.responseCode != 200) return
                val data = JSONObject(conn.inputStream.bufferedReader().use { it.readText() }).getJSONArray("data")
                var count = 0
                var latestConvId = 0L
                var latestSender = ""
                val stamp = StringBuilder(creds.myPid)
                for (i in 0 until data.length()) {
                    val row = data.getJSONObject(i)
                    val n = row.optInt("unread")
                    if (n > 0) {
                        count += n
                        val cid = row.optLong("id")
                        if (latestConvId == 0L) {
                            latestConvId = cid
                            latestSender = row.optString("displayName", "")
                        }
                        stamp.append('|').append(cid).append(':').append(n).append(':').append(row.optString("lastMessageAt"))
                    }
                }
                val latestCreds = readCreds(context)
                if (isStopped() || latestCreds.token != creds.token || !latestCreds.alerts) return
                val cache = context.getSharedPreferences("notification", Context.MODE_PRIVATE)
                val newStamp = stamp.toString()
                if (count > 0 && cache.getString("stamp", "") != newStamp) {
                    val body = if (count == 1 && latestSender.isNotBlank()) {
                        "$latestSender 发来一条新消息"
                    } else {
                        "你有 $count 条未读消息"
                    }
                    notify(context, body, "WenHeChat", latestConvId)
                }
                cache.edit().putString("stamp", newStamp).apply()
            } finally {
                conn.disconnect()
            }
        }
    }

    @Volatile private var stopped = false

    override fun onStartJob(params: JobParameters): Boolean {
        stopped = false
        Thread {
            try {
                pollUnreadAndNotify(this) { stopped }
            } catch (_: Exception) {
                // Offline or token expired. Never print token or message list.
            } finally {
                if (!stopped) jobFinished(params, false)
            }
        }.start()
        return true
    }

    override fun onStopJob(params: JobParameters): Boolean {
        stopped = true
        return false
    }
}
