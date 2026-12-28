# WenHeChat 0.3.2 更新说明

本版围绕三项重点完成升级：**全端摄像头 / 麦克风及音视频适配**、**Windows `.exe` 混合格式猫咪图标修复**，以及**应用内版本更新推送、校验与下载安装框架**。

---

## 一、核心变更

### 1. 摄像头、麦克风与音视频全端适配

- **共享 WebRTC 媒体层（`flutter/chat_app/android/app/src/main/assets/rtc/`，同步至 `ios/Runner/rtc/` 并由 Windows `build.ps1` 自动打包）**：
  - 统一兼容三端桥接：`window.AndroidCall`、`window.webkit?.messageHandlers?.iOSCall` 与 Windows iframe `parent.postMessage`。
  - 默认开启回声消除（`echoCancellation`）、噪声抑制（`noiseSuppression`）与自动增益（`autoGainControl`），支持传入首选 `audioDeviceId` / `videoDeviceId`。
  - 采集降级容错：`OverconstrainedError` 自动回退 `{ video: true }`；摄像头缺失、被占用或未授权（`NotFoundError` / `NotReadableError` / `NotAllowedError`）时自动降级为语音通话并给出中文提示。
  - 细化 `NotAllowedError` / `NotFoundError` / `NotReadableError` / `OverconstrainedError` / `SecurityError` 错误文案。
  - 新增**前后摄 / 多摄像头切换**（基于 `RTCRtpSender.replaceTrack()` 无缝替换轨道，移动端前置镜像、后置取消镜像；桌面端循环切换 `videoinput`）。
  - 新增**扬声器 / 听筒切换**按钮，并与原生音频路由联动；新增 `setMuted` 与 `autoAccept: true` 支持，配合 iOS CallKit 静音同步及免二次点击接听。
  - `disconnected` 状态增加 8 秒宽限计时器避免弱网瞬间挂断；样式补充安全区适配（`env(safe-area-inset-*)`）与按钮自动换行。
- **Windows 桌面端（`desktop/chat/`）**：
  - `Program.cs` 明确放行 `https://chat-desktop.invalid/` 来源的 Camera 与 Microphone 权限请求，拒绝其他来源。
  - 设置页新增「摄像头与麦克风检测」面板：实时枚举麦克风/摄像头、选择并保存默认通话设备、本地画面预览与麦克风实时音量条（`AudioContext` + `AnalyserNode`），关闭弹窗自动释放媒体流。
- **Android 原生（`CallWindow.kt`）**：
  - 进入通话切换 `AudioManager.MODE_IN_COMMUNICATION`，按 API 26+ `AudioFocusRequest`（低版本回退旧接口）申请通话音频焦点；按 API 31+ `setCommunicationDevice`（低版本回退 `isSpeakerphoneOn`）切换扬声器/听筒；结束通话自动恢复音频状态与焦点。
  - 补全 `setSpeaker` `@JavascriptInterface`、禁用多窗口弹窗；用户拒绝摄像头权限但允许麦克风时，仅放行音频采集并配合页面自动降级为语音通话。
- **iOS 原生（`CallViewController.swift` + `CallKitManager.swift` + `PushManager.swift`）**：
  - 新增 `CallViewController.swift`：通过 `WKURLSchemeHandler` 在 `wenhecall://localhost/` 安全上下文加载随包 `rtc/*` 资源（绝不注入站点 Token），实现 `WKUIDelegate.requestMediaCapturePermissionFor`（iOS 15+）与 `iOSCall` 消息桥接（`ready` / `speaker` / `mute` / `closed` / `call`）。
  - 打通 `CallKitManager` ↔ `CallViewController` 双向静音同步，页面挂断时同步结束 CallKit 系统界面；Flutter `chat_socket.dart` 补齐 iOS 去电 `startCallMedia`、来电 CallKit 接听 `autoAccept`（等待 `pc` 就绪后才回传 `accept` 信令，避免 `offer` 抢跑）与冷启动接听缓存。
  - 注：当前构建环境为 Windows，macOS / Xcode 编译签名与 iPhone 真机通话尚需在 macOS 环境验证。

### 2. Windows `.exe` 混合格式猫咪图标

- 核验 `0.3.1` 的 `WenHeChat.exe` 已嵌入猫咪图标，但 7 档尺寸均为 PNG-in-ICO 编码，在部分资源管理器缩略图/旧缓存视图下兼容性不如传统 DIB。
- `desktop/chat/build.ps1` 升级为生成**混合格式 Win32 ICO**：`16 / 24 / 32 / 48 / 64 / 128px` 使用 32bpp DIB BMP（含 Alpha 与 AND 掩码），`256px` 保留 PNG 格式。
- 若本机 Windows 仍显示旧图标，请将新版压缩包解压到**新文件夹**，或按 `F5` / 重建资源管理器图标缓存。

### 3. 应用内版本更新推送、校验与下载安装

> 从本版开始，后续发布新版本（如 `0.3.3`）无需手动通知用户去网页下载：客户端会在启动/登录时自动检查更新，在线客户端还会通过 WebSocket 实时收到更新弹窗，直接下载、校验并调起安装。

- **服务端（零新增依赖）**：
  - 新增 `ChatUpdateService`、`ChatUpdateEvent`，`BlogProperties` / `application.yml` 新增 `blog.chat.update.manifest-path`（环境变量 `CHAT_UPDATE_MANIFEST`，默认 `./data/chat-updates.json`）。
  - `GET /api/chat/update?platform=windows|android|ios&currentVersion=0.3.2&build=5`：公开只读接口，基于 `mtime` 缓存读取清单并返回是否有新版本、版本号、构建号、强制更新标志、更新说明、主/备镜像下载地址、SHA-256 与文件大小。
  - `POST /api/chat/admin/release`：使用 `X-Chat-Admin-Token` 校验，强制无认证信息的 `https://` 地址、SemVer 版本号与 64 位十六进制 SHA-256（iOS 可留空），原子写入清单并通过 `ChatWebSocketHandler` 向所有在线会话实时广播 `{"type":"update","release":...}`。
- **Windows 桌面端**：
  - `chat.js` / `index.html`：登录后自动静默检查更新、支持设置页手动「检查更新」、实时响应 WebSocket `update` 帧，支持 `force` 强制弹窗与备用镜像按钮。
  - `Program.cs`：原生 `update:<url>|<sha256>|<version>` 处理器启用 TLS 1.2 并复用当前代理，流式下载并回传 `updateProgress:<pct>`，严格校验 SHA-256、解压确认包含 `WenHeChat.exe`、弹窗确认后拉起临时 PowerShell 脚本等待当前进程退出、覆盖文件、自动重启并清理临时文件。
- **Android 端**：
  - `AndroidManifest.xml` 新增 `REQUEST_INSTALL_PACKAGES` 与 `FileProvider`（`res/xml/file_paths.xml` 仅暴露 `cache/updates/`）。
  - `MainActivity.kt` 新增 `downloadUpdate` 通道方法：HTTPS 下载（复用代理）、回传下载进度、严格校验 SHA-256（失败即删文件）、Android 8+ 未授权未知应用安装时引导系统设置页，通过 `FileProvider` 调起覆盖安装。
  - Flutter 新增 `UpdateInfo`、`ApiClient.checkUpdate()`、`UpdateDialog`、会话页自动/推送弹窗与设置页「检查更新」入口。
- **iOS 端**：
  - 遵循系统安全策略，应用内弹窗点击「前往更新」调用 `openExternalUrl` 打开 TestFlight / App Store 等 `https://` 地址。

---

## 二、后续发版操作示例（无需重启服务端）

上传客户端安装包到 HTTPS 地址（如 GitHub / Gitee Release）并计算 SHA-256 后，管理员调用：

```bash
curl -X POST "https://wenheblue.cn/api/chat/admin/release" \
  -H "Content-Type: application/json" \
  -H "X-Chat-Admin-Token: <你的管理员令牌>" \
  -d '{
    "platform": "windows",
    "latestVersion": "0.3.3",
    "latestBuild": 6,
    "force": false,
    "releaseNotes": "1. 优化体验\n2. 修复问题",
    "downloadUrl": "https://github.com/<owner>/<repo>/releases/download/v0.3.3/WenHeChat-0.3.3-win-x64.zip",
    "mirrorUrl": "https://gitee.com/<owner>/<repo>/releases/download/v0.3.3/WenHeChat-0.3.3-win-x64.zip",
    "sha256": "<64位小写SHA-256>",
    "sizeBytes": 123456
  }'
```

> 服务端 `CHAT_UPDATE_MANIFEST` 默认写在 `./data/chat-updates.json`（与已有 `www-data` 可写的 `data/chat-files/` 同级，请确保部署前目录权限允许 `www-data` 写入）。

---

## 三、线上部署与验证记录（2026-12-28）

- **备份**：旧版 `0.3.1` 服务端 JAR 已备份至 `/opt/wenheblue/backups/chat032-20261228114508/`（及同目录 `blog-server-1.0.0.jar.bak-pre032-20261228114508`）。
- **部署**：已上传并原子替换 `/opt/wenheblue/server/blog-server-1.0.0.jar`（SHA-256 `cce301f5ea97f6b051554b47a223c22c010cc2c95682cb673850834ef207dfd9`），`blog-server` 重启后 56s 就绪（运行用户 `www-data`，`WorkingDirectory=/opt/wenheblue/server`，`/opt/wenheblue/server/data/` 已确认归属 `www-data:www-data` 可写 `chat-updates.json`）。
- **线上验收**：
  - `OPTIONS /api/chat/update`（`Origin: https://chat-desktop.invalid`）：`HTTP 200`，正确放行桌面端来源。
  - `GET /api/chat/update?platform=windows&currentVersion=0.3.1&build=4` 及 `android`：`HTTP 200`，`code=0`，`hasUpdate=false`（待后续发版时写入清单）。
  - `POST /api/chat/admin/release`（无效令牌）：`HTTP 400`，`code=4000`（`管理令牌无效或未配置`）。
  - `GET /api/chat/rtc`：`HTTP 401` JSON；`GET /`：`HTTP 200`；`WS /ws/chat?ticket=invalid`：`HTTP 101` 并以 `1008` 正常拒绝。
- **客户端构建与校验**：
  - 服务端 `mvn package` **27/27** 通过；Flutter `flutter test --no-pub` **5 通过 / 1 可选跳过**、`flutter analyze --no-pub` 0 error / 0 warning。
  - Windows `0.3.2.0`（混合格式 6 档 DIB + 256px PNG 猫咪 ICO）通过真实 WebView2 加载验证；Android `0.3.2`（`versionCode=5`）通过 `aapt2` 与 `apksigner` 校验（保持同证书支持覆盖升级）。

---

## 四、待真机与 macOS 补验项

- **macOS / Xcode**：编译签名包含 `CallViewController.swift`、`rtc/` 文件夹、`CallKitManager.swift` 与 `PushManager.swift` 的 iOS 包。
- **真机音视频**：在双端真实设备验证摄像头前后切换、拒绝摄像头降级语音、扬声器/听筒路由、蓝牙耳机与弱网断线重连。
- **真实跨版本升级**：向已上线的 `0.3.2` 服务端发布一条新版本清单（如 `0.3.3`），在 Windows 与 Android 上端到端验证弹窗、进度条、SHA-256 校验与覆盖重启。
