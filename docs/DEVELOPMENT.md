# WenHeChat 项目开发文档

> 适用版本：**`v0.5.5`（Android `0.5.5+22` / Windows `0.5.5` Build 22）**  
> 更新日期：`2026-12-31`

本文档面向参与 **WenHeChat** 二次开发、维护与部署的开发者，覆盖整体架构、数据模型、接口协议、媒体链路、设计规范、多端构建、线上发版与常见故障排查。

---

## 1. 项目概述与技术栈

**WenHeChat** 是一款轻巧、安全、自托管的跨端实时聊天软件，直接复用宿主站点 `wenheblue.cn` 的账号体系（应用内登录 / 注册 / 找回密码），支持实时文字/图片/私密文件消息、**消息撤回**、**引用回复**、**单/群聊细化已读回执**、**本地消息全文搜索**、1v1 WebRTC 音视频通话、微信式通讯录与极简个人页、Android 原生后台持久保活、抗切换断点续传应用内更新以及 iOS APNs/CallKit 推送框架。

| 层级 | 技术栈 | 说明 |
| --- | --- | --- |
| **Windows 桌面端** | .NET Framework 4.8 + WinForms + WebView2 | 虚拟源 `https://chat-desktop.invalid`，便携包约 `653 KiB`，内置 `IndexedDB` 全文索引、托盘通知、代理与原生自更新 |
| **Android / iOS 客户端** | Flutter（Dart `>=3.4.0 <4.0.0`） | 共享业务、本地 JSON 全文索引与 Liquid Glass UI；Android 原生 `remoteMessaging` 长连接保活、`DownloadManager` 续传更新、音频/文件桥接（Kotlin）；iOS APNs/CallKit/WebRTC（Swift） |
| **共享实时通话 UI** | 原生 HTML / CSS / JS + WebRTC | 位于 `assets/rtc/`，同步至 `ios/Runner/rtc/` 并由 Windows `build.ps1` 自动打包 |
| **服务端** | Spring Boot `3.5.6`（Java 21）+ MyBatis-Plus | 复用站点 `game_user` / `site_session`，提供 REST、WebSocket、文件鉴权、APNs HTTP/2 与更新服务 |
| **存储与基础设施** | MySQL 5.7+、Redis（可选）、Aliyun OSS、Nginx | `chat_files/` 落磁盘私有目录；图片经 Nginx `/oss-img/` 同源内联反代；`chat-updates.json` 存储更新清单 |

---

## 2. 系统架构与安全边界

```mermaid
flowchart LR
    subgraph Clients["客户端"]
        WIN["Windows x64<br/>(.NET 4.8 + WebView2)"]
        AND["Android App<br/>(Flutter)"]
        IOS["iOS App<br/>(Flutter / Swift)"]
    end

    subgraph Shared["共享通话层"]
        RTC["assets/rtc/<br/>(不接触登录 Token)"]
    end

    NGINX["Nginx<br/>HTTPS / WSS<br/>/api/chat/files (21 MiB)<br/>/oss-img/avatar · chat"]

    subgraph Server["Spring Boot 后端"]
        CTRL["ChatController / AuthController"]
        SVC["ChatService / ChatUpdateService / ChatPushService"]
        WS["ChatWebSocketHandler + ChatCalls"]
        OSS["OssStorageService"]
    end

    DB[("MySQL<br/>game_user + 6 张 chat_* 表")]
    FS[("私有磁盘<br/>data/chat-files/<br/>data/chat-updates.json")]
    REDIS[("Redis（可选）<br/>WS 票据")]
    ALI["Aliyun OSS"]

    WIN --> RTC
    AND --> RTC
    IOS --> RTC
    WIN -->|"Origin: chat-desktop.invalid"| NGINX
    AND --> NGINX
    IOS --> NGINX
    NGINX --> CTRL
    NGINX --> WS
    NGINX -->|"内联反代 / 剥离 force-download"| ALI
    CTRL --> SVC
    CTRL --> OSS
    WS --> SVC
    SVC --> DB
    SVC --> FS
    SVC -.-> REDIS
    OSS --> ALI
```

### 核心安全边界

1. **WebSocket 一次性票据**：客户端先调 `POST /api/chat/ws-ticket` 换取 60 秒一次性票据（Redis 优先，无 Redis 时回退 `chat_ws_ticket` 原子删除），长期 Token 不进入 URL。
2. **管理令牌隔离**：白名单管理与版本发布使用独立请求头 `X-Chat-Admin-Token`（环境变量 `CHAT_ADMIN_TOKEN` 注入），不复用普通用户登录态。
3. **私密文件隔离**：附件落在静态站点目录之外（`blog.chat.file-dir`，默认 `./data/chat-files`），以消息 ID 命名，每次下载重新校验登录、准入与会话成员关系，并附带 `Cache-Control: no-store`、`X-Content-Type-Options: nosniff`、`Content-Disposition: attachment`。
4. **隐私保护**：好友资料接口 `GET /api/chat/profile/{pid}` 对外仅返回短 ID `WH-XXXXXXXX`，绝不暴露他人手机号或邮箱；通知推送正文不携带聊天原文。
5. **通话容器隔离**：Android `CallWindow`、Windows `<iframe>` 与 iOS `CallViewController` 仅加载内置 `rtc/` 静态页，不接触站点 Token。

---

## 3. 目录结构

```text
WenHeChat/
├── assets/logo.png                         # 品牌猫咪 Logo（512×512）
├── desktop/chat/                           # Windows x64 客户端
│   ├── Program.cs                          # WebView2 宿主、托盘、代理、CORS 诊断、SHA-256 自更新
│   ├── build.ps1                           # SDK 校验、混合 Win32 ICO 生成、csc 编译与 zip 打包
│   └── web/
│       ├── index.html                      # 页面骨架与 SVG 精灵图标
│       ├── chat.css                        # Apple HIG / Liquid Glass 样式与深色模式
│       └── chat.js                         # 业务状态、WS、通讯录、资料卡、头像压缩与更新交互
├── flutter/chat_app/                       # Android / iOS 客户端
│   ├── pubspec.yaml                        # 版本与依赖定义
│   ├── lib/
│   │   ├── config.dart                     # 默认服务地址、版本号与 buildNumber
│   │   ├── theme.dart                      # Apple 语义色、灰白图标色与控件主题
│   │   ├── models.dart                     # Contact / UserProfile / Conversation / ChatMessage / ReplyPreview / RecallEvent / ReadReceiptEvent / UpdateInfo
│   │   ├── store.dart                      # SharedPreferences 本地持久化（含头像与资料缓存）
│   │   ├── local_message_store.dart        # 按账号持久化本地 JSON 消息索引与多词 AND 全文搜索（v0.4.6）
│   │   ├── api.dart                        # REST 封装（支持 HTTP 代理、魔数图片上传、引用回复与消息撤回）
│   │   ├── chat_socket.dart                # WebSocket 保活、退避重连、撤回/已读/通话/更新事件流
│   │   ├── screens/                        # 登录/注册、三栏主壳（全局搜索）、聊天（内搜索/引用/撤回/已读详情）、通讯录、资料、设置、图片预览
│   │   └── widgets/                        # LiquidGlass、SpringTap、GlassIconButton、AppAvatar、气泡（引用/撤回/已读）、AppSheet 弹层
│   ├── android/app/src/main/kotlin/.../    # MainActivity、ChatNotifyService（原生 WS 保活）、KeepaliveReceiver、UpdateDownloadService、UnreadJob、CallWindow
│   ├── android/app/src/main/assets/rtc/    # 共享 WebRTC 页面与 call.css
│   ├── ios/Runner/rtc/                     # 与 Android 字节级同步的 WebRTC 资源
│   └── test/                               # chat_test.dart（网络/代理/更新/本地全文索引）与 chat_ui_test.dart（组件交互与撤回/引用/已读回归）
├── server-chat-module/                     # Spring Boot 聊天核心模块（宿主项目摘录）
│   ├── schema-chat.sql                     # 6 张 chat_* 表、game_user 扩展列与 chat_message 引用/撤回列
│   └── src/main/java/cn/wenheblue/blog/
│       ├── chat/                           # ChatService、ChatUpdateService、ChatPushService、ApnsClient、dto、event（含 Recall/Read）、domain
│       ├── controller/ChatController.java  # /api/chat/* REST 入口（含 /messages/{id}/recall）
│       └── ws/                             # ChatWebSocketHandler、ChatCalls
└── docs/
    ├── DEVELOPMENT.md                      # 本文档（同步更新至 v0.4.6）
    ├── chat-0.3.0.md ~ chat-0.4.6.md       # 各版本发布与验收说明
    └── ios-apns-callkit.md                 # iOS 推送与 CallKit 接入说明
```

---

## 4. 数据库设计

### 4.1 宿主用户表 `game_user` 扩展列（`v0.4.0`）

| 列名 | 类型 | 可空 | 说明 |
| --- | --- | --- | --- |
| `avatar_url` | `VARCHAR(512)` | YES | 规范化 OSS 头像原图地址（返回客户端时改写为 `/oss-img/avatar/`） |
| `bio` | `VARCHAR(160)` | YES | 个性签名（业务校验上限 120 字） |
| `gender` | `VARCHAR(16)` | YES | `male` / `female` / `other` / `NULL`（保密） |
| `region` | `VARCHAR(64)` | YES | 地区（业务校验上限 40 字） |
| `last_seen_at` | `DATETIME` | YES | WebSocket 握手 `consumeTicket` 时刷新 |

### 4.2 聊天专属表（`schema-chat.sql`）

| 表名 | 作用 | 关键索引与约束 |
| --- | --- | --- |
| `chat_whitelist` | 严格模式准入名单 | `PRIMARY KEY (user_pid)` |
| `chat_conversation` | 单聊 / 群聊会话头 | `UNIQUE KEY uk_chat_pair (pair_key)`（单聊防重复建会话） |
| `chat_member` | 会话成员与已读游标 | `UNIQUE (conversation_id, user_pid)`、`KEY (user_pid, conversation_id)` |
| `chat_message` | 消息正文、引用、撤回与附件元数据 | `UNIQUE (conversation_id, client_msg_id)`（幂等防重）、`KEY (conversation_id, id)` |
| `chat_ws_ticket` | Redis 关闭时的 WS 一次性票据 | `PRIMARY KEY (ticket)`、`KEY (expires_at)` |
| `chat_push_device` | iOS APNs / VoIP 设备令牌 | `token_kind` 与 `device_token` 使用 **`ascii`** 字符集（兼容 MySQL 5.7 767B 索引限制） |

### 4.3 `chat_message` 扩展列（`v0.4.6`）

| 列名 | 类型 | 可空 | 说明 |
| --- | --- | --- | --- |
| `reply_to_id` | `BIGINT` | YES | 被引用回复的原消息 ID（服务端校验必须属于同一会话） |
| `recalled_at` | `DATETIME` | YES | 撤回时间戳；非空表示已撤回（原正文与图片 URL 已清空，不计入未读数，私有附件已清理） |

---

## 5. REST API 与 WebSocket 协议

统一响应信封：`{"code": 0, "message": "ok", "data": ...}`；业务接口除标注外均需请求头 `Authorization: <token>`。

### 5.1 REST 接口一览

| 方法 | 路径 | 鉴权 | 说明 |
| --- | --- | --- | --- |
| `POST` | `/api/auth/login` / `register` / `reset-password` / `logout` | 公开 / 登录 | 站点账号互通登录、注册、重置密码、退出（登录响应头像同步改写 `/oss-img/`） |
| `GET` / `POST` | `/api/auth/captcha` · `/api/auth/send-code` | 公开 | 获取滑动验证票据与发送 60 秒冷却期短信/邮箱验证码 |
| `GET` | `/api/auth/me` | 登录 | 获取当前用户身份 |
| `POST` | `/api/auth/avatar` | 登录 | `multipart/form-data`（`file` ≤ 2 MB，魔数校验 JPEG/PNG/GIF/WebP），上传头像至 OSS 并返回内联地址 |
| `GET` | `/api/chat/access` | 登录 | 返回 `{enabled, restricted}` |
| `GET` | `/api/chat/profile` | 登录+准入 | 获取本人完整资料（含 `chatId` 与脱敏 `accountHint`） |
| `GET` | `/api/chat/profile/{pid}` | 登录+准入 | 获取好友资料（含 `chatId`，`accountHint` 固定为 `null`） |
| `POST` | `/api/chat/profile` | 登录+准入 | 更新 `nickname` / `bio` / `gender` / `region`（各字段可选，兼容旧版仅传 `nickname`） |
| `GET` | `/api/chat/contacts?q=` | 登录+准入 | 联系人搜索/列表（最多 200 人，按昵称升序，含头像/签名/性别/地区/活跃时间） |
| `POST` | `/api/chat/ws-ticket` | 登录+准入 | 换取 60 秒一次性 WebSocket 票据 |
| `GET` | `/api/chat/conversations` | 登录+准入 | 会话列表（含未读数与成员快照；`MemberView` 含 `lastReadMessageId`） |
| `POST` | `/api/chat/conversations` | 登录+准入 | 创建单聊（复用 `pair_key`）或群聊 |
| `GET` | `/api/chat/messages?conversationId=&beforeId=&size=` | 登录+准入 | 历史消息分页（返回 `messages`、`hasMore` 与 `readCursors`；每条消息附带 `replyTo` 预览与 `recalled` 状态；`senderAvatar` 动态查库刷新） |
| `POST` | `/api/chat/messages` | 登录+准入 | 发送文字或图片消息（校验 `clientMsgId` 幂等、可选同会话 `replyToId` 与图片域名白名单） |
| `POST` | `/api/chat/messages/{id}/recall` | 登录+准入 | 撤回自己 2 分钟内发送的消息（幂等；清空内容与图片、事务提交后删私有附件、刷新会话摘要并广播 WS `recall`） |
| `POST` | `/api/chat/image` | 登录+准入 | 上传聊天图片（≤ 5 MB，魔数校验），返回 `/oss-img/chat/...` |
| `POST` | `/api/chat/files` | 登录+准入 | 上传私密附件（1 B – 20 MiB，`multipart/form-data`，支持可选 `replyToId` 参数） |
| `GET` | `/api/chat/files/{id}` | 登录+准入+成员 | 下载私密附件（`application/octet-stream` + `no-store`；已撤回文件拒绝下载） |
| `POST` | `/api/chat/read` | 登录+准入 | 上报已读游标；游标推进时实时向会话成员广播 WS `read` 事件 |
| `GET` | `/api/chat/rtc` | 登录+准入 | 下发配置的 STUN / TURN 服务器 |
| `POST` / `DELETE` | `/api/chat/push/devices` | 登录+准入 | 注册 / 注销 iOS APNs 或 VoIP 令牌 |
| `GET` | `/api/chat/update?platform=&currentVersion=&build=` | **公开** | 检查客户端更新（`latestBuild > currentBuild` 判定） |
| `POST` | `/api/chat/admin/release` | 管理令牌 | 写入 `chat-updates.json` 并通过 WS 广播 `update` 事件 |
| `GET`/`POST`/`DELETE` | `/api/chat/admin/whitelist` | 管理令牌 | 白名单查询、授权、移除（严格模式触发 `revoked` 踢线） |

### 5.2 WebSocket 协议

- **连接地址**：`wss://<host>/ws/chat?ticket=<one-time-ticket>`（心跳周期 30s，超时 90s，单帧上限 64 KiB）。
- **服务端 → 客户端**：
  - `connected`：`{userPid, heartbeatIntervalMs, serverTime}`
  - `message`：新消息推送 `{message: MessageView}`
  - `recall`：消息撤回广播 `{conversationId, messageId, senderPid, senderName, recalledAt, lastMessage, lastMessageAt}`
  - `read`：已读游标实时回执 `{conversationId, readerPid, lastReadMessageId}`
  - `call`：1v1 通话信令转发（`invite` / `offer` / `answer` / `ice` / `accept` / `end` / `sync` 等）
  - `update`：发版广播 `{release: ReleaseInfo}`
  - `revoked`：严格白名单被移除，随即关闭连接
  - `ping` / `pong` / `error`
- **客户端 → 服务端**：`ping`、`pong`、`call`。

---

## 6. 图片、附件与音视频链路

1. **OSS 内联反代（解决裂图与代理握手失败）**：
   - 阿里云 OSS 默认域名会强制响应 `Content-Disposition: attachment` 与 `x-oss-force-download: true`（`x-oss-ec: 0048-00000104`），同时部分本地代理对默认域名 SSL/TLS 握手失败。
   - 解决方案：Nginx 仅针对 `GET/HEAD` 反代 `/oss-img/avatar/` 与 `/oss-img/chat/` 到 OSS，剥离强制下载头并设为 `Content-Disposition: inline` + `X-Content-Type-Options: nosniff` + 长期缓存；后端 `OssStorageService.toInlineUrl()` 统一改写返回地址。
2. **头像性能三级优化**：
   - **上传侧**：Windows Canvas 与 Flutter `ImagePicker` 均限制为最大 `512px`。
   - **传输侧**：列表与气泡自动拼接 `?x-oss-process=image/resize,m_fill,w_256,h_256/quality,q_82`（实测 `721 KB` → `10.9 KB`，缩小约 66 倍）。
   - **渲染侧**：Windows `renderRooms()` 按会话 ID 原位复用节点并缓存已加载 URL；Flutter `AppAvatar` 启用 `cacheWidth`/`cacheHeight`、`gaplessPlayback: true` 与 `precacheAll()`。
3. **WebRTC 通话**：
   - 共享 `assets/rtc/` 页面（`index.html`、`call.js`、`call.css`）需与 `ios/Runner/rtc/` 保持字节级一致。
   - 默认开启回声消除、降噪与自动增益；支持摄像头前后/多设备 `replaceTrack` 切换、扬声器路由、摄像头不可用自动降级语音通话、8 秒断线宽限。
4. **Android 后台持久保活与抗切换续传更新（`v0.4.2` – `v0.4.5`）**：
   - **原生常驻长连接**：`ChatNotifyService`（`foregroundServiceType="remoteMessaging"` + `keepalive_v2` `IMPORTANCE_LOW` + `FOREGROUND_SERVICE_IMMEDIATE` + `stopWithTask="false"`）独立于 Flutter UI 引擎维护纯 Kotlin RFC-6455 TLS WebSocket 与 30s 心跳；`KeepaliveReceiver` 每 2 分钟低功耗兜底唤醒，`UnreadJob` 维护 200 条消息 ID 去重；主页返回键改 `moveTaskToBack(true)`；内置荣耀/华为/小米/OPPO/vivo 后台权限一键直达与冻结自动告警。
   - **抗切换更新下载**：直连优先托管至系统 `DownloadManager`（切软件/锁屏不断），代理或异常自动降级前台服务 + `.part` HTTP `Range` 断点续传；已校验 SHA-256 的 APK 持久缓存，授完「安装未知应用」权限返回自动继续安装。
5. **本地消息全文搜索（`v0.4.6`）**：
   - **Android / Flutter**：`LocalMessageStore` 经 `MethodChannel("appDataDir")` 在应用私有目录按 `server|pid` 哈希原子落盘 `wenhe_msg_index_<hash>.json`（每会话上限 2000 条），登录后后台预热未缓存会话，退出登录自动清空；支持撤回事件联动刷新本地记录与引用预览。
   - **Windows 桌面端**：`LocalStore` 基于浏览器 `IndexedDB`（库名 `wenhe_chat_local_v1`）持久化消息并镜像到内存，支持多词空格 AND 匹配、侧边栏全局命中高亮跳转以及会话内 `Ctrl+F` 搜索定位与「拉取更早」扩充索引。

---

## 7. 设计规范（Apple HIG / Liquid Glass）

- **双层材质**：背景使用带微弱径向环境光的分组底色（Light `#F2F2F7` / Dark `#000000`），不透明卡片（`#FFFFFF` / `#1C1C1E`）承载消息与表单；浮栏、底栏导航、浮动输入坞、弹窗使用 `LiquidGlass`（`backdrop-filter: blur(28–36px)` / `BackdropFilter` + 顶部镜面高光描边）。
- **克制的灰白图标层级**：功能性图标（新建会话、语音/视频、设置、文件、返回、回到最新、服务器展开）统一为中性灰白单色（Light `rgba(60,60,67,0.80)` / `#525257`，Dark `rgba(235,235,245,0.82)`）；仅主行动按钮（登录/发送/发消息）与未读角标使用苹果蓝（`#0071EC`，白字对比度 `4.59:1` AA）。
- **通话对比度**：接听 `#167C36`（`5.29:1` AA）、挂断 `#DE332A`（`4.55:1` AA）、激活反色 `#FFFFFF/#000000`（`21:1` AAA）、提示 `#FFD080`（`13.48:1` AAA）。
- **弹性动效与无障碍**：Windows 支持 `prefers-color-scheme: dark`、`prefers-reduced-motion`、`prefers-reduced-transparency`、`prefers-contrast: more`；Flutter `SpringTap` 与 `LiquidGlass` 尊重 `disableAnimations` 与 `highContrast`。

---

## 8. 开发环境、构建与打包

### 8.1 后端（Maven + Java 21）

```bash
cd server
mvn -q test                 # 全量单测与 H2 集成测试
mvn -q -DskipTests package  # 生成 target/blog-server-1.0.0.jar
```

关键配置项（通过 `/etc/wenheblue/env` 注入，切勿提交到仓库）：

- `DB_USER` / `DB_PASSWORD`
- `OSS_ACCESS_KEY_ID` / `OSS_ACCESS_KEY_SECRET`
- `CHAT_ADMIN_TOKEN`（留空则关闭白名单与发版管理接口）
- `blog.chat.require-whitelist`（默认 `false`，所有非游客注册用户互通）
- `blog.chat.apns.*`（默认 `enabled: false`，填入 Apple `.p8` 后开启）
- `blog.chat.stun-url` / `turn-url` / `turn-user` / `turn-password`（可选）

### 8.2 Windows x64 客户端

```powershell
node --check desktop\chat\web\chat.js
powershell -ExecutionPolicy Bypass -File desktop\chat\build.ps1
```

`build.ps1` 自动完成：校验 WebView2 SDK SHA-256 → 拷贝 `web/` 与 `assets/rtc/` → 从 `web/logo.png` 生成 `16–128px` 32bpp DIB BMP + `256px` PNG 混合格式 Win32 ICO → 调用 .NET 4.x `csc.exe` 编译 `WenHeChat.exe` → 打包至 `.tmp/chat-build/WenHeChat-<version>-win-x64.zip`。

### 8.3 Flutter Android 客户端

需设置 `ANDROID_HOME`、`ANDROID_SDK_ROOT`、`JAVA_HOME`：

```powershell
cd flutter\chat_app
flutter analyze --no-pub
flutter test --no-pub
flutter build apk --release --no-pub
```

产物位于 `build\app\outputs\flutter-apk\app-release.apk`。请保持 `applicationId = "com.wenheblue.chat_app"` 与既有签名证书一致，以确保用户可直接覆盖升级。

### 8.4 iOS 工程说明

当前构建机为 Windows，iOS 源码（`PushManager.swift`、`CallKitManager.swift`、`CallViewController.swift`、`ios/Runner/rtc/`）已同步就绪；需在 macOS + Xcode 环境下配置 Signing Team、Push Notifications / Background Modes（VoIP）与真机验收。

---

## 9. 版本发布与线上运维

### 9.1 递增版本号清单（7 处需同步）

1. `desktop/chat/Program.cs`（`AssemblyVersion`、`UserAgent`）
2. `desktop/chat/build.ps1`（输出 zip 文件名）
3. `desktop/chat/web/chat.js`（`APP_VERSION`、`APP_BUILD`）
4. `desktop/chat/web/index.html`（登录页底角版本号与设置弹窗版本号共 2 处）
5. `flutter/chat_app/lib/config.dart`（`version`、`buildNumber`）
6. `flutter/chat_app/pubspec.yaml`（`version: x.y.z+build`）
7. `flutter/chat_app/test/chat_test.dart`（更新检测断言）

### 9.2 后端升级与回滚流程

1. 备份旧 JAR、`/opt/wenheblue/server/data/chat-updates.json` 及 Nginx 配置至 `/opt/wenheblue/backups/`。
2. 如有表结构变更，先执行幂等 `ALTER TABLE`（参考 `schema-chat.sql`）。
3. 上传新 JAR 至 `.new` 临时文件，核对 `sha256sum` 后 `mv -f` 原子替换并执行 `systemctl restart blog-server.service`。
4. 轮询 `http://127.0.0.1:8080/api/chat/update?platform=windows` 确认就绪（低配主机启动约需 50s）。
5. 异常回滚：将备份目录旧 JAR 覆盖回原路径并 `systemctl restart blog-server.service`；静态下载目录保留各历史版本不删除。

### 9.3 发布应用内更新（无需重启后端）

1. 上传客户端包至 `/var/www/wenheblue/files/downloads/chat/<version>/`，设置 `644` 权限并校验 `sha256sum -c`。
2. 调用 `POST http://127.0.0.1:8080/api/chat/admin/release`（携带 `X-Chat-Admin-Token`）：
   - `platform`: `"windows"` / `"android"`
   - `latestVersion` / `latestBuild` / `force` / `releaseNotes`
   - `downloadUrl` / `mirrorUrl` / `sha256`（64 位小写十六进制）/ `sizeBytes`
3. 核验 `GET https://wenheblue.cn/api/chat/update?platform=...` 与下载直链 `HEAD` 响应头。

---

## 10. 常见问题与排错

| 现象 | 原因 | 排查与修复 |
| --- | --- | --- |
| Windows 登录报 CORS 或「连接失败」 | 服务端未将 `https://chat-desktop.invalid` 加入 `blog.chat.allowed-origins` | 检查 `application-prod.yml` 与 Nginx `/api/` 转发；客户端内置 `diagnose:` 只读预检 |
| 头像/聊天图片全部裂图或报错 | 直连 OSS 默认域名返回 `x-oss-force-download: true`，或代理 TLS 握手失败 | 确认 Nginx `/oss-img/avatar/` 与 `/oss-img/chat/` 生效且返回 `Content-Disposition: inline` |
| 客户端收不到应用内更新弹窗 | 服务端 `latestBuild <= 客户端 build` | 更新判断优先比较整数构建号；发布新包必须递增 `build` |
| MySQL 5.7 建表报 `Specified key was too long` | `utf8mb4` 联合唯一索引超过 767 字节 | `chat_push_device` 等短 ASCII 字段显式指定 `CHARACTER SET ascii` |
| PowerShell 管道传 bash 脚本报 `unexpected end of file` | `@'...'@` 含 Windows CRLF `\r\n` | 先 `-replace "\`r\`n", "\`n"` 再通过 stdin 传给 `ssh ... "bash -s"` |
| `flutter analyze` 退出码为 1 | Flutter 3.47+ 对 `material.dart`/`cupertino.dart` 输出弃用 `info` | 确认 0 error / 0 warning 即可；不要将 `analyze` 与构建命令用 `&&` 串联 |

---

## 11. 版本演进与后续规划

| 版本 | 日期 | 核心里程碑 |
| --- | --- | --- |
| `v0.1.0` | `2026-12-21` | 核心聊天模块（5 张表 + 一次性票据 WS）与 Android 客户端初版 |
| `v0.2.0` | `2026-12-21` | 默认全站注册用户互通、Slate 单色系初版、搜索与失败重试 |
| `v0.3.0` | `2026-12-28` | 更名 WenHeChat + 猫咪 Logo、Windows 桌面端、20 MiB 私密文件、WebRTC 通话、白名单管理 |
| `v0.3.1` | `2026-12-28` | iOS APNs / PushKit / CallKit 框架与 MySQL 5.7 `ascii` 索引修复 |
| `v0.3.2` | `2026-12-28` | 全端音视频适配、混合 Win32 猫咪图标、应用内更新推送与 SHA-256 校验 |
| `v0.3.3` | `2026-12-28` | Slate 单色系 UI 升级与首次应用内更新发版 |
| `v0.3.4` | `2026-12-29` | 蓝灰气泡、渐变头像、常驻搜索与输入体验改进 |
| `v0.3.5` | `2026-12-29` | Apple HIG / Liquid Glass 双层毛玻璃旗舰视觉、自动深色模式与无障碍回退 |
| `v0.4.0` | `2026-12-29` | `/oss-img/` 内联反代修复裂图（头像缩小 66 倍）、微信式通讯录、好友资料页、丰富个人资料、灰白功能图标 |
| `v0.4.1` | `2026-12-29` | 内置注册/重置密码（滑动验证+验证码）、微信式极简个人页（点击单项即改即存）、修复双端图片/头像上传（CORS `/api/auth/**` + 魔数 MIME 识别） |
| `v0.4.2` | `2026-12-29` | 前台下载保活与已校验 APK 复用、高优先级消息横幅渠道 `messages_v2`、双端修复聊天消息上滑穿过打字框 |
| `v0.4.3` | `2026-12-29` | Android 原生 `remoteMessaging` 前台纯 Kotlin WebSocket 长连接、返回键退居后台驻留、系统 `DownloadManager` + `.part` HTTP Range 断点续传更新 |
| `v0.4.4` | `2026-12-29` | 保活通道升级 `keepalive_v2` + `KeepaliveReceiver` 2 分钟兜底唤醒 + 国产 ROM 后台冻结检测与权限直达；修复 Windows 长消息顶出底部打字框与个人栏 |
| `v0.4.5` | `2026-12-29` | 修复 Android「退出登录」与「开始新对话」底部弹窗透明透出底层导航栏及拖动条横拉问题，统一采用高对比度 `AppSheet` 毛玻璃卡片 |
| `v0.4.6` | `2026-12-29` | 全栈新增 2 分钟消息撤回、引用回复（点击跳转高亮）、单/群聊细化已读回执（含群已读/未读成员详情）及双端本地消息全文搜索（Android JSON 索引 / Windows IndexedDB） |
| `v0.4.7` | `2026-12-30` | Windows PC 端微信 4.0 三栏视觉重构、Ctrl+V 贴图预览与拖拽文件直发 |
| `v0.5.0` | `2026-12-30` | 企业管理员面板：通讯录扁平有序分组管理、员工分组指派与账号注销即时踢下线 |
| `v0.5.1` | `2026-12-30` | 分组汉语拼音首字母排序；Windows 通讯录切换为微信式右栏联系人详情卡片 |
| `v0.5.2` | `2026-12-30` | 微信式表情面板与云端自定义表情包；群公告、群二维码、群昵称、置顶/免打扰与成员抽屉 |
| `v0.5.3` | `2026-12-30` | Windows 自由拖动改布局占比、专业看图器（缩放/1:1/旋转/翻图）、完整右键菜单与多选转发 |
| `v0.5.4` | `2026-12-30` | 修复 Android 单聊双侧头像与全屏 8× 缩放；新增 15 秒短视频消息与双端独立视频播放器 |
| **`v0.5.5`** | **`2026-12-31`** | **高清图片分层传输（缩略图/2048px 预览/字节级原图 SHA-256 校验、EXIF 摆正/GPS 剥离、ECS 私有存储、AC-01~AC-16 验收）与双端微信风格一体化拍摄（单点拍照、长按 15 秒摄像）** |

### 后续建议路线

1. **iOS 签名与真机验收**：在 macOS/Xcode 环境中配置签名证书、APNs `.p8` 秘钥并启用 `blog.chat.apns.enabled=true`，验证冷启动 VoIP 来电与蓝牙/扬声器路由。
2. **Windows 代码签名**：引入代码签名证书消除 SmartScreen 未知发布者提示。
3. **群聊管理增强**：群公告、成员踢出/邀请、群昵称与群头像上传。
4. **多实例水平扩展**：引入 Redis Pub/Sub 跨节点消息、撤回/已读与通话信令路由。
