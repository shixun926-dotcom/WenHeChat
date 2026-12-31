# WenHeChat v0.5.6 (Build 23) 发布说明

## 核心更新

1. **微信风格图片与视频发送加载进度环（Android + Windows PC）**
   - **真实分片上传进度**：Flutter 端新增分片流式 Multipart 上传（[api.dart](../flutter/chat_app/lib/api.dart)），Windows 端新增视频 XHR 上传进度追踪（[chat.js](../desktop/chat/web/chat.js)），进度环弧度随实际网络上传字节顺时针实时推进。
   - **照片上传样式**：发送照片时原图/缩略图保持清晰对比度，中央叠加极简暗层与纯白微信风格圆形进度环（空心圆环，去除冗余「发送中」文字与进度条胶囊）。
   - **视频上传样式**：发送视频时首帧缩略图立即呈现（自动按旋转元数据识别竖屏/横屏比例），中央叠加纯白圆形进度环 + 双竖暂停图标（`||`），右下角改为无胶囊纯净白字时长（如 `0:02`）；上传完成后平滑切换为圆形播放按钮。

2. **移除 Android 状态栏「在线 · 实时接收新消息」常驻打扰**
   - [ChatNotifyService.kt](../flutter/chat_app/android/app/src/main/kotlin/com/wenheblue/chat_app/ChatNotifyService.kt)：删除旧版会在顶部状态栏常驻图标的 `keepalive_v1` / `keepalive_v2` 通道，改用 `keepalive_silent_v3`（`IMPORTANCE_MIN` + `VISIBILITY_SECRET` + `FOREGROUND_SERVICE_DEFERRED` + `setOnlyAlertOnce(true)` + `setOngoing(false)`），彻底消除顶部状态栏图标、锁屏卡片及重连反复刷新「在线 · 实时接收新消息」的打扰。
   - [settings_screen.dart](../flutter/chat_app/lib/screens/settings_screen.dart) & [MainActivity.kt](../flutter/chat_app/android/app/src/main/kotlin/com/wenheblue/chat_app/MainActivity.kt)：设置页新增「后台实时连接」开关（关闭后切换为无前台服务的低功耗定时检查）及「隐藏通知栏静默占位」一键直达单通道关闭入口（关闭该静默通道不影响「新消息提醒」正常弹出）。

3. **消息提醒通知精确显示收到条数（Android + Windows PC）**
   - [UnreadJob.kt](../flutter/chat_app/android/app/src/main/kotlin/com/wenheblue/chat_app/UnreadJob.kt)：新增持久化按会话未读条数统计与通知分组汇总；同一会话连续收到多条消息时动态累加并展示条数（如标题 `FIRYEE（3条）`、正文 `收到 3 条新消息` 或 `[3条] [图片]` / `[3条] [视频]`，展开支持 `InboxStyle` 列表，锁屏安全版本亦显示 `收到 N 条新消息`）；多会话同时未读时自动生成聚合摘要（`2 个会话共收到 5 条新消息`）；进入会话或在 PC 端已读后自动清零对应会话计数并消除过期通知；免打扰会话自动静默。
   - [chat.js](../desktop/chat/web/chat.js)：Windows 托盘消息提醒同步支持按会话与全局未读条数累加显示。

## 自动化测试与验收

- **Flutter 自动化测试**：`flutter test --no-pub` 全部通过（**31 passed / 1 skipped / 0 failed**），含新增 3 项针对微信图片进度环、视频暂停进度环及真实本地 HTTP 分片上传进度回调的单测与组件测试。
- **Windows 前端语法检查**：`node --check desktop/chat/web/chat.js` 通过。

## 发布产物与校验值

| 平台 | 文件名 | 大小（字节） | SHA-256 |
| --- | --- | ---: | --- |
| Android | `WenHeChat-0.5.6-android.apk` | `55440764` | `2205c7c6bbc0aef7740cf720116034d160d0e4aba1bddab577582b08e620c67a` |
| Windows (x64) | `WenHeChat-0.5.6-win-x64.zip` | `727795` | `d6f2b1b249af42ff050e97fe6697c627123b41720da4c696a33e4d700d914730` |
