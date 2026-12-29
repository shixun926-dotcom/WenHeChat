# WenHeChat v0.4.5 (build 14) 发布说明

## 核心修复与改进

1. **修复退出登录与新建对话底部弹窗透明遮挡问题（Android / Flutter）**
   - [conversations_screen.dart](../flutter/chat_app/lib/screens/conversations_screen.dart)：为「退出登录」确认弹窗与「开始新对话」底部弹窗补齐标准 `AppSheet` 毛玻璃容器，解决因透明主题直接透出底层导航栏且文字对比度不足的问题；退出登录主操作改为高对比度红色 `FilledButton`。
   - [ui.dart](../flutter/chat_app/lib/utils/ui.dart)：提升 `AppSheet` 磨砂白底不透明度（`0xEEFFFFFF`），确保在深色遮罩和底部浮动导航栏之上依然清晰通透。
   - [sheet_parts.dart](../flutter/chat_app/lib/widgets/sheet_parts.dart)：`SheetHandle` 拖动条内置 `Center` 居中包裹，避免在 `CrossAxisAlignment.stretch` 列中被横拉为通栏灰条。
2. **累计包含 `v0.4.2` – `v0.4.4` 稳定化成果**
   - Android 独立原生 `remoteMessaging` 后台 WebSocket 长连接、返回键退居后台驻留、2 分钟低功耗定时唤醒兜底、国产 ROM 后台冻结自动检测与一键直达「应用启动管理」、系统 `DownloadManager` + `.part` HTTP Range 断点续传更新引擎、聊天列表不穿过打字框。
   - Windows 端 CSS Grid 视口高度锁定（长聊天记录不再顶出底部打字框与个人栏）、文件气泡下载箭头方向修正。

## 发布产物与校验值

| 平台 | 文件名 | 大小（字节） | SHA-256 |
| --- | --- | ---: | --- |
| Android | `WenHeChat-0.4.5-android.apk` | `54111584` | `309a64b26cc11f9930913a2730b5b2ebdc2307216edc1f1a5327411b39690de4` |
| Windows (x64) | `WenHeChat-0.4.5-win-x64.zip` | `661849` | `86ee1b736c54e2e95e776fe8c7818b521ec801168db352af570412606bbd3430` |
