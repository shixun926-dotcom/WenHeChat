# WenHeChat 0.3.0 · 安装、部署与验收

这次更新沿用网站账号、会话和聊天数据库。**2026-12-28 已完成统一更名 `WenHeChat` 与猫咪 Logo 替换、PC/安卓端排查修复，以及线上 `wenheblue.cn` 服务端与 Nginx 上线验证。** 现有 0.2.0 仍可使用文字和图片，双方都升级到 0.3.0 后才能通话和完整处理文件消息。网站公开下载区暂未改动。

## 客户端

| 软件包 | 使用方式 |
|---|---|
| WenHeChat-0.3.0-android.apk | 安卓安装包，包含 ARM64、ARMv7、x86_64。使用与 0.2.0 相同的包名和 Android 调试证书，版本号为 3。适合内部试用。 |
| WenHeChat-0.3.0-win-x64.zip | 在 64 位 Windows 解压全部文件，运行 WenHeChat.exe。保留同目录的 DLL、许可证和 web 文件夹。使用 .NET Framework 4.8 和 Microsoft Edge WebView2 Runtime。EXE 未做发布者签名。 |
| blog-server-1.0.0.jar | 对应的完整站点后端，包含新版聊天服务。仅供服务器管理员部署，不放入公开下载区。 |

以上文件位于项目的 `releases/chat-0.3.0/`，可用同目录 SHA256SUMS.txt 核对。新版 APK 与旧版证书摘要相同，尚未做真机覆盖安装测试。更换签名会影响已安装用户升级，正式分发前应确定证书保管与迁移方式。

### 日常使用

1. 用网站手机号或邮箱登录。默认服务地址为 `https://wenheblue.cn`。内网部署可在登录页修改服务器地址。建议使用受信任的 HTTPS 域名。
2. 在安卓端点击新建对话，或在 Windows 端点击「＋」。输入昵称或账号搜索，选择一人单聊。群聊需填写群名。客户同样需要站点账号，受相同准入规则约束。
3. 发送文字、相册图片或文件。每个普通文件限 1 字节到 20 MiB。点击文件消息进行下载，安卓由系统选择保存位置。历史图片沿用原有 OSS 接口及其权限配置。要使用新版会话成员鉴权传输图片，可把图片作为文件发送。
4. 单聊双方在线时可发起语音或视频，支持接听、拒绝、静音、关闭摄像头及挂断。视频需摄像头和麦克风权限。安卓需要支持 WebRTC 的系统 WebView。多个设备同时登录时，先接听的设备进入通话。
5. 返回会话或重新登录可查看未读消息，向上加载历史。安卓在「个人与系统设置」开启新消息通知并授权后，连接存活时实时提醒，后台另以系统任务约每 15 分钟检查一次 HTTPS 服务器。省电、断网、重启或强行停止会影响任务，重新打开应用可恢复。Windows 在程序运行时通过托盘提醒，退出后重登补收。未接入厂商推送，应用关闭时无法保证即时来电唤醒。
6. 个人设置中修改的是网站共享昵称，历史消息保留原显示名。HTTP 代理使用 `主机:端口`，不填账号密码。安卓留空直连，可在登录前或登录后保存。Windows 在登录页应用代理后重新加载，留空使用系统设置。代理覆盖登录、聊天接口、附件和 WebSocket 信令。安卓图片预览使用现有图片加载器。音视频媒体连接由 WebRTC 管理，单独配置中继。

## 服务器管理员

### 部署与回退

- 使用现有单实例 Spring Boot 生产配置、Java 21 或兼容版本、MySQL 和站点账号。数据库表结构不变。会话、消息、成员和已读位置沿用原表。附件消息类型为 `file`，正文保存原文件名，服务器以消息 ID 命名磁盘文件。
- 先备份旧 JAR、环境配置、Nginx 站点配置、数据库及附件目录。项目 `deploy/blog-server.service` 使用 `/opt/wenheblue/server/blog-server-1.0.0.jar`、`/etc/wenheblue/env` 和 `prod`。将新版 JAR 替换到该路径前，确认附件目录持久可写、容量和备份策略均已安排。按现有运维流程重启 `blog-server`。
- 从 `deploy/nginx.conf` 合并 `location = /api/chat/files` 段，允许 21 MiB 请求体并给上传预留 120 秒。保留原有 `/api/` 和 `/ws/` 反向代理与 WebSocket 升级头。先执行 `nginx -t`，通过后再平滑重载。不要覆盖站点其他独立配置。
- 安卓和 Windows 共用 `/api/auth/login` 和 `/api/chat/**`。登录后以临时票据连接 `/ws/chat`。Windows 本地界面使用 `https://chat-desktop.invalid` 虚拟来源，服务端已允许该来源访问所需接口，部署时保留相应 CORS 和 WebSocket 来源设置。无需为它注册域名。
- 消息在数据库提交后推送。文件下载会再次检查登录、准入和会话成员身份。服务端没有自动清理聊天附件，请监测磁盘容量。实时连接与来电状态存在单个进程内，多实例部署需额外实现跨节点消息和信令路由。
- 若需回退，恢复原 JAR 和原代理配置，保留数据库与附件目录。旧版后端无法下载新附件或处理通话信令。

### 环境与授权

| 环境变量 | 用途 |
|---|---|
| CHAT_REQUIRE_WHITELIST | 沿用原默认值 false，所有站点注册用户可用。企业内部部署建议设为 true，仅允许白名单账号。 |
| CHAT_ADMIN_TOKEN | 独立管理员令牌，留空时关闭管理接口。仅在服务器环境中配置，不打包到客户端。 |
| CHAT_FILE_DIR | 默认相对工作目录的 data/chat-files。建议使用独立持久目录，放在静态站点及下载区之外。 |
| CHAT_STUN_URL | 例如 `stun:rtc.example.org:3478`，填写实际可用的服务地址。 |
| CHAT_TURN_URL | 例如 `turns:rtc.example.org:5349?transport=tcp`，填写企业部署的中继地址。 |
| CHAT_TURN_USER / CHAT_TURN_PASSWORD | TURN 账号和凭证。按部署策略限制额度、定期轮换。 |

管理界面位于「个人与系统设置 → 授权管理」。在可信 HTTPS 服务器上输入管理员令牌，按手机号或邮箱添加成员，按账号标识移除成员。令牌只在当前管理界面使用。白名单模式下移除后立即断开对应账号现有聊天连接。在开放模式下移出名单不会禁用注册用户。白名单控制整个聊天服务的准入，未实现部门隔离或客户分区。

首次启用严格白名单时，可在可信管理终端通过现有接口预先添加首位管理员账号。下例假定服务器域名及管理员令牌已由受控环境注入。

```powershell
$headers = @{ 'X-Chat-Admin-Token' = $env:CHAT_ADMIN_TOKEN }
$body = @{ account = 'admin@example.org' } | ConvertTo-Json
Invoke-RestMethod -Method Post -Uri "$env:CHAT_ORIGIN/api/chat/admin/whitelist" -Headers $headers -ContentType 'application/json' -Body $body
```

通话默认不连接第三方中继，可在局域网及网络允许直连的环境使用。跨公司网络、移动网络等场景应配置可用的 STUN 和 TURN，并进行跨网实测。当前 `/api/chat/rtc` 会向已获准使用聊天的账号返回所配置的 ICE 地址与 TURN 凭证，不能填入中继服务器管理密钥。中继流量可能产生费用。

### 构建与验收

- 后端在 `server` 执行 `mvn package`。本次 20 个测试通过，覆盖票据、联系人、消息分页、未读位置、文件鉴权与重试、群聊限制、多设备接听和掉线清理。在这台 Windows 主机上，JDK 的本地域套接字初始化失败时，使用仅对构建进程生效的 `-Djdk.net.unixdomain.tmpdir` 指向不存在的临时子目录，让 JDK 使用 TCP 回环。
- 安卓在 `flutter/chat_app` 使用 Flutter 3.50.3，先执行 `flutter pub get`，再执行 `flutter test` 和 `flutter build apk --release`。本机使用 JDK 25 编译，JDK 17 会触发原图片插件的 Lint 错误。已缓存依赖时也可从 `android` 运行 `.\gradlew.bat --offline assembleRelease`，需先确认 local.properties 中版本为 0.3.0、版本码为 3。
- Flutter 的 4 项测试包含一项可选联调。设置 `--dart-define=CHAT_FIXTURE_PASSWORD=测试密码` 后，用只监听 127.0.0.1:18428 的独立测试服务器及已授权的 a@example.com、b@example.com 测试。已验证真实 Dart 网络栈、WebSocket、中文文件名、字节一致性、代理请求与偏好保存。分析器还提示旧版 Flutter Material 导入已弃用。
- Windows 在项目根目录运行 `./desktop/chat/build.ps1`，需 64 位 Windows、PowerShell、.NET Framework 和 WebView2。脚本校验 NuGet SDK 摘要并打包本地资源及运行库。已验证 Windows 窗口实际加载、登录和 WebSocket 连接。
- 在独立 H2 测试库用两个桌面端页面验证了文字、附件下载内容、离线重登、双向视频、语音、静音和挂断。媒体测试使用模拟设备。另已验证移出白名单后 WebSocket 立即关闭、REST 请求被拒绝，重新授权可恢复访问。
- 发布前仍需在安卓真机和 Windows 实机之间验证覆盖安装、权限拒绝、后台通知、不同网络下的通话、文件另存和实际代理环境。当前没有连接安卓真机。

### 品牌升级、排查修复与线上部署记录（2026-12-28）

- **统一更名与 Logo**：Windows（可执行文件、窗口、托盘、网页端、7 档 PNG-in-ICO）、Android（`application-label`、`mipmap-*`、自适应图标、通知大图、登录页/会话顶栏）、iOS（`Info.plist` 与 15 张无透明通道 AppIcon）、服务端权限提示及文档全部更新为 `WenHeChat` 与猫咪 Logo；Android 包名保持 `com.wenheblue.chat_app` 以支持覆盖安装，Windows 本地配置目录保持 `WenheBlue\Chat`。
- **PC 端无法登录排查与修复**：确认线上此前仍运行 0.2.0 后端，对 `Origin: https://chat-desktop.invalid` 的预检、REST 与 WebSocket 请求均返回 `403`。为桌面端补充 `proxy.txt` 去空白、打开异常时释放 `WebView2`、启用 `TLS 1.2` 的只读 CORS 预检诊断（明确提示服务端版本/来源问题），并兼容 `access.restricted` 缺省与 `f.reason` 为空，同时补齐 CSP `img-src 'self'`。
- **安卓端隐患修复**：加固 `UnreadJob.kt` 代理端口解析；为 `CallWindow.kt` 关闭弹窗增加异常保护；在 `chat_socket.dart` 加固来电信令字段类型转换并在「登录已失效/未开通」时停止无限重连；在 `api.dart` 将下载响应头校验放宽为 `startsWith('application/octet-stream')`。
- **线上部署与验收**：已备份原 JAR、`env`、`wenheblue.cn.conf` 及 MySQL `wenhe_blog` 至 `/opt/wenheblue/backups/chat030-20261228102907/`；创建 `www-data` 可写的 `/opt/wenheblue/server/data/chat-files`（`750`）；升级 `blog-server-1.0.0.jar`（SHA-256 `2b904766f9928a7a3c10d49869c8c944e39638b274883230a23ea3affad35a97`）并确认启动正常；在 `/www/server/panel/vhost/nginx/wenheblue.cn.conf` 合并 `location = /api/chat/files` 并完成 `nginx -t` 与重载。
- **线上实测**：`OPTIONS /api/auth/login`、`OPTIONS /api/chat/files` 返回 `200` 且放行 `https://chat-desktop.invalid`；`GET /api/chat/access` 与 `GET /api/chat/rtc` 返回 `401` JSON 并带 CORS 头；`GET /ws/chat?ticket=invalid` 返回 `101 Switching Protocols`；真实 `WenHeChat.exe` WebView2 跨域请求 `/api/chat/rtc` 返回 `401` JSON；站点首页返回 `200`。
- **APK 校验**：`aapt2` 确认 `application-label='WenHeChat'`、自适应图标与 `assets/logo.png` 已打入，签名 SHA-256 与 0.2.0 APK 一致（`70274d013fae5d3d13eecd697630e5641f0094f9015e8cfb3e9ef2e02e1403af`）。`flutter test` 通过（3 通过、1 可选联调跳过），`mvn package` 20/20 测试通过。

## iOS 可行性

可以实现。仓库已有 Flutter 的 `ios/Runner` 和 Xcode 工程，登录、会话、联系人、历史记录、接口、代理和权限管理可复用。当前没有生成 IPA。

| 工作项 | 需要补齐的内容 |
|---|---|
| 文件 | 在 Swift 端实现与安卓相同的文件选择及导出通道，验证沙箱和文件访问权限。 |
| 音视频 | 补齐麦克风用途说明，核对相机说明，接入 iOS 的 WebRTC、音频会话及来电界面，复用当前信令协议。 |
| 通知 | 用 APNs 实现设备注册和离线消息推送。若要在后台接听来电，服务端还需保留待接通话并发送 VoIP 推送，客户端接入 PushKit 和 CallKit。 |
| 构建与分发 | 使用 macOS、Xcode、开发签名与真机检查网络权限、后台行为和音视频。正式分发再确定开发者团队及 TestFlight 等渠道。 |

参考[Flutter iOS 环境与签名说明](https://docs.flutter.dev/platform-integration/ios/setup)、[Apple APNs 注册流程](https://developer.apple.com/documentation/usernotifications/registering-your-app-with-apns)和[Apple VoIP 来电处理](https://developer.apple.com/documentation/pushkit/responding-to-voip-notifications-from-pushkit)。
