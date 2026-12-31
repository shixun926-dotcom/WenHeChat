# 更新记录（CHANGELOG）

本文档按版本倒序记录 **WenHeChat** 从首个原型到当前线上正式版的演进过程、问题修复与验证结论。

---

## v0.5.9 · 2026-12-31 — 微信风格发图编辑器、文件编辑、语音消息与「+」功能底栏

完整发布记录见 [docs/chat-0.5.9.md](docs/chat-0.5.9.md)。

- **版本号**：统一升至 **`0.5.9`**（Android `0.5.9+26` / Windows `0.5.9` Build 26），同步部署新版 Spring Boot 服务端。
- **微信风格图片发送预览与内置编辑器（双端）**：
  - 移除 PC 端发送栏右下角独立「原图」勾选框；双端选图/贴图/拖图均进入微信风格深色预览页，底部依次提供 **「编辑」｜「○ 原图 (大小)」｜绿色「发送」**。
  - 内置完整图片编辑器：支持 6 色画笔涂鸦、马赛克打码、文字标注、90° 旋转、裁剪与撤销；未编辑勾选「原图」严格零重编码直传原始字节。
- **文件发送前编辑（双端）**：发送普通文件前可修改文件名，对文本/Markdown/JSON/代码等 UTF-8 文件支持直接在线编辑文件内容后再发送。
- **微信风格输入底栏与语音消息全链路互通（后端 + Android + Windows PC）**：
  - 后端新增 `POST /api/chat/voice`（魔数校验 M4A/WebM/OGG/MP3/WAV/AMR，10 MB 上限）与 `kind=voice` 消息类型。
  - Android 重构聊天底栏为微信布局：左侧语音/键盘切换（「按住 说话」实时音量 HUD + 上滑取消），右侧仅保留表情与「+」按钮（有文字时自动切为绿色「发送」）；点击「+」展开微信风格四列功能面板（相册 / 拍摄 / 文件 / 音视频通话）。
  - Windows 输入栏精简为语音输入 / 表情 /「+」更多功能面板，双端渲染微信风格三段声波语音气泡并支持代理友好本地缓存播放。
- **验证**：后端 `mvn test` **12/12 通过**；Flutter `flutter test --no-pub` **34 通过 / 1 跳过 / 0 失败**；Windows `node --check` 与打包通过。

---

## v0.5.8 · 2026-12-31 — 微信式右上角「+」菜单、原生扫一扫、看图手势修复与独立管理面板

完整发布记录见 [docs/chat-0.5.8.md](docs/chat-0.5.8.md)。

- **微信风格右上角「+」深色菜单（无收付款）**：双端统一为带尖角的深色悬浮菜单，提供发起群聊、发起单聊、扫一扫（Android）与管理面板入口。
- **Android 原生「扫一扫」**：基于 Camera2 + 离线 `zxing-core-3.5.3.jar`（零 GMS 依赖），支持动画扫描线、手电筒与相册识图，完整预留桌面/网页端扫码登录协议（`wenhechat://login?...`）及群名片/聊天号识别。
- **图片查看器拖动乱移修复（双端）**：`100%` 适配窗口时锁定平移并将左右滑动交给切图；双指/双击/滚轮放大后仅在图片边界内平移。
- **独立企业管理面板（双端）**：PC 左侧主导航栏新增独立盾牌控制台入口（整屏工作台 + 统计卡片 + 一键锁定退出）；Android「我」页与「+」菜单直达管理面板。

---

## v0.5.7 · 2026-12-31 — 微信风格看图器、短视频播放重构与群聊九宫格默认头像

完整发布记录见 [docs/chat-0.5.7.md](docs/chat-0.5.7.md)。

- **双端看图器重构**：Android 切换纯黑 `#000000` 全屏不裁切预览与底栏工具按钮；Windows 根治竖图裁切问题并改为微信 PC 浅灰 `#EAECEF` 专业窗口。
- **短视频播放重构**：Android 改用代理友好磁盘缓存下载 + 硬件加速 `TextureView + MediaPlayer`，彻底解决视频打开黑屏转圈异常。
- **微信风格群聊默认九宫格头像（双端）**：完整实现 1~9 人微信排版拼图头像，覆盖会话列表、通讯录、聊天顶栏、搜索与转发弹窗。

---

## v0.5.6 · 2026-12-31 — 微信风格发送进度环、状态栏静默保活与未读条数通知

完整发布记录见 [docs/chat-0.5.6.md](docs/chat-0.5.6.md)。

- **微信风格图/视频上传进度环（双端）**：分片流式上报真实网络进度，照片叠加纯白圆环、视频叠加圆环暂停标志与纯净时长。
- **移除状态栏常驻保活打扰**：Android 切换 `keepalive_silent_v3`（`IMPORTANCE_MIN`），去除顶部状态栏常驻图标与反复刷新提示。
- **未读条数精准提醒（双端）**：通知栏与桌面托盘精确累加显示单会话及多会话收到消息条数，跨端已读自动消零。

---

## v0.5.5 · 2026-12-31 — 高清图片分层传输 & 微信风格一体化拍摄

完整发布记录见 [docs/chat-0.5.5.md](docs/chat-0.5.5.md)（高清图片技术文档见 [docs/hd-image-transfer.md](docs/hd-image-transfer.md)）。

- **版本号**：统一升至 **`0.5.5`**（Android `0.5.5+22` / Windows `0.5.5` Build 22），同步部署 Spring Boot 生产服务端并启用 ECS 私有本地存储 `/var/lib/wenhe-blog/images`。
- **高清图片分层传输（覆盖 `AC-01` – `AC-16`）**：
  - 后端新增 `image_asset` / `image_variant` / `image_reference` 三表与 `chat_message.image_asset_id`；实现 `POST /api/images`、`GET /api/images/{id}`、`POST /api/images/{id}/sign`、`GET /api/images/{id}/{variant}`。
  - 原件与衍生图严格分离：`NORMAL` 模式异步生成 `360px` 缩略图与 `2048px` 高清预览（EXIF 摆正、sRGB、保留透明 PNG、彻底剥离 GPS/设备元数据）后删除暂存源件，`/original` 返回 `404`；`ORIGINAL` 模式持久化不可变原始字节并支持按需下载与客户端真实 SHA-256 校验。
  - 支持私有本地存储（`0700`）与可选私有 OSS、每请求实时鉴权、魔数白名单 + 解压炸弹拦截、幂等键与 `409` 冲突保护、`ETag`/`304`、`Range`/`206`/`416`、有界工作池租约恢复及多引用撤回隔离与孤儿 GC。
  - Windows 与 Android 双端新增「原图」开关（原图模式零 Canvas 重绘直传）、实时上传/处理进度与重试、聊天列表仅请求带鉴权 `/thumbnail`（等比占位）、看图器先载 `/preview` 并仅在 `originalAvailable=true` 时显示「查看原图 (大小)」按钮。
- **微信风格一体化拍摄（单点拍照，长按 15 秒摄像）**：
  - **Windows 桌面端**：移除模式切换栏，统一为单个带 SVG 绿色环形进度条的快门——轻触（< 260ms）拍高清照片（发前可勾选原图），长按录制最长 15 秒短视频、松手即止。
  - **Android 客户端**：新增原生 Kotlin `CameraCaptureActivity`（纯 Android SDK Camera2 + MediaRecorder），点击拍摄直达全屏取景页，单点拍照、长按震动反馈并驱动 60fps 绿色环形进度条录制 15 秒内 MP4 短视频，支持前后翻转与发前预览。
- **验证**：后端 `mvn clean package` **49/49 通过**（含 `HdImageTransferAcceptanceTest` 全量 `AC-01`–`AC-16`）；Windows `node --check` 与无头 Edge CDP 网络隔离/SHA-256 审计 0 报错；Flutter `flutter test --no-pub` **28 通过 / 1 跳过 / 0 失败**，Release APK 构建与线上部署验收全部通过。

---

## v0.5.0 – v0.5.4 · 2026-12-30 — 企业分组管理、微信式表情/群聊增强、PC 自由布局看图器与音视频拍摄

完整分版记录见 [v0.4.7](docs/chat-0.4.7.md)、[v0.5.0](docs/chat-0.5.0.md)、[v0.5.1](docs/chat-0.5.1.md)、[v0.5.2](docs/chat-0.5.2.md)、[v0.5.3](docs/chat-0.5.3.md)、[v0.5.4](docs/chat-0.5.4.md)。

- **`v0.5.4`**：修复 Android 单聊不显示头像与全屏图片无法放大问题；双端移除低质强压缩；新增高清拍照与 15 秒内短视频消息及双端独立视频播放器。
- **`v0.5.3`**：Windows 支持自由拖动调节侧栏与输入区占比、专业看图器（滚轮缩放/拖拽/1:1/旋转/翻图）、完整右键菜单（复制/放大阅读/转发/多选/粘贴图文）与表情包上传修复。
- **`v0.5.2`**：新增微信风格表情面板与云端自定义表情包；群聊支持群公告、群二维码、群昵称、置顶/免打扰、邀请确认与右侧成员抽屉。
- **`v0.5.1`**：企业分组支持汉语拼音首字母排序；Windows 通讯录切换为微信式右栏联系人详情卡片。
- **`v0.5.0`**：新增企业管理员设置（扁平有序通讯录分组、员工分组指派与账号注销实时踢下线）。
- **`v0.4.7`**：Windows PC 端升级为微信 4.0 三栏视觉骨架，支持 Ctrl+V 贴图预览与拖拽直发。

---

## v0.4.6 · 2026-12-29 — 消息撤回、引用回复、已读回执细化 & 本地消息全文搜索

完整发布记录与校验值见 [docs/chat-0.4.6.md](docs/chat-0.4.6.md)。

- **版本号**：统一升至 **`0.4.6`**（Android `0.4.6+15` / Windows `0.4.6.0`），同步升级线上 Spring Boot 服务端及 MySQL `chat_message` 可空列（`reply_to_id`、`recalled_at`），向后兼容旧版客户端。
- **消息撤回（2 分钟内）**：
  - 后端新增 `POST /api/chat/messages/{id}/recall`（仅发送者 2 分钟内可用、幂等），清空正文与图片地址、在事务提交后清理私有附件文件、更新会话最新摘要并排除在未读数之外，同时通过 WebSocket 广播 `type: "recall"`。
  - 双端实时替换为居中系统撤回条（`你撤回了一条消息` / `XXX 撤回了一条消息`），并将引用该消息的预览卡片同步刷新为「原消息已撤回」。
- **引用回复**：
  - 文本、图片、文件发送均支持携带可选 `replyToId`（同会话归属校验），列表分页批量加载 `ReplyPreview`。
  - 双端输入框上方新增可取消的待引用预览条；气泡内嵌可点击引用卡片，点击自动定位跳转至原消息（支持自动翻页拉取）并高亮闪烁提示。
- **已读回执细化**：
  - `MemberView` 新增 `lastReadMessageId`、`MessagePage` 新增 `readCursors`；`markRead` 推进时实时广播 WebSocket `type: "read"` 回执事件。
  - 单聊实时区分 `✓ 未读` 与 `✓✓ 已读`；群聊展示 `未读` / `N 人已读` / `全部已读`，点击可查看已读与未读成员详情列表。
- **本地消息全文搜索**：
  - **Android / Flutter**：新增 `LocalMessageStore`（应用私有目录按账号原子落盘 JSON 缓存），登录后后台预热未缓存会话，退出登录自动清理。
  - **Windows 桌面端**：新增基于 `IndexedDB`（`wenhe_chat_local_v1`）的按账号本地消息索引与后台预热。
  - 支持空格多词 AND 检索：会话列表全局搜索新增「本地聊天记录」命中分组并高亮关键词，点击直达对应消息；会话内支持顶部搜索按钮 / `Ctrl+F` 定位、上下条切换与「拉取更早」扩展本地索引。
- **验证**：后端 `mvn clean package` **31/31 测试全部通过** 并部署至生产 MySQL 验证通过；Flutter `flutter analyze` 0 error / 0 warning、`flutter test` **20 通过 / 1 可选跳过**；Windows `node --check` 与无头 Edge CDP 全功能/视觉回归零报错；线上双端 SHA-256、`Range 206`、`/api/chat/update` 与公网 `/api/chat/messages/0/recall` 路由验收通过。

---

## v0.4.5 · 2026-12-29 — Android 后台持久保活、抗切换断点续传更新、Windows 布局修复 & 底部弹窗完善

完整发布记录见 [docs/chat-0.4.5.md](docs/chat-0.4.5.md)（含 [v0.4.2](docs/chat-0.4.2.md)、[v0.4.3](docs/chat-0.4.3.md)、[v0.4.4](docs/chat-0.4.4.md) 演进）。

- **版本号**：统一升至 **`0.4.5`**（Android `0.4.5+14` / Windows `0.4.5.0`），与 `v0.4.1` 服务端完全兼容。
- **Android 后台持久在线与实时消息提醒重构**：
  - 原生层新增 `remoteMessaging` 前台服务（`ChatNotifyService`），独立于 Flutter UI 线程维护纯 Kotlin RFC-6455 TLS WebSocket 长连接、30 秒心跳应答、网络切换（Wi-Fi/5G）立即重连与未读补拉；保活通知升级为 `IMPORTANCE_LOW` + `FOREGROUND_SERVICE_IMMEDIATE` 并配置 `stopWithTask="false"`。
  - 新增 `KeepaliveReceiver` 2 分钟低功耗 `AlarmManager.setAndAllowWhileIdle` 兜底唤醒、`UnreadJob` 独立本地凭据与 200 条消息 ID 去重，主页按返回键改用 `moveTaskToBack(true)` 转入后台驻留不销毁连接。
  - 新增国产 ROM 后台冻结自动检测与荣耀 / 华为 / 小米 / OPPO / vivo「应用启动管理 / 后台运行权限」一键直达入口，消息页冻结告警横幅与设置页「后台在线 / 曾被冻结」实时徽标。
- **应用内更新抗切换下载与断点续传（Android）**：
  - 直连默认托管至 Android 系统 `DownloadManager`（切软件、锁屏不中断，完成自动校验 SHA-256 并调起安装器）；代理或异常时自动降级至前台服务 + `.part` HTTP `Range` 断点续传，支持已下载字节进度显示、「继续下载」与回前台自动续传；已校验 APK 长期缓存，授权「安装未知应用」返回自动继续安装。
- **双端界面与布局修复**：
  - 修复 Android 聊天列表上滑穿过底部输入框的问题（`Column(Expanded(ClipRect(ListView)), InputBar)`）。
  - 修复 Android「退出登录」与「开始新对话」底部弹窗因透明主题透出底层导航栏及 `SheetHandle` 横向拉伸问题，统一使用 `AppSheet` 高对比度毛玻璃卡片并补齐自动化回归测试。
  - 修复 Windows 端 `chat.css` 在长聊天记录下 `body` / `#app` 隐式 Grid 行高被撑爆导致底部打字框与左下角个人设置栏被顶出窗口的问题，同步修正文件气泡下载箭头方向。
- **验证**：Windows `node --check`、无头 Edge 60 条长消息盒模型实测与 `build.ps1` 构建通过；Flutter `flutter analyze` 0 error / 0 warning、`flutter test` **18 通过 / 1 可选跳过**；线上双端 SHA-256、Range `206` 及 `/api/chat/update` 验收通过。

---

## v0.4.1 · 2026-12-29 — 应用内注册、微信式个人页 & 图片/头像上传修复

完整说明与校验值见 [docs/chat-0.4.1.md](docs/chat-0.4.1.md)。

- **版本号**：统一升至 **`0.4.1`**（Android `0.4.1+10` / Windows `0.4.1.0`），同步升级线上服务端与 Nginx `/api/` 上传超时配置。
- **应用内注册与重置密码（Windows + Flutter）**：
  - 登录界面新增 `登录 | 注册` 分段切换与 `忘记密码` 入口，完整接入 `/api/auth/captcha` 滑动验证（响应式坐标映射）、`/api/auth/send-code` 60 秒倒计时验证码、`/api/auth/register` 注册自动登录及 `/api/auth/reset-password`。
  - 提交失败自动重置并刷新一次性滑动验证票据。
- **微信式极简个人页面（Windows + Flutter）**：
  - 精简「我」页与「个人信息」页，移除大段解释文字与重复设置表单；「个人信息」以分组行展示 `头像`、`名字`、`聊天号`、`性别`、`地区`、`个性签名`，点击单项即改即存。
  - 「设置」页分离系统通知、版本检查、服务器/代理与授权管理。
- **图片与头像上传根因彻底修复**：
  - 修复 Windows 桌面端因 `WebConfig.java` 未对 `/api/auth/avatar` 等认证路径放行 `https://chat-desktop.invalid` 触发 `403 Invalid CORS request` 的问题（改为统一放行 `/api/auth/**`）。
  - 修复 Flutter 端 `MultipartFile.fromPath` 缺失 `contentType` 导致发送 `application/octet-stream` 被拒的问题，改为按文件头魔数识别并携带标准 `image/*` MIME。
  - 后端 `OssStorageService` 改为文件头魔数识别真实 JPEG / PNG / GIF / WebP 格式并记录异常日志；Nginx `/api/` 超时调整为 `60s` 并显式声明 `client_max_body_size 10m`。
- **验证**：后端 `mvn test` 全量通过（含 `OssImageDetectionAndCorsTest`）；Flutter `flutter analyze` 0 error / 0 warning、`flutter test` **17 通过 / 1 可选跳过**；线上 `/api/auth/avatar` 与 `/api/auth/register` CORS 预检、下载直链及应用内更新接口验收通过。

---

## v0.4.0 · 2026-12-29 — 微信式通讯录、资料系统、灰白图标 & 图片内联反代修复

完整说明、校验值与 Nginx 反代配置见 [docs/chat-0.4.0.md](docs/chat-0.4.0.md)。

- **版本号**：统一升至 **`0.4.0`**（Android `0.4.0+9` / Windows `0.4.0.0`），同步升级线上后端与数据库可空字段。
- **图片与头像彻底修复**：
  - 定位双端裂图根因：阿里云 OSS 默认域名强制返回 `Content-Disposition: attachment` / `x-oss-force-download: true`，且本地代理访问 OSS 默认域名发生 TLS 握手失败。
  - Nginx 新增受限 `/oss-img/avatar/` 与 `/oss-img/chat/` 内联反代（剥离强制下载头，改为 `inline` + `nosniff` + 长期缓存）；后端统一改写 OSS 地址，列表/气泡使用 256px 缩略图（`721 KB` → **`10.9 KB`**，缩小约 66 倍），历史消息动态刷新最新头像。
  - Windows `renderRooms()` 原位复用 DOM 节点避免刷新闪烁并支持预加载；Flutter `AppAvatar` 补齐 `cacheWidth` / `cacheHeight`、`gaplessPlayback` 与 `precacheAll()`；双端上传头像自动压缩至 512px。
- **通讯录与个人资料**：
  - 后端 `game_user` 新增可空列 `bio`、`gender`、`region`；新增 `GET /api/chat/profile`、`GET /api/chat/profile/{pid}`，扩展 `POST /api/chat/profile` 与 `GET /api/chat/contacts`（上限 200，附带头像/签名/性别/地区/最近活跃）。对外仅暴露 `WH-XXXX` 聊天号。
  - Windows 侧边栏新增 `消息 | 通讯录` 毛玻璃分段栏、好友 `个人资料` 弹窗、底栏本人真实头像及设置页资料/头像编辑。
  - Flutter 主界面升级为浮动毛玻璃三栏导航（`消息 / 通讯录 / 我`），新增 `FriendProfileScreen` 与 `ProfileEditScreen`。
- **灰白朴素功能性图标**：顶栏、设置入口、文件气泡、回到最新及登录页服务器折叠按钮统一改为克制的灰白/银灰单色，仅保留主按钮与未读角标为苹果蓝。
- **验证**：后端 `mvn package` 测试通过并部署；`/oss-img/` 在直连与 `127.0.0.1:7890` 代理及 Edge headless 实机渲染下均验证通过；Flutter `flutter test` **14 通过 / 1 可选跳过**、`flutter analyze` 0 error / 0 warning。

---

## v0.3.5 · 2026-12-29 — Apple HIG / Liquid Glass 旗舰视觉升级

- 参考 `dickwu/apple-design-skill` 重绘 Windows 桌面端（`chat.css`）、共享 WebRTC 通话界面（`call.css`）及 Flutter 全套页面：双层毛玻璃材质、镜面顶边高光、同心圆角、弹性按压反馈、Windows 自动深色模式及减弱动态/降低透明度/高对比度回退。
- 修复 Windows 浅色 `#send` 权重冲突、WebRTC 内联 SVG 尺寸、接听按钮对比度（`#1b8a3f` → `#167c36` `5.29:1` AA）、Flutter 窄屏登录页溢出并补齐聊天底栏 `Tooltip` / `Semantics`。
- 发布为 `0.3.5 (build 8)` 供 `0.3.4 (build 7)` 客户端在线升级体验。

---

## v0.3.4 · 2026-12-29 — Windows 与 Android 界面更新

- 会话列表提供常驻搜索、渐变头像和蓝色未读标记。对话使用蓝灰气泡，群聊中的连续消息共用头像和昵称。
- Windows 输入框自动增高。Android 调整新建会话入口，优化小屏建群和发送失败重试。通话控制保留图标和中文标签。
- Windows 文件版本为 `0.3.4.0`，Android 为 `0.3.4+7`。沿用现有服务端和签名方式，详见 [更新与安装说明](docs/chat-0.3.4.md)。

---

## v0.3.3 · 2026-12-28 — 全端 Slate 单色系 UI 升级 & 首次应用内更新发版

完整说明与验收见 [docs/chat-0.3.3.md](docs/chat-0.3.3.md)。

- **版本号**：统一升至 **`0.3.3`**（Android `0.3.3+6` / Windows `0.3.3.0`），沿用 `v0.3.2` 服务端无需重启；Android 保持相同包名与调试证书支持覆盖升级。
- **Windows 桌面端 UI 全面升级**：全量引入 Slate 11 档色阶、`--bg #f4f5fa` / `--card #fff` / `--line` / `--ink` 结构别名、5 组语义三件套与冷调阴影；登录页切换深色 Slate 渐变 + 同色光晕与单色轨道纸飞机 SVG；主界面保留单一主按钮（`发送` `#0f172a`）；危险按钮统一白底红字红边；在线状态改灰底深字语义圆点；未读徽标与群头像去彩色；消息气泡白卡阴影 + `--slate-100`。
- **共享 WebRTC 通话界面（三端同步）**：`assets/rtc/call.css`（同步至 `ios/Runner/rtc/call.css`）切换深色 Slate 渐变 + 光晕，`#remote` 改 `transparent` 避免遮挡光晕；激活按钮反色 `#f8fafc` / `#0f172a`；接听 / 挂断采用对比度达标的 `#0a7a3c` / `#c42532`。
- **Flutter 端细节补齐**：`theme.dart` 补充 `dialogTheme`、`switchTheme`、`popupMenuTheme`、`listTileTheme`；`settings_screen.dart` 升级为分组白卡 + 版本胶囊标签（消除 2 条异步上下文 info）；`login_screen.dart` 阴影去纯黑；`conversations_screen.dart` / `chat_screen.dart` / `message_bubble.dart` 补齐顶栏细线、附件按钮统一风格、`slate500` 对比度提升与显式图标色。
- **验证**：12 组核心配色全部通过 WCAG **AA / AAA**；WebView2 实拍确认登录页、会话消息页与通话页视觉；Windows `0.3.3.0` 构建与 `node --check` 通过；Flutter `flutter test` **5 通过 / 1 可选跳过**、`flutter analyze` 0 error / 0 warning、Android `0.3.3+6` 签名校验通过。

---

## v0.3.2 · 2026-12-28 — 摄像头/麦克风与音视频全端适配、混合猫咪图标 & 应用内自动更新

完整说明、发版示例与部署验收见 [docs/chat-0.3.2.md](docs/chat-0.3.2.md)。

- **版本号**：统一升至 **`0.3.2`**（Android `0.3.2+5` / Windows `0.3.2.0`），与 `v0.3.0` / `v0.3.1` 客户端完全互通；Android 沿用相同包名与调试证书支持覆盖安装。
- **摄像头、麦克风与音视频全端适配**：
  - 共享 WebRTC 媒体层（`assets/rtc/`，同步至 `ios/Runner/rtc/` 并由 Windows 构建脚本打包）：统一三端桥接；默认开启回声消除/降噪/自动增益并支持首选设备 ID；`OverconstrainedError` 自动回退；摄像头缺失/占用/被拒时自动降级语音通话并提示原因；新增前后摄/多摄像头无缝切换（`replaceTrack`）、扬声器切换、CallKit 静音同步、`autoAccept`、8 秒断线宽限及安全区适配。
  - Windows：`Program.cs` 明确放行本源摄像头/麦克风权限；设置页新增「摄像头与麦克风检测」面板（设备枚举、保存默认设备、实时预览与音量条）。
  - Android：`CallWindow.kt` 接入 `MODE_IN_COMMUNICATION`、音频焦点、扬声器/听筒切换（兼容 API 31+ / 低版本）与退出恢复；拒摄像头但允麦克风时仅放行音频降级语音。
  - iOS：新增 `CallViewController.swift`（`WKURLSchemeHandler` + `wenhecall://localhost/` + iOS 15+ 媒体权限放行 + `iOSCall` 桥接），与 `CallKitManager` 双向同步静音及挂断；`chat_socket.dart` 补齐去电拉起与冷启动来电 `autoAccept`（待 `pc` 就绪再发 `accept`）。
- **Windows `.exe` 混合格式猫咪图标**：`desktop/chat/build.ps1` 升级为 `16–128px` 32bpp DIB BMP（含 Alpha 与 AND 掩码）+ `256px` PNG 混合格式 Win32 ICO，兼容各类资源管理器与任务栏缓存（修复 128px AND 掩码数组越界）。
- **应用内更新推送、校验与下载安装**：
  - 服务端（零新增依赖）：新增 `ChatUpdateService`、`ChatUpdateEvent`、公开 `GET /api/chat/update` 与管理端 `POST /api/chat/admin/release`（校验 `X-Chat-Admin-Token`、HTTPS、SemVer 与 64 位 SHA-256，原子写入 `./data/chat-updates.json`），并通过 WebSocket 实时广播 `update` 事件。
  - Windows：启动/登录自动检查、设置页「检查更新」、实时接收 WS 弹窗及 `force` 强制更新；原生支持 TLS 1.2 + 代理下载、进度条、SHA-256 校验、zip 校验与临时脚本退出覆盖重启。
  - Android / Flutter：新增 `REQUEST_INSTALL_PACKAGES`、`FileProvider`、`MainActivity.kt` `downloadUpdate` 通道与 `UpdateDialog`；iOS 点击跳转外部 `https://` 更新链接。
- **线上部署与验证**：已部署至 `wenheblue.cn`（备份于 `/opt/wenheblue/backups/chat032-20261228114508/`），`OPTIONS / GET /api/chat/update`、`POST /api/chat/admin/release` 无效令牌拦截、`/api/chat/rtc`、首页与 `/ws/chat` 均验收通过；服务端 `mvn package` **27/27**、Flutter `flutter test` **5 通过 / 1 可选跳过**、Windows WebView2 实测加载正常；macOS / Xcode 编译签名与真机音视频/蓝牙路由待后续实测。

---

## v0.3.1 · 2026-12-28 — iOS APNs 消息推送、PushKit/CallKit 来电唤醒 & MySQL 索引修复

完整说明与验收见 [docs/chat-0.3.1.md](docs/chat-0.3.1.md) 和 [docs/ios-apns-callkit.md](docs/ios-apns-callkit.md)。

- **版本号**：统一升至 **`0.3.1`**（Android `0.3.1+4` / Windows `0.3.1.0`），与 `v0.3.0` 客户端完全互通，Android 沿用相同包名与 Debug 证书支持覆盖安装。
- **服务端（零新增 Maven 依赖）**：
  - 新增 `chat_push_device` 表（`(token_kind, device_token)` 唯一，换号自动覆盖归属）。
  - **MySQL 5.7 索引兼容修复**：线上联合唯一索引存在 767 字节限制（`utf8mb4` 下达 1088 字节），已将 `token_kind` 与 `device_token` 改为 `CHARACTER SET ascii COLLATE ascii_general_ci`（索引仅 272 字节）并在生产库建表核验。
  - 新增 `ApnsClient`（JDK 21 HTTP/2 + `SHA256withECDSAinP1363Format` ES256 `.p8` JWT 签名与 50 分钟缓存；支持 `alert` / `voip` 与 Sandbox / Production 网关；自动识别并清理 `410` / `Unregistered` / `BadDeviceToken` / `DeviceTokenNotForTopic`）。
  - 新增 `ChatPushService` 与 `POST` / `DELETE /api/chat/push/devices`；常规通知不带正文，仅标题、发送者提示与总未读角标；严格白名单移出时自动清空推送令牌。
  - `ChatCalls` 扩展 `platform` 识别、无在线 iOS 会话时触发 VoIP 唤醒、忙线保护、上线重放 `invite` 与 `sync` 校正。
  - `blog.chat.apns.enabled` 默认 `false`，已部署至 `wenheblue.cn`（备份于 `/opt/wenheblue/backups/chat-apns-20261228111821/`），填入 Apple `.p8` 参数后即可启用。
- **Windows 与 Flutter / iOS 原生**：
  - Windows `0.3.1` 同步登录页版本角标与诊断提示（`请先升级服务端到 0.3.0 及以上`）。
  - `store.dart` / `api.dart` / `chat_socket.dart` / `conversations_screen.dart` / `settings_screen.dart` 完成令牌同步、冷启动动作缓存补发、点击通知跳转、前台当前会话静默与 iOS 通知开关。
  - 新增 `CallKitManager.swift`、`PushManager.swift`、`Runner.entitlements`，更新 `AppDelegate.swift`、`Info.plist` 与 `project.pbxproj`（在 `didFinishLaunchingWithOptions` 同步注册 `PKPushRegistry`，VoIP 回调内同步调用 `reportNewIncomingCall`）。
- **验证**：服务端 `mvn package` **25/25** 通过，Flutter `flutter test` **4 通过 / 1 可选跳过**、`flutter analyze` 无新增问题；Windows `0.3.1` 与 Android `0.3.1+4` 安装包已重新构建校验；macOS / Xcode 签名与 iPhone 真机推送待后续在 macOS 环境验收。

---

## v0.3.0 · 2026-12-28 — 跨端正式版、品牌升级与线上部署

本次为重大跨端版本更新，新增 Windows x64 桌面端、私密文件传输、1v1 WebRTC 音视频通话与系统级设置治理能力，并完成全端品牌升级与线上部署验收。

### 品牌与视觉升级
- 全端名称统一更名为 **`WenHeChat`**（原「内部聊天」/ `WenheChat`）。
- 全端图标统一替换为猫咪 Logo：
  - **Windows**：新增 `desktop/chat/web/logo.png`（512×512），`build.ps1` 自动生成 7 档圆角 PNG-in-ICO（16 / 24 / 32 / 48 / 64 / 128 / 256 px），并同步替换窗口标题、托盘提示、程序集信息与登录页/侧边栏/空状态 3 处网页 logo。
  - **Android**：移除旧矢量图标 `chat_icon.xml`，生成全套 `mipmap-*` 圆角图标、Android 8+ 自适应图标 `mipmap-anydpi-v26/ic_launcher.xml`（模糊背景 + 羽化前景）和通知大图 `drawable-nodpi/chat_icon.png`；登录页头图与会话列表顶栏接入 `assets/logo.png`；包名保留 `com.wenheblue.chat_app` 以支持覆盖安装。
  - **iOS**：更新 `Info.plist` 显示名与名称为 `WenHeChat`，重新生成 `AppIcon.appiconset` 全部 15 张无透明通道 RGB PNG。
  - **服务端与文档**：更新未开通权限提示文案与文档说明。

### 新功能
- **Windows x64 桌面端（`desktop/chat/`）**：基于 .NET Framework 4.8 + WebView2 封装，使用虚拟来源 `https://chat-desktop.invalid`，支持系统托盘通知、独立 HTTP 代理配置（留空走系统代理）和离线重登补收。
- **私密文件消息**：支持 1 B – 20 MiB 普通文件上传与下载，服务端保存在静态站点之外并以消息 ID 命名，下载时重新校验登录、准入与会话成员身份；支持 `clientMsgId` 幂等重试；Nginx 单独配置 `/api/chat/files`（21 MiB / 120s）。
- **1v1 语音与视频通话**：Android WebView 与 Windows iframe 复用同一套内置 `assets/rtc/` 页面（不接触站点 Token）；服务端 `ChatCalls` 管理单节点信令，支持多设备先接听独占、静音/开关摄像头、掉线与 60 秒超时清理及可选 STUN/TURN 配置。
- **个人与系统设置**：支持修改网站共享昵称（`/api/chat/profile`，历史消息保留原昵称）、HTTP 代理配置、Android 后台定时未读提醒（`UnreadJob`，约每 15 分钟检查，通知不显示正文）与授权白名单管理界面（严格模式下移除成员后推送 `revoked` 并实时断开连接）。

### 问题排查与稳定性修复
- **PC 端无法登录根因定位**：确认线上 `wenheblue.cn` 此前仍运行 0.2.0 后端，对 `Origin: https://chat-desktop.invalid` 的预检、REST 与 WebSocket 请求均返回 `403`（`/api/chat/rtc` 返回 `404`）。
- **Windows 端加固**：
  - `Program.cs` 读取 `proxy.txt` 自动去空白；打开失败时正确移除并释放 `WebView2` 控件。
  - 新增启用 `TLS 1.2` 的只读 `OPTIONS` 预检诊断（`diagnose:`），`chat.js` 在 `fetch` 网络/跨域失败时能明确提示「服务端版本过低或未放行桌面端来源」。
  - 兼容 0.2.0 响应缺省 `access.restricted` 与 `f.reason` 为空，并补全 CSP `img-src 'self'`。
- **Android 端隐患修复**：
  - `UnreadJob.kt` 安全解析代理端口并展示猫咪通知大图。
  - `CallWindow.kt` 对 `dialog.dismiss()` 增加异常保护，防止销毁时窗口已分离崩溃。
  - `chat_socket.dart` 加固来电信令字段类型转换；遇到「登录已失效 / 未开通」时停止 15 秒无限重连并触发退出状态。
  - `api.dart` 下载响应头校验放宽为 `startsWith('application/octet-stream')`，兼容代理附加字符集参数。

### 线上部署与验证
- 远端备份旧 JAR、`env`、`wenheblue.cn.conf` 及 MySQL `wenhe_blog` 至 `/opt/wenheblue/backups/chat030-20261228102907/`。
- 创建 `www-data` 可写的私有附件目录 `/opt/wenheblue/server/data/chat-files`（`750`），部署新版 `blog-server-1.0.0.jar`（SHA-256 `2b904766f9928a7a3c10d49869c8c944e39638b274883230a23ea3affad35a97`）并重启就绪。
- 合并 Nginx `location = /api/chat/files` 段，通过 `nginx -t` 并平滑重载。
- 验收结果：
  - 服务端 `mvn package` **20/20** 测试通过；线上 `OPTIONS /api/auth/login`、`OPTIONS /api/chat/files` 返回 `200` 并放行 `https://chat-desktop.invalid`；`/api/chat/access` 与 `/api/chat/rtc` 返回 `401` JSON 并带 CORS 头；`/ws/chat?ticket=invalid` 返回 `101`；站点首页返回 `200`。
  - Windows：真实 WebView2 验证标题、猫咪 Logo（512px）渲染正常，跨域请求线上 `/api/chat/rtc` 返回 `401` JSON。
  - Android：`flutter test` 3 通过 / 1 可选联调跳过；Release APK 构建成功，`aapt2` 确认 `WenHeChat` 标签、自适应图标与 `assets/logo.png` 已打入，签名 SHA-256 与 0.2.0 一致（待真机连接后执行覆盖安装与跨网通话测试）。

---

## v0.2.0 · 2026-12-21 — 账号互通开放与 UI 体验升级

- **准入策略调整**：默认对所有站点非游客注册用户开放聊天（`blog.chat.require-whitelist: false`），同时保留开关以便内部部署切换为严格白名单模式。
- **Android 体验打磨（`0.2.0+2`）**：
  - 统一采用 Slate 单色系设计规范（中性色层级 + 克制语义色）。
  - 完善会话列表搜索、加载呼吸骨架屏、空状态引导与下拉刷新。
  - 完善聊天页时间戳分组、消息失败重试、乐观发送状态、回到底部浮标与未读角标。
- **向后兼容**：与 `v0.3.0` 服务端保持文字和图片消息互通。

---

## v0.1.0 · 2026-12-21 — 首个可用版本

- **服务端聊天核心模块**：在 Spring Boot 宿主项目中接入 5 张 MySQL 表（`chat_whitelist`、`chat_conversation`、`chat_member`、`chat_message`、`chat_ws_ticket`），实现 `ChatService`、`ChatController` 与 `ChatWebSocketHandler`。
- **实时通道与短时状态**：采用 60 秒一次性票据换取 `/ws/chat` 连接，支持服务端心跳检测与断线清理；可按需切换 Redis 存储票据（未启用时回退数据库）。
- **Android Flutter 客户端**：完成登录页、会话列表、单聊/群聊、联系人搜索选择、文本/图片发送（OSS）、图片全屏缩放预览、历史消息分页与已读回执。
