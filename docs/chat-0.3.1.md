# WenHeChat 0.3.1 · 更新说明与验收

**发布日期**：2026-12-28
**版本号**：`0.3.1`（Android `versionCode: 4` / Windows `0.3.1.0`）

`0.3.1` 在 `0.3.0`（跨端正式版与猫咪品牌升级）基础上，正式引入 **iOS APNs 常规消息推送** 与 **PushKit + CallKit 系统级来电唤醒** 全链路能力，同时修复了线上 MySQL 5.7 联合唯一索引长度超限问题。

> **兼容性**：`0.3.1` 与 `0.3.0` 客户端完全互通；Android APK 沿用 `com.wenheblue.chat_app` 包名与相同 Debug 签名证书，支持从 `0.2.0` / `0.3.0` 直接覆盖升级。APNs 默认处于关闭状态（`CHAT_APNS_ENABLED=false`），未配置 Apple `.p8` 密钥时不影响现有 Windows / Android 使用。

---

## 一、版本软件包

| 文件 | 说明 |
|---|---|
| `WenHeChat-0.3.1-win-x64.zip` | 64 位 Windows 便携包（.NET Framework 4.8 + WebView2），解压全部文件后运行 `WenHeChat.exe`（未做发布者签名）。 |
| `WenHeChat-0.3.1-android.apk` | Android 内部试用包（ARM64 / ARMv7 / x86_64，`versionCode=4`，同 Debug 证书支持覆盖安装）。 |
| `blog-server-1.0.0.jar` | 对应完整后端包（仅供服务器管理员部署，不放入公开 Release 下载区）。 |

以上文件位于项目的 `releases/chat-0.3.1/`，可用同目录 `SHA256SUMS.txt` 校验。

---

## 二、核心更新内容

### 1. 服务端：APNs HTTP/2 推送、设备管理与离线来电唤醒（零新增 Maven 依赖）
- **新增设备表 `chat_push_device`**（`schema-mysql.sql` / `schema.sql`）：
  - 以 `(token_kind, device_token)` 作为联合唯一键，换号登录同一设备自动覆盖归属。
  - 修复线上 MySQL 767 字节索引限制：`token_kind` 与 `device_token` 使用 `CHARACTER SET ascii COLLATE ascii_general_ci`，索引长度降至 272 字节。
- **新增 `ApnsClient.java`**：基于 JDK 21 原生 `HttpClient`（HTTP/2）与 `SHA256withECDSAinP1363Format` 实现 `.p8` ES256 JWT 签发与 50 分钟缓存；区分 `alert` / `voip` Topic 及 Sandbox / Production 网关；识别 `410` / `Unregistered` / `BadDeviceToken` / `DeviceTokenNotForTopic` 自动清理失效令牌。
- **新增 `ChatPushService.java` 与 REST 接口**：
  - `POST /api/chat/push/devices`：注册/更新 `ios` 的 `apns` 或 `voip` 令牌。
  - `DELETE /api/chat/push/devices`：登出或关闭通知时注销（不传 `deviceToken` 则清空当前用户全部设备令牌）。
  - 隐私策略：常规通知**不携带消息正文**，仅含 `WenHeChat` 标题、发送者提示与总未读角标（`ChatService.totalUnread`）。
  - 严格白名单模式下移出成员时自动清理其推送设备。
- **离线来电唤醒与重放（`ChatCalls.java` / `ChatWebSocketHandler.java`）**：
  - `ready` 帧支持 `platform`（`ios` / `android` / `windows`）。
  - 被叫无在线 `ios` 会话时触发 VoIP 推送唤醒；已有在线 `ios` 会话则仅走 WebSocket 直投，避免重复振铃。
  - 唤醒期间通话进入待接状态并标记忙线；iPhone 上线后立即补收 `invite`；支持 `action: "sync"` 在主叫已挂断时立即通知 CallKit 结束振铃；其他设备先断线不会误杀正在唤醒中的通话。

### 2. Flutter 客户端桥接
- `store.dart`：持久化 `apnsToken` / `voipToken` / `pushEnv`（登出保留硬件令牌，便于换号重登后立即重新绑定）。
- `api.dart`：新增 `registerPushDevice` / `unregisterPushDevice`。
- `chat_socket.dart`：接入 iOS `wenhe/chat` MethodChannel；`ready` 上报 `platform`；冷启动时缓存 CallKit 接听/挂断/同步指令并在 WS 连接后自动补发；支持通知点击跳转会话与 `syncNativeState`。
- `conversations_screen.dart`：登录后自动同步缓存令牌，进入/退出会话页维护 `setActiveConversation` 抑制当前聊天的前台横幅，登出前先向服务端注销令牌。
- `settings_screen.dart`：iOS 与 Android 均展示「新消息通知」开关；iOS 关闭时仅注销 `apns` 令牌，不影响 VoIP 来电唤醒。

### 3. iOS 原生 Swift 实现（就绪待 macOS / Xcode 签名）
- 新增 `CallKitManager.swift`（`CXProvider`、`CXCallController`、`AVAudioSession`，维护 `callId ↔ UUID` 与语音/视频模式映射）。
- 新增 `PushManager.swift`（`UNUserNotificationCenterDelegate` + `PKPushRegistryDelegate`，在 VoIP 回调内同步调用 `reportNewIncomingCall` 并在完成回调执行 `completion()`，符合 iOS 13+ 强制规范）。
- 更新 `AppDelegate.swift`、`Info.plist`（麦克风权限与 `UIBackgroundModes: remote-notification / voip / audio`）、新增 `Runner.entitlements`（`aps-environment`）并在 `project.pbxproj` 注册。

### 4. Windows 客户端小幅同步
- 版本号升至 `0.3.1`（`AssemblyVersion("0.3.1.0")` 与登录页版本角标）。
- 跨域诊断文案调整为「请先升级服务端到 0.3.0 及以上」。

---

## 三、部署状态与验证结果

- **线上后端（`wenheblue.cn`）**：已部署 `blog-server-1.0.0.jar`（备份于 `/opt/wenheblue/backups/chat-apns-20261228111821/`），生产 MySQL `chat_push_device` 表（ASCII 索引）已创建并核验；`POST` / `DELETE /api/chat/push/devices` 返回 `401` JSON 并放行 `https://chat-desktop.invalid`，`/api/chat/rtc` 返回 `401` JSON，`/ws/chat` 返回 `101`，站点首页返回 `200`。
- **服务端测试**：`mvn package` **25/25** 通过（含真实 EC P-256 `.p8` ES256 P1363 JWT 验签与缓存、Topic/网关/失效令牌判定、离线 VoIP 唤醒重放/忙线/`sync`/PC 断线保活、设备换号覆盖与未读角标）。
- **客户端验证**：Windows `0.3.1` 与 Android `0.3.1+4` 均已重新构建并核对版本信息与签名摘要；`flutter test` **4 通过 / 1 可选跳过**，`flutter analyze` 无新增问题。
- **待外部环境验收**：iOS 的 Xcode 编译签名、Apple `.p8` 真实网关投递、iOS 音视频媒体层（`WKWebView`/`flutter_webrtc`）与文件选择器（`UIDocumentPickerViewController`）见 [ios-apns-callkit.md](ios-apns-callkit.md)。
