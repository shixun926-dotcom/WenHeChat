# WenHeChat v0.4.3 (build 12) 发布说明

## 核心修复与改进

1. **Android 后台持久在线与实时消息提醒重构**
   - 原生层新增独立于 Flutter UI 线程的 `remoteMessaging` 前台服务（[ChatNotifyService.kt](../flutter/chat_app/android/app/src/main/kotlin/com/wenheblue/chat_app/ChatNotifyService.kt)），内置纯 Kotlin RFC-6455 TLS WebSocket 长连接、30 秒服务端心跳应答、网络切换（Wi-Fi/5G）立即重连与未读补拉；锁屏或切出应用后仍持续保持在线并实时弹出高优先级横幅通知。
   - 独立本地凭据存储与 200 条消息 ID 去重（[UnreadJob.kt](../flutter/chat_app/android/app/src/main/kotlin/com/wenheblue/chat_app/UnreadJob.kt)），避免原生与 Flutter 双通道重复提醒。
   - 主页按返回键改用 `moveTaskToBack(true)` 转入后台驻留（[conversations_screen.dart](../flutter/chat_app/lib/screens/conversations_screen.dart)），不再销毁界面引擎与连接，彻底消除每次回到应用都要重连的问题。
   - 切回前台时前端 WebSocket 主动发送 `ping` 3 秒探活（[chat_socket.dart](../flutter/chat_app/lib/chat_socket.dart)），设置页新增「后台在线」实时连接状态徽标（[settings_screen.dart](../flutter/chat_app/lib/screens/settings_screen.dart)）。

2. **应用内更新抗切换下载与断点续传**
   - Android 直连默认托管至系统 `DownloadManager`（运行在系统下载进程，切到其他软件或锁屏绝不中断，下载完成自动校验 SHA-256 并调起安装器）（[UpdateDownloadService.kt](../flutter/chat_app/android/app/src/main/kotlin/com/wenheblue/chat_app/UpdateDownloadService.kt)）。
   - 配置代理或系统下载异常时自动切换至前台服务 + `.part` HTTP `Range` 断点续传，切后台被系统限流时保留已下载字节并转为暂停态，返回应用自动续传或点击「继续下载」无缝接着下（[update_dialog.dart](../flutter/chat_app/lib/widgets/update_dialog.dart)）。

## 发布产物与校验值

| 平台 | 文件名 | 大小（字节） | SHA-256 |
| --- | --- | ---: | --- |
| Android | `WenHeChat-0.4.3-android.apk` | `54078604` | `7c0405d04c6c5b1bf8a4160d6b06ae1e50d90de3b0720c702aefba6a125a3bbf` |
| Windows (x64) | `WenHeChat-0.4.3-win-x64.zip` | `661807` | `eef3bcdca331e6d5a87ae7ce8f14332ee8d1f2ea88dd80d2fe9a788fb62df7ea` |
