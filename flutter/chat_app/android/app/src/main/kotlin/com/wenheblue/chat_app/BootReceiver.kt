package com.wenheblue.chat_app

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/** 设备重启或应用覆盖更新后恢复后台消息连接与未读兜底任务。 */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        if (action != Intent.ACTION_BOOT_COMPLETED && action != Intent.ACTION_MY_PACKAGE_REPLACED) return
        val creds = UnreadJob.readCreds(context)
        if (creds.alerts && creds.token.isNotBlank() && creds.baseUrl.startsWith("https://")) {
            UnreadJob.schedule(context, true)
            KeepaliveReceiver.schedule(context, 10_000L)
            ChatNotifyService.sync(context, true)
        }
    }
}
