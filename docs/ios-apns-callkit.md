# WenHeChat 0.3.1 · iOS APNs 消息推送与 CallKit 来电集成手册

本文档说明 **WenHeChat `0.3.1`** 已实现的 APNs 常规消息推送、PushKit VoIP 唤醒与 CallKit 系统级来电界面，以及在 macOS / Xcode 上完成签名与真机验收的步骤。

> **当前状态**：`0.3.1` 服务端已部署至 `wenheblue.cn`，生产 MySQL `chat_push_device` 表（采用 `ascii` 字符集索引兼容 MySQL 5.7 的 767 字节限制）已创建并核验，APNs 默认关闭（`CHAT_APNS_ENABLED=false`），待上传 `.p8` 私钥与配置环境变量即可启用。由于本机为 Windows 环境，缺少 macOS、Xcode、Apple Developer 账号与 iPhone 真机，尚未执行 Xcode 编译签名及 Apple 网关真实投递联调。

---

## 一、已完成的代码清单

### 1. 服务端（`server/`，零新增 Maven 依赖）
- **数据库表**（`schema-mysql.sql` / `schema.sql`）：新增 `chat_push_device`（按 `(token_kind, device_token)` 唯一，切换账号自动覆盖设备归属）。
- **配置项**（`BlogProperties.java` / `application.yml`）：新增 `blog.chat.apns.*`，默认 `enabled: false`，未配置时与原有行为完全一致。
- **APNs 客户端**（`ApnsClient.java`）：基于 JDK 21 `HttpClient`（HTTP/2）与原生 `SHA256withECDSAinP1363Format` 实现 ES256 `.p8` JWT 签名与 50 分钟缓存；支持 `alert` 与 `voip` 推送类型；自动识别 `410` / `Unregistered` / `BadDeviceToken` / `DeviceTokenNotForTopic` 并清理失效令牌。
- **推送服务**（`ChatPushService.java`）：
  - 消息提醒异步投递，**不携带消息正文**（仅标题 `WenHeChat`、发送者昵称提示与总未读角标 `badge`）。
  - 严格白名单模式下移除成员时自动清空该用户所有推送令牌。
- **REST 接口**（`ChatController.java`）：
  - `POST /api/chat/push/devices`：注册/更新 `ios` 的 `apns` 或 `voip` 令牌。
  - `DELETE /api/chat/push/devices`：登出或关闭通知时注销（可按 `tokenKind` / `deviceToken` 精确删除，留空则移除当前用户全部令牌）。
- **离线来电唤醒与重放**（`ChatCalls.java` / `ChatWebSocketHandler.java`）：
  - 客户端在 `ready` 帧上报 `platform`（`ios` / `android` / `windows`）。
  - 被叫**没有在线 `ios` 会话**时触发 VoIP 推送唤醒；若已在线则走 WebSocket 直投，避免重复振铃。
  - 唤醒期间通话进入待接状态并标记忙线；iPhone 上线发送 `ready` 后立即补收 `invite`；支持 `action: "sync"` 在主叫已挂断时立刻通知 CallKit 结束振铃；PC 先断线不会提前杀掉仍在唤醒中的通话。

### 2. Flutter 客户端（`flutter/chat_app/lib/`）
- `store.dart`：持久化 `apnsToken` / `voipToken` / `pushEnv`（登出时保留硬件令牌，重登新账号立即重新绑定）。
- `api.dart`：新增 `registerPushDevice` 与 `unregisterPushDevice`。
- `chat_socket.dart`：接入 iOS `wenhe/chat` MethodChannel；冷启动接听/拒绝/同步信令在 WebSocket 未就绪前先缓存，连接后自动补发；支持 `openConversation` 跳转对应会话。
- `conversations_screen.dart`：iOS 登录后自动同步缓存令牌；进入/退出会话页同步 `setActiveConversation` 抑制当前聊天的前台横幅；登出前先向服务端注销令牌。
- `settings_screen.dart`：iOS 与 Android 均展示「新消息通知」开关，关闭时注销 APNs 常规令牌（不影响 VoIP 来电唤醒）。

### 3. iOS 原生（`flutter/chat_app/ios/Runner/`）
- `CallKitManager.swift`：封装 `CXProvider`、`CXCallController`、`AVAudioSession`（`.playAndRecord` / `.voiceChat` / `.videoChat`），维护 `callId ↔ UUID` 与视频标志映射。
- `PushManager.swift`：同时管理 `UNUserNotificationCenterDelegate` 与 `PKPushRegistryDelegate`（`.voIP`）；在 `didReceiveIncomingPushWith` 内**同步调用** `CXProvider.reportNewIncomingCall` 并在其回调内执行 `completion()`，满足 iOS 13+ PushKit 强制规范。
- `AppDelegate.swift`：在 `didFinishLaunchingWithOptions` 同步初始化 `PushManager`，在 `didInitializeImplicitFlutterEngine` 绑定 `wenhe/chat` MethodChannel。
- `Info.plist`：新增 `NSMicrophoneUsageDescription`、`UIBackgroundModes`（`remote-notification`、`voip`、`audio`），更新相机权限说明。
- `Runner.entitlements`：声明 `aps-environment`（默认 `development`，打 Release / TestFlight 包时由 Xcode 自动切为 `production`）。

---

## 二、服务端启用配置（部署前必看）

在 Apple Developer 后台生成支持 **Apple Push Notifications service (APNs)** 的 `.p8` 密钥，将文件放到服务器私有目录（例如 `/etc/wenheblue/AuthKey_XXXXXXXXXX.p8`，`chown root:www-data && chmod 640`），在 `/etc/wenheblue/env` 补充：

```bash
CHAT_APNS_ENABLED=true
CHAT_APNS_TEAM_ID=你的10位TeamID
CHAT_APNS_KEY_ID=你的10位KeyID
CHAT_APNS_KEY_PATH=/etc/wenheblue/AuthKey_XXXXXXXXXX.p8
CHAT_APNS_BUNDLE_ID=com.wenheblue.chatApp
CHAT_APNS_ENV=production
```

> **安全提示**：`.p8` 私钥与 `CHAT_APNS_*` 环境变量**严禁提交到任何仓库**。单设备在 Debug 构建时会上报 `sandbox`，TestFlight/App Store 构建会上报 `production`，服务端会按设备记录的环境自动选择 Apple 网关。

---

## 三、macOS / Xcode 签名与真机验收清单

1. 用 Xcode 打开 `flutter/chat_app/ios/Runner.xcworkspace`，选择你的 Apple Developer **Team** 与 Bundle ID（默认 `com.wenheblue.chatApp`，若改动需同步修改 `CHAT_APNS_BUNDLE_ID`）。
2. 在 **Signing & Capabilities** 确认已启用：
   - **Push Notifications**
   - **Background Modes**（勾选 *Audio, AirPlay, and Picture in Picture*、*Voice over IP*、*Remote notifications*）
3. 连接 iPhone 真机（模拟器不支持真实 APNs/VoIP 推送），先执行 `flutter pub get && flutter run --release`（Debug 构建会自动上报 `sandbox`）。
4. 验收项：
   - [ ] 登录后在设置页开启「新消息通知」，授权后服务端 `chat_push_device` 表出现 `apns` 与 `voip` 两条记录。
   - [ ] 杀掉 App，另一端发消息：收到 `WenHeChat` 标题 +「某某 发来一条消息」（不含正文）+ 正确未读角标；点击横幅直达对应会话。
   - [ ] 当前正停留在会话 A 时，A 的新消息不弹前台横幅，会话 B 正常弹横幅。
   - [ ] 锁屏/杀掉 App，另一端发起语音/视频呼叫：系统级 CallKit 全屏来电响铃，显示主叫名与视频图标。
   - [ ] 主叫先挂断时，CallKit 振铃随之结束（或点击接听后立刻提示已结束并收起）。
   - [ ] 登出或切换账号后，原账号不再向该设备推送消息或来电。
   - [ ] 严格白名单模式下移出成员，服务端清理其推送记录。

---

## 四、后续待补齐项（iOS 完整体验）

- **iOS 音视频媒体层（已于 0.3.2 补齐代码，待 macOS/真机验证）**：已新增 `CallViewController.swift` 并同步 `ios/Runner/rtc/`，通过 `WKURLSchemeHandler`（`wenhecall://localhost/`）加载共享 WebRTC 页面，实现 `WKUIDelegate` 权限授权、扬声器路由、CallKit 双向静音与来电 `autoAccept`。仍需在 macOS / Xcode 上完成编译签名与 iPhone 真机通话验证。
- **iOS 文件选择器**：在 Swift 端补齐 `pick` / `save` MethodChannel（`UIDocumentPickerViewController`），与 Android 行为对齐。
- **多实例信令路由**：当前通话状态与在线会话仍在单进程内存内维护，横向扩展前需引入跨节点路由。
