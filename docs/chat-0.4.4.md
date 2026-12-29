# WenHeChat v0.4.4 (build 13) 发布说明

## 核心修复与改进

### Android 端
1. **后台保活通道与断线恢复升级**
   - [ChatNotifyService.kt](../flutter/chat_app/android/app/src/main/kotlin/com/wenheblue/chat_app/ChatNotifyService.kt)：将保活通知通道由 `IMPORTANCE_MIN` 升级为 `keepalive_v2`（`IMPORTANCE_LOW`，静音无弹窗但立即展示），并启用 Android 12+ `FOREGROUND_SERVICE_IMMEDIATE` 与 `android:stopWithTask="false"`；修复切回前台时 `kickReconnect` 的 2 秒退避竞态，实现毫秒级重连。
   - [KeepaliveReceiver.kt](../flutter/chat_app/android/app/src/main/kotlin/com/wenheblue/chat_app/KeepaliveReceiver.kt) & [BootReceiver.kt](../flutter/chat_app/android/app/src/main/kotlin/com/wenheblue/chat_app/BootReceiver.kt)：新增 2 分钟低功耗 `AlarmManager.setAndAllowWhileIdle` 后台兜底唤醒与任务划掉自恢复机制，在原生连接暂时断开时自动补拉未读并发出提醒。
2. **国产 ROM 后台冻结自动检测与一键直达「应用启动管理」**
   - [MainActivity.kt](../flutter/chat_app/android/app/src/main/kotlin/com/wenheblue/chat_app/MainActivity.kt)：新增后台冻结自动探测与荣耀/华为/小米/OPPO/vivo 各品牌「应用启动管理 / 自启动 / 无限制后台」一键直达跳转。
   - [conversations_screen.dart](../flutter/chat_app/lib/screens/conversations_screen.dart) & [settings_screen.dart](../flutter/chat_app/lib/screens/settings_screen.dart)：检测到系统在后台强行冻结连接时在消息页展示可一键开启权限的提示横幅；设置页新增常驻「后台运行权限（防断连）」入口与实时状态徽标（后台在线 / 曾被冻结）。

### Windows 端
1. **修复长消息导致聊天输入框与左下角个人栏被顶出窗口的问题**
   - [chat.css](../desktop/chat/web/chat.css)：将 `body` 与 `#app` 显式锁定为 `grid-template-rows: minmax(0, 1fr)` + `min-height: 0; overflow: hidden;`，确保消息记录与会话列表严格在各自容器内独立滚动，底部打字框与个人设置栏永不被顶出视口。
2. **细节修正**
   - 修正文件消息气泡右侧下载箭头方向为向下（`↓`）。

## 发布产物与校验值

| 平台 | 文件名 | 大小（字节） | SHA-256 |
| --- | --- | ---: | --- |
| Android | `WenHeChat-0.4.4-android.apk` | `54111584` | `062e77fffd05327a1ada54e6f04796e8495b3686c12372a5b03f6566f96b96f5` |
| Windows (x64) | `WenHeChat-0.4.4-win-x64.zip` | `661849` | `0d3868c9c4a33d93fbb74d0a898ea9beb24091267f9f14327ccaa731ed13e676` |
