package com.wenheblue.chat_app

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.SystemClock

/**
 * 后台低功耗定时唤醒兜底（使用 setAndAllowWhileIdle，无需额外精确闹钟权限）：
 * 当系统暂时休眠或回收连接时，定期唤醒拉起原生后台服务，并在未连接时补拉一次未读消息发通知。
 */
class KeepaliveReceiver : BroadcastReceiver() {
    companion object {
        private const val ACTION_TICK = "com.wenheblue.chat_app.KEEPALIVE_TICK"
        private const val REQ_CODE = 5198
        private const val INTERVAL_MS = 2 * 60 * 1000L

        private fun pendingIntent(context: Context): PendingIntent {
            val intent = Intent(context, KeepaliveReceiver::class.java).setAction(ACTION_TICK)
            return PendingIntent.getBroadcast(
                context,
                REQ_CODE,
                intent,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
        }

        fun schedule(context: Context, delayMs: Long = INTERVAL_MS) {
            val creds = UnreadJob.readCreds(context)
            if (!creds.alerts || creds.token.isBlank() || !creds.baseUrl.startsWith("https://")) {
                cancel(context)
                return
            }
            val am = context.getSystemService(AlarmManager::class.java) ?: return
            val triggerAt = SystemClock.elapsedRealtime() + delayMs.coerceAtLeast(3000L)
            val pi = pendingIntent(context)
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    am.setAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, triggerAt, pi)
                } else {
                    am.set(AlarmManager.ELAPSED_REALTIME_WAKEUP, triggerAt, pi)
                }
            } catch (_: Exception) {}
        }

        fun cancel(context: Context) {
            try {
                context.getSystemService(AlarmManager::class.java)?.cancel(pendingIntent(context))
            } catch (_: Exception) {}
        }
    }

    override fun onReceive(context: Context, intent: Intent?) {
        val creds = UnreadJob.readCreds(context)
        if (!creds.alerts || creds.token.isBlank() || !creds.baseUrl.startsWith("https://")) {
            cancel(context)
            return
        }
        // 续约下一次兜底唤醒
        schedule(context)

        // 若开启常驻后台实时连接且服务未运行/断线，尝试拉起或唤醒；否则静默使用 HTTP 未读补拉（零常驻通知）
        if (creds.bgKeepalive) {
            if (!ChatNotifyService.isRunning) {
                ChatNotifyService.sync(context, true)
            } else if (!ChatNotifyService.wsConnected) {
                ChatNotifyService.kickReconnect(context)
            }
        }

        // 若当前在后台且原生 WS 尚未连上（或用户选择静默定时轮询），用 HTTP 补拉一次未读，避免漏提醒
        if (!ChatNotifyService.activityResumed && (!creds.bgKeepalive || !ChatNotifyService.wsConnected)) {
            val pending = goAsync()
            Thread({
                try {
                    UnreadJob.pollUnreadAndNotify(context)
                } catch (_: Exception) {
                } finally {
                    pending.finish()
                }
            }, "wenhe-alarm-poll").start()
        }
    }
}
