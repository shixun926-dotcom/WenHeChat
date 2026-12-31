# WenHeChat v0.5.4（Build 21）版本更新说明

- **版本号**：`0.5.4`（Build `21`）
- **发布平台**：Windows 桌面端（WebView2）、Android 客户端（Flutter + 原生 Kotlin 视频播放/缩略图）、Spring Boot 服务端与 Nginx 配置
- **发布状态**：已上线（支持应用内自动检测并更新）

---

## 一、本次核心修复与新增功能

### 1. 修复安卓端单聊不显示头像
- **根因**：此前 `MessageBubble` 仅在 `!mine && group` 条件下渲染头像，导致单聊双方以及群聊本人均不显示头像。
- **修复**：
  - [message_bubble.dart](../flutter/chat_app/lib/widgets/message_bubble.dart) 与 [chat_screen.dart](../flutter/chat_app/lib/screens/chat_screen.dart) 全面升级为双侧头像布局（单聊、群聊均在左侧展示对方头像、右侧展示本人头像），连续发言保持头像列对齐。
  - 点击对方头像可查看个人资料，点击本人头像可进入个人信息编辑页；自动兜底读取会话成员头像与本地最新头像。

### 2. 修复安卓端图片无法放大
- **根因**：此前 [image_preview_screen.dart](../flutter/chat_app/lib/screens/image_preview_screen.dart) 将 `InteractiveViewer` 嵌套在 `Center -> Hero` 内部，导致可响应捏合手势的命中区域被压缩到图片本身的小矩形内（横屏截屏在竖屏手机上高度极窄，双指几乎无法落在有效区内）。
- **修复**：
  - 将 `InteractiveViewer` 提升至全屏 `Positioned.fill` 视口（`minScale: 0.8`，`maxScale: 8.0`），全屏任意位置双指捏合缩放与拖拽均顺畅响应。
  - 新增**双击任意位置平滑放大/还原**（`1× ↔ 3×`）、顶部实时缩放百分比提示，以及底部悬浮控制条（**缩小 / 放大 / 还原 / 保存无损原图**）。

### 3. 彻底解决 PC 与安卓双端图片模糊问题
- **根因排查（4 处叠加导致）**：
  1. 安卓选图上传时强制 `maxWidth: 1600, imageQuality: 82` 有损降质；
  2. PC 端上传大于 `260 KB` 的截屏 PNG 时被转码为有损 WebP，引入文字彩边模糊；
  3. 双端气泡均使用 OSS `l_1080` / `l_1200`（按长边裁切）+ 二次有损 WebP，导致竖屏长截屏宽度被压至 ~350 px；
  4. PC 端 CSS `image-rendering: -webkit-optimize-contrast` 禁用 Chromium 双三次插值缩放，导致文字锯齿模糊；安卓端未开启 `FilterQuality.high`。
- **修复方案**：
  - **服务端**：聊天图片大小上限从 `5 MB` 提升至 **`10 MB`**（[OssStorageService.java](../server-chat-module/src/main/java/cn/wenheblue/blog/service/OssStorageService.java)），Nginx `client_max_body_size` 升级至 `35m`。
  - **无损直发**：PC 端 `≤ 3.5 MB` 标准图片原字节直发不压缩（超大图温和缩放至 `3200px / 0.94`）；安卓端移除 `maxWidth: 1600, imageQuality: 82` 强制压缩（仅超过 `10 MB` 时走原生高画质缩放）。
  - **高清直显**：双端聊天页图片直接加载高清原图（配合阿里云内网 OSS 专线与 1 年 `immutable` 缓存），PC 端移除 `-webkit-optimize-contrast`，安卓端开启 `FilterQuality.high` 且改用 `BoxFit.contain` 不裁切截屏，点击看图 0 ms 秒开。

### 4. 新增「拍摄」功能（高清拍照 + 15 秒内短视频）
- **服务端**：
  - 新增 `POST /api/chat/video`（支持 MP4 / MOV / WebM 魔数校验，上限 `25 MB`，存储于阿里云 OSS `chat/yyyy/MM/`）。
  - [ChatService.java](../server-chat-module/src/main/java/cn/wenheblue/blog/chat/ChatService.java) 原生支持 `kind = "video"` 消息类型（会话列表/引用预览显示 `[视频]`，保留时长信息）。
- **PC 端**：
  - 输入区工具栏新增「拍摄」按钮，打开暗色相机取景弹窗（支持「拍照」与「录视频 15s」模式切换、多摄像头切换、实时 `00:00 / 00:15` 倒计时进度条、到时自动停止与发前预览）。
  - 聊天页支持视频气泡（首帧封面 + 播放图标 + 时长角标），点击打开内置独立视频播放器并支持另存为、右键转发/引用/撤回/删除；CSP 补充 `media-src 'self' https: blob:`。
- **安卓端**：
  - 输入栏新增「拍摄」按钮，弹出「拍摄照片」与「拍摄视频（15 秒内）」选项；原生 Kotlin `MainActivity` 通过 `MediaMetadataRetriever` 严格校验时长（≤ 15 秒）并异步提取/缓存视频首帧封面。
  - 新增原生全屏硬件解码视频播放器 [VideoPlayerActivity.kt](../flutter/chat_app/android/app/src/main/kotlin/com/wenheblue/chat_app/VideoPlayerActivity.kt)，点击聊天视频气泡即刻流畅播放。

---

## 二、构建产物与校验信息

| 平台 | 文件名 | 大小 | SHA-256 |
| --- | --- | ---: | --- |
| Windows x64 | `WenHeChat-0.5.4-win-x64.zip` | 708,728 B (~0.68 MB) | `74caabb6e9dd999f1737b65faec136e7cec630970f3d2e60fc2449f374b5fe57` |
| Android APK | `WenHeChat-0.5.4-android.apk` | 55,047,376 B (~52.5 MB) | `fe9621c78a26a5e3d3a11f3f9cf1d629eef6ba82df55f0fb23c654fd3ceb497b` |

---

## 三、验证记录

- **服务端测试**：`mvn clean package` — 34/34 单元测试通过（含视频魔数识别与非法视频拦截测试）。
- **PC 端验证**：`node --check chat.js` 通过；无头 Edge CDP 回归 0 报错（验证原图无损直显、视频气泡与时长角标、拍摄弹窗照片/15s 视频切换）。
- **Android 端测试**：`flutter test --no-pub` — 23/23 单元测试与 Widget 测试通过（含单聊双侧头像、拍摄底部菜单、全屏 `ImagePreviewScreen` 8× 缩放与视频气泡渲染）。
