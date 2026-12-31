<div align="center">

<img src="assets/logo.png" width="112" height="112" alt="WenHeChat Logo" style="border-radius: 24px;" />

# WenHeChat

**轻巧、安全、自托管的跨端实时聊天软件**

打通站点账号 · 实时消息 · 私密文件传输 · 单聊音视频通话 · 可切换白名单准入

[![Version](https://img.shields.io/badge/version-v0.5.9-0071ec.svg)](CHANGELOG.md)
[![Windows](https://img.shields.io/badge/Windows-x64%20WebView2-112c42.svg)](desktop/chat)
[![Android](https://img.shields.io/badge/Android-Flutter%203.50-02569B.svg)](flutter/chat_app)
[![iOS](https://img.shields.io/badge/iOS-Ready%20for%20Sign-555555.svg)](#ios-支持与路线图)
[![Backend](https://img.shields.io/badge/Backend-Spring%20Boot%203.5-6DB33F.svg)](server-chat-module)
[![License](https://img.shields.io/badge/license-MITNC--1.0-lightgrey.svg)](LICENSE)

[核心亮点](#-核心亮点) · [界面预览](#-界面预览) · [架构一览](#-架构一览) · [版本演进](#-版本演进) · [开发文档](docs/DEVELOPMENT.md) · [快速开始](#-快速开始) · [部署与安全](#-部署与安全)

</div>

---

## ✨ 为什么做 WenHeChat？

大多数自建团队/站点都面临同一个问题：想给已有网站用户或内部同事一个**顺手、私密、不依赖第三方平台**的聊天工具，却往往被笨重的 Electron 包、复杂的部署依赖和重复的账号体系劝退。

**WenHeChat** 直接复用现有 Spring Boot 网站的账号体系（手机号 / 邮箱一键登录），用极致精简的工程实现双端体验：

- 🪟 **超轻量 Windows 桌面端**：基于 .NET Framework 4.8 + 系统自带 WebView2，核心压缩包仅 **~714 KiB**，微信 4.0 三栏交互 + 独立企业管理面板 + 语音消息 + 图片/文件发送前编辑 + 专业看图器 + 右键菜单 + 一体化拍摄，双击即用。
- 📱 **原生体验 Android 客户端**：基于 Flutter 构建，采用 Apple HIG / Liquid Glass 双层毛玻璃视觉，内置微信风格输入底栏（「按住 说话」语音 / 表情 /「+」展开面板）、全屏图片/文件发送前编辑、原生 Camera2 扫一扫与一体化拍摄、企业独立管理面板、微信九宫格群头像、静默后台保活与抗切换断点续传更新。
- 🖼 **高清图片分层传输 & 发送前编辑（v0.5.5–v0.5.9）**：原件与衍生图严格分离（缩略图 `360px` / 高清预览 `2048px` / 字节级无损原图），支持发图前微信风格预览、画笔/马赛克/文字/旋转/裁剪编辑、按需勾选「原图」与客户端真实 **SHA-256 完整性校验**（详见 [docs/hd-image-transfer.md](docs/hd-image-transfer.md)）。
- 🎥 **全端音视频深度适配**：共享 WebRTC 媒体层支持回声消除/降噪/自动增益、摄像头前后/多设备无缝切换、扬声器/听筒路由、摄像头缺失自动降级语音通话、Windows 本地设备自检与 iOS `WKWebView` 媒体容器。
- 🐱 **全新猫咪视觉与混合图标**：全端统一为 **WenHeChat** 猫咪 Logo，`v0.3.2` 升级 Windows `.exe` 为 **6 档 32bpp DIB BMP + 256px PNG 混合格式 Win32 ICO**，兼容各类资源管理器与任务栏缓存视图。
- 🔄 **应用内自动更新推送**：`v0.3.2` 起内置版本清单、WebSocket 实时发版广播、主/备镜像下载、**严格 SHA-256 校验** 与 Windows/Android 原生覆盖升级流程（iOS 跳转 HTTPS 链接）。
- 🔒 **私密与可控**：所有聊天附件落在静态站点之外并逐次校验会话成员身份；WebSocket 采用**一次性短期票据**握手，长期 Token 不入 URL；支持一键切换「全站注册用户开放 / 严格白名单准入」。

---

## 🖼 界面预览

<p align="center">
  <img src="docs/screenshots/windows-login.png" width="760" alt="WenHeChat Windows 登录界面" />
</p>

<p align="center">
  <img src="docs/screenshots/windows-chat.png" width="760" alt="Windows 会话列表与聊天窗口" />
</p>
<p align="center">
  <img src="docs/screenshots/android-list.png" width="260" alt="Android 会话列表" />
  <img src="docs/screenshots/android-chat.png" width="260" alt="Android 单聊窗口" />
</p>

> Windows 和 Android 的 0.3.4 界面预览，使用示例数据。手机界面通过 Flutter 渲染。

---

## 🚀 核心亮点

| 能力 | Windows x64 | Android | 说明 |
|---|:---:|:---:|---|
| 站点账号互通（登录 / 注册 / 找回密码） | ✅ | ✅ | 共用网站账号与昵称，支持滑动验证与 60s 验证码注册/重置密码、自定义 HTTPS 服务器地址 |
| 单聊 / 群聊与微信式通讯录 | ✅ | ✅ | 按昵称或账号搜索成员、好友资料卡（仅暴露 `WH-XXXX` 聊天号）与 512px 头像/签名/性别/地区编辑 |
| 实时消息与历史分页 | ✅ | ✅ | WebSocket 心跳保活、指数退避重连、未读数同步、`clientMsgId` 幂等去重 |
| **消息撤回与引用回复** | ✅ | ✅ | 2 分钟内撤回文本/图片/文件并自动清理私有附件与同步引用；气泡内嵌引用卡片，点击自动翻页定位高亮原消息 |
| **细化已读回执** | ✅ | ✅ | WS 实时推进游标；单聊区分 `✓ 未读` / `✓✓ 已读`，群聊显示「N 人已读 / 全部已读」并可点击查看已读/未读成员详情 |
| **本地消息全文搜索** | ✅ IndexedDB | ✅ 本地索引 | 按账号持久化本地聊天索引、空格多词 AND 检索、会话列表全局命中高亮跳转与会话内 `Ctrl+F` / 顶栏搜索 |
| **高清图片分层传输与编辑** | ✅ | ✅ | 微信风格发图预览支持画笔/马赛克/文字/旋转/裁剪编辑与按需勾选「原图」；列表载缩略图、点击高清预览、双指缩放与左右滑切图、原图按需下载 **SHA-256 校验** |
| **语音消息与微信风格输入底栏** | ✅ WebAudio | ✅ 原生 M4A | Android 支持按住说话（上滑取消）与「+」展开面板；PC 支持麦克风录音与「+」面板；双端互通动态三段声波语音气泡 |
| **微信风格一体化拍摄与扫一扫** | ✅ WebRTC | ✅ 原生 Camera2 | 统一快门单点拍照、长按 15 秒短视频；Android 内置离线 ZXing 扫一扫（预留扫码登录协议）与本地缓存视频播放 |
| **独立企业管理面板与通讯录分组** | ✅ 独立导航栏 | ✅ 独立入口 | 独立控制台管理扁平有序分组（首字母排序/微调）、指派员工、白名单与一键注销踢下线；微信 1~9 人九宫格默认群头像 |
| **微信式表情与云端自定义表情包** | ✅ | ✅ | 分类 Emoji、最近使用、云端 OSS 同步自定义表情包及图片右键存为表情；群聊支持群公告、群二维码、群昵称、置顶/免打扰与进群确认 |
| **PC 桌面端增强体验** | ✅ | — | 左侧栏与输入区自由拖动改占比、专业看图器（滚轮缩放/拖拽/1:1/旋转/翻图/按需查原图）、聊天记录与输入框完整右键菜单、多选转发与 Ctrl+V 贴图 |
| **私密文件收发与发送前编辑（1 B – 20 MiB）** | ✅ | ✅ | 发送前支持重命名及 UTF-8 文本/代码文件内容在线编辑；服务端磁盘独立存储，下载严格校验会话成员身份 |
| **1v1 语音 / 视频通话** | ✅ | ✅ | WebRTC 端对端媒体 + 回声消除/降噪/自动增益、摄像头切换/降级语音、扬声器路由、设备自检与 8 秒断线宽限 |
| **应用内版本更新** | ✅ 自动重启 | ✅ 抗切换续传安装 | 启动/登录检查 + WS 实时推送 + 系统 `DownloadManager` / `.part` HTTP Range 断点续传 + 严格 SHA-256 校验与已校验包复用 |
| **HTTP 代理与网络诊断** | ✅ | ✅ | 桌面端留空走系统代理并内置只读 CORS/版本诊断；安卓留空直连 |
| **新消息通知与后台保活** | ✅ 托盘 | ✅ 原生常驻 + 兜底 | 安卓原生 `remoteMessaging` 前台长连接 + 2 分钟低功耗唤醒兜底 + 国产 ROM 后台权限一键直达（通知不展示正文，保护隐私） |
| **授权白名单管理** | ✅ | ✅ | 应用内输入独立管理员令牌管理成员，严格模式下移除后实时踢下线 |
| **iOS APNs / CallKit / 媒体层** | — | — | `PushManager` / `CallKitManager` / `CallViewController` 代码已就绪，待 macOS/Xcode 签名与真机验收 |

---

## 🏗 架构一览

```mermaid
flowchart LR
    subgraph Clients["多端客户端"]
        WIN["Windows x64<br/>(.NET 4.8 + WebView2)<br/>~630 KB"]
        AND["Android App<br/>(Flutter 3.50)"]
        IOS["iOS 工程<br/>(Flutter / Xcode)"]
    end

    subgraph Shared["共享实时通话层"]
        RTC["WebRTC 静态页面<br/>assets/rtc/"]
    end

    NGINX["Nginx 反向代理<br/>HTTPS + WSS<br/>/api/chat/files (21 MiB)"]

    subgraph Server["Spring Boot 3.5 后端"]
        REST["ChatController<br/>REST API"]
        WS["ChatWebSocketHandler<br/>一次性票据 + 心跳 + 广播"]
        CALL["ChatCalls<br/>单节点通话信令"]
        UPD["ChatUpdateService<br/>版本清单与发版推送"]
        SVC["ChatService<br/>会话 / 权限 / 附件鉴权"]
    end

    DB[("MySQL<br/>6 张 chat_* 表")]
    FS[("私有附件与更新清单<br/>data/chat-files/ · chat-updates.json")]
    REDIS[("Redis（可选）<br/>WS 票据 / 限流")]

    WIN --> RTC
    AND --> RTC
    WIN -->|"HTTPS / WSS<br/>Origin: chat-desktop.invalid"| NGINX
    AND -->|"HTTPS / WSS"| NGINX
    NGINX --> REST
    NGINX --> WS
    REST --> SVC
    WS --> CALL
    WS --> UPD
    REST --> UPD
    WS --> SVC
    SVC --> DB
    SVC --> FS
    SVC -.-> REDIS
    WIN -.->|"WebRTC P2P / TURN"| AND
```

> **安全边界设计**：
> - `CallWindow`（Android WebView）与桌面通话 `iframe` 只运行随包内置的 `assets/rtc/` 资源，**从不接收站点登录 Token**。
> - WebSocket 握手前先通过 `POST /api/chat/ws-ticket` 换取 60 秒一次性票据；票据消费即销毁，Redis 关闭时自动回退数据库原子删除校验。
> - 文件下载接口 `GET /api/chat/files/{id}` 强制设置 `Cache-Control: no-store`、`X-Content-Type-Options: nosniff` 与 `Content-Disposition: attachment`，并重新核对白名单与会话成员关系。

---

## 📜 版本演进

完整的变更明细与验收记录见 [CHANGELOG.md](CHANGELOG.md)。

| 版本 | 发布时间 | 定位 | 关键更新 |
|---|---|---|---|
| **v0.5.5** | `2026-12-31` | 高清图片分层传输 & 微信式一体化拍摄 | 全栈落地《高清图片传输规格 v1.0》（`POST /api/images`、`NORMAL`/`ORIGINAL` 原件衍生分离、`360px` 缩略图/`2048px` 高清预览、EXIF 摆正 + GPS 剥离、透明 PNG 保留、ECS 私有本地存储 `/var/lib/wenhe-blog/images` 零 OSS 流量费、按需查原图与客户端真实 **SHA-256 校验**、AC-01~AC-16 全量测试）；双端拍摄重构为微信风格统一快门（**单点拍照、长按绿色环形进度条录 15 秒视频**，Android 原生 Camera2）。[更新说明](docs/chat-0.5.5.md) · [技术文档](docs/hd-image-transfer.md) |
| **v0.5.4** | `2026-12-30` | 双侧头像、全屏缩放、画质修复与 15s 拍摄 | 修复 Android 单聊头像缺失与全屏捏合/双击缩放；双端移除低质强压缩；新增高清拍照与 15 秒内短视频消息及双端独立视频播放器。[更新说明](docs/chat-0.5.4.md) |
| **v0.5.3** | `2026-12-30` | PC 自由布局占比、专业看图器与右键菜单 | Windows 支持拖动调整侧栏/输入区占比、微信式专业看图器（滚轮缩放/1:1/旋转/翻图）、聊天框与消息右键菜单及多选转发；修复自定义表情包上传异常。[更新说明](docs/chat-0.5.3.md) |
| **v0.5.2** | `2026-12-30` | 微信式表情面板、云端表情包与群聊增强 | 新增微信风格表情面板与跨设备云端自定义表情包；群聊新增群公告、群二维码、群昵称、置顶/免打扰、邀请确认与成员管理抽屉。[更新说明](docs/chat-0.5.2.md) |
| **v0.5.1** | `2026-12-30` | 通讯录首字母分组与微信式联系人详情页 | 管理员分组支持按汉语拼音首字母一键排序；Windows 通讯录切换为微信式右栏联系人详情卡片，不再直接展示聊天记录。[更新说明](docs/chat-0.5.1.md) |
| **v0.5.0** | `2026-12-30` | 企业管理员设置、有序分组与账号注销 | 大版本新增企业管理员面板：统一维护通讯录扁平有序分组、批量指派员工分组、员工搜索与账号注销（即时踢下线不可恢复）。[更新说明](docs/chat-0.5.0.md) |
| **v0.4.7** | `2026-12-30` | Windows PC 端微信 4.0 三栏视觉重构 | PC 端升级为左侧窄图标导航栏 + 紧凑会话列表 + 宽敞主工作区的三栏布局，支持 Ctrl+V 贴图预览与拖拽文件直发。[更新说明](docs/chat-0.4.7.md) |
| **v0.4.6** | `2026-12-29` | 撤回、引用、已读回执与本地全文搜索 | 全栈新增 **2 分钟消息撤回**（自动清理私有附件、排除未读并同步引用为「原消息已撤回」）、**引用回复**（文本/图片/文件携带 `replyToId`，点击气泡内引用卡片自动翻页高亮原消息）、**已读回执细化**（WS 实时广播 `read` 游标，单聊未读/已读 `✓✓`，群聊显示「N 人已读 / 全部已读」及已读/未读成员详情）与**本地消息全文搜索**（Android 原子 JSON 索引 / Windows `IndexedDB`，支持全局检索与会话内 `Ctrl+F`）。[更新说明](docs/chat-0.4.6.md) |
| **v0.4.5** | `2026-12-29` | 底部弹窗修复 & 稳定化汇总 | 修复 Android「退出登录」与「开始新对话」底部弹窗因透明主题透出底层导航栏及 `SheetHandle` 横拉变形问题，统一采用高对比度 `AppSheet` 毛玻璃卡片并补齐回归测试。[更新说明](docs/chat-0.4.5.md) |
| **v0.4.4** | `2026-12-29` | 后台保活升级 & Windows 布局修复 | Android 保活通道升级 `keepalive_v2` + `FOREGROUND_SERVICE_IMMEDIATE` + `KeepaliveReceiver` 2 分钟兜底唤醒 + 国产 ROM（荣耀/华为/小米/OPPO/vivo）后台冻结检测与权限直达；修复 Windows 长聊天记录下 CSS Grid 隐式行高顶出底部输入框与个人栏的问题。[更新说明](docs/chat-0.4.4.md) |
| **v0.4.3** | `2026-12-29` | 原生持久长连接 & 抗切换续传更新 | Android 原生 `remoteMessaging` 前台服务独立维护纯 Kotlin RFC-6455 WebSocket 长连接、返回键退居后台驻留不销毁引擎；应用内更新直连托管系统 `DownloadManager`、代理场景降级 `.part` HTTP Range 断点续传。[更新说明](docs/chat-0.4.3.md) |
| **v0.4.2** | `2026-12-29` | 后台提醒、断点续传与防穿模修复 | 引入 Android 前台更新下载保活、已校验 APK 本地复用（授完安装权限免重下）、高优先级消息横幅渠道 `messages_v2`；双端重构聊天页布局彻底修复消息上滑穿过打字框。[更新说明](docs/chat-0.4.2.md) |
| **v0.4.1** | `2026-12-29` | 内置注册、微信式个人页与上传修复 | 双端登录页新增「登录 \| 注册」与「忘记密码」（支持滑动验证与 60s 验证码，注册自动登录）；重构「我」与「个人信息」为微信式极简分组行，去除冗余说明文案并点击单项即改即存；修复 Windows 端 `/api/auth/avatar` 跨域 403 与 Flutter 端图片上传默认 MIME 被拒问题，后端改为魔数校验。[更新说明](docs/chat-0.4.1.md) |
| **v0.4.0** | `2026-12-29` | 通讯录、资料系统与图片修复 | 新增 `/oss-img/` 同源内联反代彻底修复 OSS 强制下载/代理裂图，头像缩略图缩小 66 倍；上线微信式通讯录（Windows 分段栏 / Flutter 三栏导航）、好友资料页、512px 压缩头像与签名/性别/地区编辑；功能性图标改灰白单色。[更新说明](docs/chat-0.4.0.md) |
| **v0.3.5** | `2026-12-29` | Liquid Glass 旗舰视觉 | 参考 `dickwu/apple-design-skill` 完成 Windows、共享通话界面与 Flutter 全端 Apple HIG / Liquid Glass 重绘、自动深色模式、弹性动效与无障碍回退；修复对比度、窄屏溢出与无障碍语义。 |
| **v0.3.4** | `2026-12-29` | Windows 与 Android 界面更新 | 统一蓝灰气泡、渐变头像和常驻搜索，改进输入区、小屏建群与通话按钮。[更新说明](docs/chat-0.3.4.md) |
| **v0.3.3** | `2026-12-28` | Slate UI 全端升级 | 参照 Slate 单色系设计规范（v1.0）全面重绘 Windows 桌面端、共享 WebRTC 通话界面（`call.css`）与 Flutter 设置/主题细节；12 组核心配色全部 WCAG AA/AAA 达标；同步刷新登录预览图并通过线上 `/api/chat/admin/release` 完成首次应用内更新发版（Android `versionCode=6`）。 |
| **v0.3.2** | `2026-12-28` | 音视频适配 & 应用内更新 | 共享 WebRTC 媒体层升级（回声消除/降噪/自动增益、摄像头切换、降级语音、扬声器路由与断线宽限）；Windows 设备自检面板与 **6 档 DIB + 256px PNG 混合猫咪 ICO**；Android `AudioManager` 路由与 `FileProvider` 安装器；iOS `CallViewController`（`WKURLSchemeHandler` + CallKit 双向静音）；服务端与全端内置**应用内版本更新推送、SHA-256 校验与下载安装**（Android `versionCode=5`）。 |
| **v0.3.1** | `2026-12-28` | iOS 推送与来电唤醒 | 新增 **iOS APNs 常规消息推送**（隐私安全不带正文 + 未读角标）与 **PushKit + CallKit 来电唤醒** 全链路（JDK 21 HTTP/2 ES256 `.p8` 客户端、设备令牌管理与换号覆盖、离线待接重放/`sync`）；修复 MySQL 5.7 联合唯一索引 767 字节限制（改用 `ascii` 索引）；同步升级客户端至 `0.3.1`（Android `versionCode=4`）。 |
| **v0.3.0** | `2026-12-28` | 跨端正式版 & 品牌升级 | 统一更名 **WenHeChat** 与全端猫咪 Logo；新增 **Windows x64 桌面端**；新增 **20 MiB 私密文件消息**、**WebRTC 语音/视频通话**、**昵称同步**、**HTTP 代理**、**安卓后台未读提醒**、**白名单实时吊销**；修复 PC/安卓多处隐患并完成线上 `wenheblue.cn` 部署验收。 |
| **v0.2.0** | `2026-12-21` | 体验打磨 & 开放注册互通 | 默认开放给所有非游客注册用户（`require-whitelist: false`，保留严格模式开关）；完善 Slate 单色系视觉规范、会话搜索、呼吸骨架屏、消息发送失败重试与乐观更新体验。 |
| **v0.1.0** | `2026-12-21` | 首个可用版本 | 搭建 Spring Boot 聊天核心模块（5 张 `chat_*` 表 + 一次性票据 WebSocket）与 Flutter Android 客户端，支持单聊/群聊、文字/图片消息、联系人选择、历史分页、未读计数与图片全屏预览。 |

> **向后兼容性**：`v0.4.6` 服务端新增的 `reply_to_id` 与 `recalled_at` 均为可空列，与 `v0.4.5` ~ `v0.3.0` 客户端完全互通；`v0.2.0` 安卓客户端仍可与服务端互通文字和图片消息。`v0.3.2+` 客户端支持应用内直接收到后续版本更新提醒并校验下载安装。

---

## 📦 下载与目录结构

客户端试用包请前往本仓库 [Releases](https://github.com/shixun926-dotcom/WenHeChat/releases) 下载（**不包含服务端 JAR**，管理员请从宿主后端构建）。

> **说明**：Android 试用 APK 使用与 `v0.2.0` 一致的 Debug 调试证书（支持覆盖安装升级）；Windows EXE 尚未做代码发布者签名，首次运行如遇 SmartScreen 提示请核对 SHA-256 后运行。

```text
WenHeChat/
├── assets/
│   └── logo.png                  # 猫咪品牌 Logo (512×512)
├── desktop/
│   └── chat/                     # Windows x64 客户端 (.NET 4.8 + WebView2)
│       ├── Program.cs            # 窗口容器、托盘通知、代理、CORS 诊断与原生自动更新
│       ├── build.ps1             # 校验 WebView2 SDK、生成混合猫咪 ICO 并编译打包
│       └── web/                  # 登录、会话、消息、设备自检、设置与更新弹窗界面
├── flutter/
│   └── chat_app/                 # Flutter Android / iOS 客户端
│       ├── lib/                  # API、WebSocket、本地存储与全套页面/组件
│       ├── android/              # 文件选择/保存、WebRTC 通话容器、后台未读任务、自适应图标
│       ├── ios/                  # Xcode 工程、Info.plist 与 15 档猫咪 AppIcon
│       └── test/                 # 代理校验、配置与可选联调测试
├── server-chat-module/           # Spring Boot 聊天服务端核心模块（源码摘录）
│   ├── schema-chat.sql           # 6 张 chat_* MySQL 表结构
│   ├── src/main/                 # ChatService / ApnsClient / ChatUpdateService / WS / Calls
│   └── src/test/                 # 集成、APNs、更新清单与多设备通话信令测试
├── docs/
│   ├── DEVELOPMENT.md            # 项目开发与运维文档（最新至 v0.4.6）
│   ├── chat-0.4.6.md             # v0.4.6 撤回、引用回复、已读回执细化与本地全文搜索
│   ├── chat-0.4.5.md             # v0.4.5 底部弹窗毛玻璃修复与稳定化汇总
│   ├── chat-0.4.4.md             # v0.4.4 后台保活升级、ROM 权限直达与 Windows 布局修复
│   ├── chat-0.4.3.md             # v0.4.3 原生后台长连接与抗切换续传更新
│   ├── chat-0.4.2.md             # v0.4.2 前台下载保活、高优先级通知与聊天防穿模
│   ├── chat-0.4.1.md             # v0.4.1 应用内注册、微信式个人页与图片上传修复
│   ├── chat-0.4.0.md             # v0.4.0 通讯录、资料系统与 /oss-img/ 内联反代
│   ├── chat-0.3.0.md ~ 0.3.4.md  # v0.3.x 跨端演进、音视频、Slate/Liquid Glass 与部署手册
│   ├── ios-apns-callkit.md       # iOS APNs 与 PushKit/CallKit 配置指南
│   └── screenshots/              # 界面截图
├── CHANGELOG.md                  # 详细版本更新日志
└── LICENSE                       # MIT + NO CLAUDE License (MITNC-1.0)
```

---

## ⚡ 快速开始

### 1. Windows x64 客户端构建

环境要求：64 位 Windows、PowerShell、.NET Framework 4.8、Microsoft Edge WebView2 Runtime。

```powershell
./desktop/chat/build.ps1
```

脚本会自动校验 NuGet `Microsoft.Web.WebView2` SDK SHA-256 摘要，从 `desktop/chat/web/logo.png` 生成 6 档 DIB BMP + 256px PNG 混合格式 `chat.ico`，编译 `WenHeChat.exe` 并输出 `WenHeChat-0.4.6-win-x64.zip`。解压全部文件后运行 `WenHeChat.exe`（保留同目录 DLL、许可证与 `web/`）。

### 2. Android 客户端测试与构建

环境要求：Flutter `3.50.x`、Android SDK、JDK 25（规避旧图片插件在 JDK 17 下的 Lint 报错）。

```powershell
cd flutter/chat_app
flutter pub get
flutter test
flutter build apk --release
```

可选联调测试（仅连本地测试服 `127.0.0.1:18428`）：

```powershell
flutter test --dart-define=CHAT_FIXTURE_PASSWORD=你的测试密码
```

### 3. 服务端接入与部署

`server-chat-module/` 展示了聊天模块在 Spring Boot 宿主项目（`cn.wenheblue.blog`）中的完整源码与建表脚本：

- **表结构**：在 MySQL 中幂等执行 [`server-chat-module/schema-chat.sql`](server-chat-module/schema-chat.sql)（6 张表：`chat_whitelist`、`chat_conversation`、`chat_member`、`chat_message`、`chat_ws_ticket`、`chat_push_device`）。
- **反向代理**：在 Nginx 中单独配置 `location = /api/chat/files`（`client_max_body_size 21m;`、`proxy_read_timeout 120s;`），并保留 `/api/` 与 `/ws/` 的 WebSocket 升级头。
- **CORS / WebSocket 来源**：放行桌面端虚拟来源 `https://chat-desktop.invalid` 以及站点域名。
- **关键环境变量**：

| 变量 | 说明 |
|---|---|
| `CHAT_REQUIRE_WHITELIST` | `false`（默认，全站注册用户可用）/ `true`（仅白名单成员可用） |
| `CHAT_ADMIN_TOKEN` | 独立管理员令牌，留空则关闭白名单管理接口（切勿打包到客户端） |
| `CHAT_FILE_DIR` | 私有附件目录（需运行用户如 `www-data` 可写，远离静态站点目录） |
| `CHAT_UPDATE_MANIFEST` | 可选，应用内更新清单 JSON 路径（默认 `./data/chat-updates.json`，需 `www-data` 可写） |
| `CHAT_STUN_URL` / `CHAT_TURN_URL` | 可选音视频穿透/中继地址 |
| `CHAT_TURN_USER` / `CHAT_TURN_PASSWORD` | 可选 TURN 凭证（仅配置受限中继凭证） |
| `CHAT_APNS_ENABLED` | `false`（默认）/ `true` 开启 iOS APNs 消息推送与 PushKit VoIP 来电唤醒 |
| `CHAT_APNS_TEAM_ID` / `CHAT_APNS_KEY_ID` / `CHAT_APNS_KEY_PATH` | Apple 10 位 Team ID、Key ID 与 `.p8` 私钥路径 |
| `CHAT_APNS_BUNDLE_ID` / `CHAT_APNS_ENV` | 默认 `com.wenheblue.chatApp` 与 `production`（单设备可按构建自动上报） |

更多上线、回退、容灾与验收清单请查阅 [docs/chat-0.3.0.md](docs/chat-0.3.0.md) 与 [docs/ios-apns-callkit.md](docs/ios-apns-callkit.md)。

---

## 📱 iOS 支持与路线图

仓库内已包含 Flutter `ios/Runner` 工程，并已同步 **`WenHeChat`** 显示名与全部 **15 档无透明通道猫咪 AppIcon**。登录、会话、联系人、历史分页、代理与权限管理均可直接复用，后续在 macOS / Xcode 环境中补齐以下能力即可出包：

- [x] Swift 端接入 APNs 消息推送、PushKit VoIP 唤醒与 CallKit 系统级来电界面（`PushManager.swift` / `CallKitManager.swift`，待 macOS 签名与真机验收）
- [x] iOS 音视频媒体层（`CallViewController.swift` + `ios/Runner/rtc/`，`WKURLSchemeHandler` 安全上下文，待 macOS 编译签名与真机验收）
- [ ] Swift 端文件选择与导出通道（对齐 Android `wenhe/chat` MethodChannel）
- [ ] 正式签名与 TestFlight 分发流程
- [ ] 多实例部署场景下的跨节点消息与通话信令路由（当前通话信令与实时连接在单进程内维护）

---

## 📄 开源协议

本项目遵循仓库根目录的 [MIT + NO CLAUDE License (MITNC-1.0)](LICENSE)。
