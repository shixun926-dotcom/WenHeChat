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
import org.json.JSONArray
import org.json.JSONObject
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.URL
import java.util.Collections
import java.util.LinkedHashMap
import javax.net.ssl.HttpsURLConnection

/** 统一本地凭据读取 + 带条数统计的高优先级消息横幅通知 + 去重 + 进程被杀后的 JobScheduler 兜底。 */
class UnreadJob : JobService() {
    data class AuthCreds(
        val token: String,
        val baseUrl: String,
        val myPid: String,
        val proxy: String,
        val alerts: Boolean,
        val bgKeepalive: Boolean,
    )

    private data class ConvNotifState(
        var count: Int,
        var title: String,
        var lastPreview: String,
        val lines: ArrayDeque<String> = ArrayDeque(),
    )

    companion object {
        private const val JOB_ID = 5197
        private const val SUMMARY_NOTIF_ID = 5197
        private const val CHANNEL = "messages_v2"
        private const val GROUP_MESSAGES = "com.wenheblue.chat_app.MESSAGES"
        private const val NATIVE_PREFS = "wenhe_native"
        private const val NOTIF_STATE_PREFS = "wenhe_notif_state"
        private const val META_PREFS = "wenhe_conv_meta"

        // 最近 200 条已通知消息 ID 去重集合，避免原生 WS 与 Flutter WS 重复弹通知或重复计数
        private val notifiedMsgIds: MutableSet<Long> = Collections.synchronizedSet(
            Collections.newSetFromMap(object : LinkedHashMap<Long, Boolean>(256, 0.75f, true) {
                override fun removeEldestEntry(eldest: MutableMap.MutableEntry<Long, Boolean>?): Boolean {
                    return size > 200
                }
            })
        )

        private val notifLock = Any()
        private var convStatesLoaded = false
        private val convStates = LinkedHashMap<Long, ConvNotifState>()

        fun saveNativeCreds(
            context: Context,
            token: String,
            baseUrl: String,
            myPid: String,
            proxy: String,
            alerts: Boolean,
            bgKeepalive: Boolean? = null,
        ) {
            val prefs = context.getSharedPreferences(NATIVE_PREFS, Context.MODE_PRIVATE)
            val effectiveKeepalive = bgKeepalive ?: prefs.getBoolean("bgKeepalive", true)
            prefs.edit()
                .putString("token", token)
                .putString("baseUrl", baseUrl.trimEnd('/'))
                .putString("myPid", myPid)
                .putString("proxy", proxy.trim())
                .putBoolean("alerts", alerts)
                .putBoolean("bgKeepalive", effectiveKeepalive)
                .apply()
        }

        fun clearNativeCreds(context: Context) {
            context.getSharedPreferences(NATIVE_PREFS, Context.MODE_PRIVATE).edit()
                .remove("token")
                .remove("myPid")
                .apply()
            cancelAllMessages(context)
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
            val bgKeepalive = if (native.contains("bgKeepalive")) {
                native.getBoolean("bgKeepalive", true)
            } else if (flutter.contains("flutter.chat.bgKeepalive")) {
                flutter.getBoolean("flutter.chat.bgKeepalive", true)
            } else {
                true
            }
            return AuthCreds(
                token = pickStr("token", "flutter.chat.token").trim(),
                baseUrl = pickStr("baseUrl", "flutter.chat.baseUrl").trim().trimEnd('/'),
                myPid = pickStr("myPid", "flutter.chat.myPid").trim(),
                proxy = pickStr("proxy", "flutter.chat.proxy").trim(),
                alerts = alerts,
                bgKeepalive = bgKeepalive,
            )
        }

        fun isConversationMuted(context: Context, conversationId: Long): Boolean {
            if (conversationId <= 0L) return false
            val set = context.getSharedPreferences(META_PREFS, Context.MODE_PRIVATE)
                .getStringSet("mutedIds", emptySet()) ?: emptySet()
            return set.contains(conversationId.toString())
        }

        fun conversationTitle(context: Context, conversationId: Long): String {
            if (conversationId <= 0L) return ""
            return context.getSharedPreferences(META_PREFS, Context.MODE_PRIVATE)
                .getString("title_$conversationId", "") ?: ""
        }

        fun isGroupConversation(context: Context, conversationId: Long): Boolean {
            if (conversationId <= 0L) return false
            val set = context.getSharedPreferences(META_PREFS, Context.MODE_PRIVATE)
                .getStringSet("groupIds", emptySet()) ?: emptySet()
            return set.contains(conversationId.toString())
        }

        /** 由 Flutter 会话列表同步免打扰状态、群名称及已读清零状态，防止多端已读后手机通知条数残留。 */
        fun syncConversationsMeta(
            context: Context,
            mutedIds: Collection<Long>,
            groupIds: Collection<Long>,
            titles: Map<Long, String>,
            unreadByConv: Map<Long, Int>,
        ) {
            val editor = context.getSharedPreferences(META_PREFS, Context.MODE_PRIVATE).edit()
            editor.putStringSet("mutedIds", mutedIds.map { it.toString() }.toSet())
            editor.putStringSet("groupIds", groupIds.map { it.toString() }.toSet())
            for ((cid, name) in titles) {
                if (cid > 0L && name.isNotBlank()) editor.putString("title_$cid", name)
            }
            editor.apply()

            val toCancel = mutableListOf<Long>()
            var remainingConvs = 0
            synchronized(notifLock) {
                ensureStatesLoadedLocked(context)
                val it = convStates.entries.iterator()
                while (it.hasNext()) {
                    val (cid, st) = it.next()
                    val serverUnread = unreadByConv[cid]
                    if (serverUnread != null && serverUnread <= 0) {
                        it.remove()
                        toCancel.add(cid)
                    } else if (serverUnread != null && serverUnread < st.count) {
                        st.count = serverUnread
                    }
                }
                if (toCancel.isNotEmpty()) persistStatesLocked(context)
                remainingConvs = convStates.size
            }
            if (toCancel.isNotEmpty()) {
                val mgr = context.getSystemService(NotificationManager::class.java)
                for (cid in toCancel) {
                    mgr.cancel(notifIdFor(cid))
                }
                if (remainingConvs <= 1) {
                    mgr.cancel(SUMMARY_NOTIF_ID)
                } else {
                    postSummaryLockedSafe(context)
                }
            }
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

        private fun ensureStatesLoadedLocked(context: Context) {
            if (convStatesLoaded) return
            convStatesLoaded = true
            val raw = context.getSharedPreferences(NOTIF_STATE_PREFS, Context.MODE_PRIVATE)
                .getString("states", "") ?: ""
            if (raw.isBlank()) return
            try {
                val root = JSONObject(raw)
                val keys = root.keys()
                while (keys.hasNext()) {
                    val key = keys.next()
                    val cid = key.toLongOrNull() ?: continue
                    val obj = root.optJSONObject(key) ?: continue
                    val count = obj.optInt("count", 0)
                    if (count <= 0) continue
                    val title = obj.optString("title", "WenHeChat")
                    val lastPreview = obj.optString("lastPreview", "发来新消息")
                    val lines = ArrayDeque<String>()
                    val arr = obj.optJSONArray("lines")
                    if (arr != null) {
                        for (i in 0 until arr.length()) {
                            val line = arr.optString(i, "")
                            if (line.isNotBlank()) lines.addLast(line)
                        }
                    }
                    convStates[cid] = ConvNotifState(count, title, lastPreview, lines)
                }
            } catch (_: Exception) {}
        }

        private fun persistStatesLocked(context: Context) {
            val root = JSONObject()
            for ((cid, st) in convStates) {
                if (st.count <= 0) continue
                val obj = JSONObject()
                obj.put("count", st.count)
                obj.put("title", st.title)
                obj.put("lastPreview", st.lastPreview)
                val arr = JSONArray()
                for (line in st.lines) arr.put(line)
                obj.put("lines", arr)
                root.put(cid.toString(), obj)
            }
            context.getSharedPreferences(NOTIF_STATE_PREFS, Context.MODE_PRIVATE)
                .edit()
                .putString("states", root.toString())
                .apply()
        }

        fun cancelConversation(context: Context, conversationId: Long) {
            val manager = context.getSystemService(NotificationManager::class.java)
            var remainingConvs = 0
            synchronized(notifLock) {
                ensureStatesLoadedLocked(context)
                if (conversationId > 0L) {
                    convStates.remove(conversationId)
                } else {
                    convStates.clear()
                }
                persistStatesLocked(context)
                remainingConvs = convStates.size
            }
            if (conversationId > 0L) {
                manager.cancel(notifIdFor(conversationId))
            }
            if (remainingConvs <= 1) {
                manager.cancel(SUMMARY_NOTIF_ID)
            } else {
                postSummaryLockedSafe(context)
            }
        }

        fun cancelAllMessages(context: Context) {
            synchronized(notifLock) {
                convStates.clear()
                convStatesLoaded = true
                persistStatesLocked(context)
            }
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

        private fun ensureMessageChannel(manager: NotificationManager) {
            if (Build.VERSION.SDK_INT >= 26) {
                val ch = NotificationChannel(CHANNEL, "新消息提醒", NotificationManager.IMPORTANCE_HIGH).apply {
                    description = "实时接收好友消息与通话邀请"
                    enableVibration(true)
                    enableLights(true)
                    setShowBadge(true)
                    lockscreenVisibility = Notification.VISIBILITY_PRIVATE
                }
                manager.createNotificationChannel(ch)
            }
        }

        private fun formatMessageBody(count: Int, preview: String): String {
            val clean = preview.trim()
            val isGeneric = clean.isEmpty() || clean == "发来新消息" || clean == "发来一条新消息"
            return if (isGeneric) {
                "收到 $count 条新消息"
            } else {
                "[${count}条] $clean"
            }
        }

        private fun formatConversationTitle(baseTitle: String, count: Int): String {
            val clean = baseTitle.ifBlank { "WenHeChat" }
            return if (count > 1) "$clean（${count}条）" else clean
        }

        private fun buildPublicCountVersion(context: Context, totalCount: Int): Notification {
            val b = if (Build.VERSION.SDK_INT >= 26) {
                Notification.Builder(context, CHANNEL)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(context)
            }
            return b.setContentTitle("WenHeChat")
                .setContentText("收到 $totalCount 条新消息")
                .setSmallIcon(android.R.drawable.stat_notify_chat)
                .setNumber(totalCount)
                .setVisibility(Notification.VISIBILITY_PUBLIC)
                .build()
        }

        fun notifyMessage(
            context: Context,
            messageId: Long,
            title: String,
            body: String,
            conversationId: Long,
        ) {
            if (conversationId > 0L && isConversationMuted(context, conversationId)) return
            if (!markMessageNotified(messageId)) return
            if (!notificationsPermitted(context)) return

            val convTitle: String
            val convCount: Int
            val totalUnread: Int
            val activeConvs: Int
            val lastPreview: String
            val linesCopy: List<String>

            synchronized(notifLock) {
                ensureStatesLoadedLocked(context)
                val storedTitle = conversationTitle(context, conversationId)
                val isGroup = isGroupConversation(context, conversationId)
                val resolvedTitle = when {
                    isGroup && storedTitle.isNotBlank() -> storedTitle
                    title.isNotBlank() -> title
                    storedTitle.isNotBlank() -> storedTitle
                    else -> "WenHeChat"
                }
                val cleanBody = body.trim().ifBlank { "发来新消息" }
                val effectivePreview = if (isGroup && title.isNotBlank() && title != resolvedTitle) {
                    val tail = if (cleanBody == "发来新消息" || cleanBody == "发来一条新消息") "发来新消息" else cleanBody
                    "$title: $tail"
                } else {
                    cleanBody
                }

                val st = convStates.getOrPut(conversationId) {
                    ConvNotifState(0, resolvedTitle, effectivePreview)
                }
                st.count += 1
                st.title = resolvedTitle
                st.lastPreview = effectivePreview
                val lineEntry = if (effectivePreview == "发来新消息" || effectivePreview == "发来一条新消息") {
                    "${st.title}: 发来一条新消息"
                } else {
                    effectivePreview
                }
                st.lines.addLast(lineEntry)
                while (st.lines.size > 6) st.lines.removeFirst()

                persistStatesLocked(context)
                convTitle = st.title
                convCount = st.count
                lastPreview = st.lastPreview
                linesCopy = st.lines.toList()
                totalUnread = convStates.values.sumOf { it.count }.coerceAtLeast(convCount)
                activeConvs = convStates.size
            }

            postConversationNotification(
                context = context,
                conversationId = conversationId,
                baseTitle = convTitle,
                count = convCount,
                lastPreview = lastPreview,
                lines = linesCopy,
                totalUnread = totalUnread,
                useGroup = activeConvs >= 2,
                silent = false,
            )
            if (activeConvs >= 2) {
                postSummaryLockedSafe(context)
            } else {
                context.getSystemService(NotificationManager::class.java).cancel(SUMMARY_NOTIF_ID)
            }
        }

        private fun postConversationNotification(
            context: Context,
            conversationId: Long,
            baseTitle: String,
            count: Int,
            lastPreview: String,
            lines: List<String>,
            totalUnread: Int,
            useGroup: Boolean,
            silent: Boolean,
        ) {
            val manager = context.getSystemService(NotificationManager::class.java)
            ensureMessageChannel(manager)
            val builder = if (Build.VERSION.SDK_INT >= 26) {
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

            val displayTitle = formatConversationTitle(baseTitle, count)
            val displayText = formatMessageBody(count, lastPreview)

            builder.setContentTitle(displayTitle)
                .setContentText(displayText)
                .setCategory(Notification.CATEGORY_MESSAGE)
                .setSmallIcon(android.R.drawable.stat_notify_chat)
                .setLargeIcon(BitmapFactory.decodeResource(context.resources, R.drawable.chat_icon))
                .setContentIntent(open)
                .setNumber(count)
                .setVisibility(Notification.VISIBILITY_PRIVATE)
                .setPublicVersion(buildPublicCountVersion(context, totalUnread))
                .setAutoCancel(true)
                .setOnlyAlertOnce(silent)

            if (useGroup) {
                builder.setGroup(GROUP_MESSAGES)
            }

            if (count > 1 && lines.isNotEmpty()) {
                val style = Notification.InboxStyle()
                    .setBigContentTitle("${baseTitle.ifBlank { "WenHeChat" }}（${count}条新消息）")
                    .setSummaryText("共 $totalUnread 条未读消息")
                for (line in lines.takeLast(5)) {
                    style.addLine(line)
                }
                builder.setStyle(style)
            }

            manager.notify(notifId, builder.build())
        }

        private fun postSummaryLockedSafe(context: Context) {
            if (!notificationsPermitted(context)) return
            val snapshot: List<Triple<String, Int, String>>
            val totalUnread: Int
            synchronized(notifLock) {
                ensureStatesLoadedLocked(context)
                if (convStates.size < 2) return
                snapshot = convStates.values.map { Triple(it.title, it.count, it.lastPreview) }
                totalUnread = convStates.values.sumOf { it.count }
            }
            val manager = context.getSystemService(NotificationManager::class.java)
            ensureMessageChannel(manager)
            val builder = if (Build.VERSION.SDK_INT >= 26) {
                Notification.Builder(context, CHANNEL)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(context).setPriority(Notification.PRIORITY_HIGH)
            }
            val launch = Intent(context, MainActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            }
            val open = PendingIntent.getActivity(
                context, SUMMARY_NOTIF_ID, launch,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            )
            val summaryText = "${snapshot.size} 个会话共收到 $totalUnread 条新消息"
            val style = Notification.InboxStyle()
                .setBigContentTitle("WenHeChat（${totalUnread}条未读）")
                .setSummaryText(summaryText)
            for ((name, cnt, preview) in snapshot.takeLast(5)) {
                style.addLine("${name.ifBlank { "会话" }}（${cnt}条）: ${formatMessageBody(cnt, preview)}")
            }
            manager.notify(
                SUMMARY_NOTIF_ID,
                builder.setContentTitle("WenHeChat")
                    .setContentText(summaryText)
                    .setCategory(Notification.CATEGORY_MESSAGE)
                    .setSmallIcon(android.R.drawable.stat_notify_chat)
                    .setLargeIcon(BitmapFactory.decodeResource(context.resources, R.drawable.chat_icon))
                    .setContentIntent(open)
                    .setNumber(totalUnread)
                    .setGroup(GROUP_MESSAGES)
                    .setGroupSummary(true)
                    .setOnlyAlertOnce(true)
                    .setStyle(style)
                    .setVisibility(Notification.VISIBILITY_PRIVATE)
                    .setPublicVersion(buildPublicCountVersion(context, totalUnread))
                    .setAutoCancel(true)
                    .build()
            )
        }

        fun notify(context: Context, text: String, title: String = "WenHeChat", conversationId: Long = 0L) {
            if (!notificationsPermitted(context)) return
            val manager = context.getSystemService(NotificationManager::class.java)
            ensureMessageChannel(manager)
            val builder = if (Build.VERSION.SDK_INT >= 26) {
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

        private fun sanitizePollPreview(raw: String): String {
            val s = raw.trim()
            return when {
                s == "[图片]" || s == "[视频]" || s == "[动画表情]" || s == "[文件]" -> s
                s.startsWith("[文件]") -> "[文件]"
                else -> "发来新消息"
            }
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
                var totalCount = 0
                val unreadRows = mutableListOf<Triple<Long, String, Pair<Int, String>>>()
                val readConvIds = mutableSetOf<Long>()
                val mutedIds = mutableSetOf<String>()
                val groupIds = mutableSetOf<String>()
                val metaEditor = context.getSharedPreferences(META_PREFS, Context.MODE_PRIVATE).edit()
                val stamp = StringBuilder(creds.myPid)

                for (i in 0 until data.length()) {
                    val row = data.getJSONObject(i)
                    val cid = row.optLong("id")
                    val muted = row.optBoolean("muted", false)
                    val type = row.optString("type", "single")
                    val dispName = row.optString("displayName", "").ifBlank { "WenHeChat" }
                    if (cid > 0L) {
                        metaEditor.putString("title_$cid", dispName)
                        if (muted) mutedIds.add(cid.toString())
                        if (type == "group") groupIds.add(cid.toString())
                    }
                    val n = row.optInt("unread")
                    if (muted || n <= 0) {
                        if (cid > 0L) readConvIds.add(cid)
                        continue
                    }
                    totalCount += n
                    val preview = sanitizePollPreview(row.optString("lastMessage", ""))
                    unreadRows.add(Triple(cid, dispName, Pair(n, preview)))
                    stamp.append('|').append(cid).append(':').append(n).append(':').append(row.optString("lastMessageAt"))
                }
                metaEditor.putStringSet("mutedIds", mutedIds)
                metaEditor.putStringSet("groupIds", groupIds)
                metaEditor.apply()

                val latestCreds = readCreds(context)
                if (isStopped() || latestCreds.token != creds.token || !latestCreds.alerts) return

                val cache = context.getSharedPreferences("notification", Context.MODE_PRIVATE)
                val newStamp = stamp.toString()
                val changed = cache.getString("stamp", "") != newStamp

                // 同步本地条数状态并清理已读会话通知
                val manager = context.getSystemService(NotificationManager::class.java)
                val clearedIds = mutableListOf<Long>()
                synchronized(notifLock) {
                    ensureStatesLoadedLocked(context)
                    for (cid in readConvIds) {
                        if (convStates.remove(cid) != null) clearedIds.add(cid)
                    }
                    for ((cid, name, pair) in unreadRows) {
                        val (n, preview) = pair
                        val existing = convStates[cid]
                        if (existing == null) {
                            convStates[cid] = ConvNotifState(n, name, preview).apply {
                                lines.addLast(formatMessageBody(n, preview))
                            }
                        } else {
                            existing.count = maxOf(existing.count, n)
                            existing.title = name
                            existing.lastPreview = preview
                        }
                    }
                    persistStatesLocked(context)
                }
                for (cid in clearedIds) {
                    manager.cancel(notifIdFor(cid))
                }

                if (totalCount > 0 && changed && notificationsPermitted(context)) {
                    val useGroup = unreadRows.size >= 2
                    for ((idx, item) in unreadRows.withIndex()) {
                        val (cid, name, pair) = item
                        val (n, preview) = pair
                        val stLines = synchronized(notifLock) {
                            convStates[cid]?.lines?.toList() ?: emptyList()
                        }
                        postConversationNotification(
                            context = context,
                            conversationId = cid,
                            baseTitle = name,
                            count = n,
                            lastPreview = preview,
                            lines = stLines,
                            totalUnread = totalCount,
                            useGroup = useGroup,
                            silent = idx > 0,
                        )
                    }
                    if (useGroup) {
                        postSummaryLockedSafe(context)
                    } else {
                        manager.cancel(SUMMARY_NOTIF_ID)
                    }
                } else if (totalCount == 0) {
                    manager.cancel(SUMMARY_NOTIF_ID)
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
