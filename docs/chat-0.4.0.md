# WenHeChat v0.4.0 更新与部署说明

本次更新为跨端功能与视觉大版本升级（涵盖 `v0.3.5` Apple HIG / Liquid Glass 重绘与 `v0.4.0` 通讯录、资料系统及图片显示根因修复），适用于 **Windows x64**、**Android**、**iOS（源码同步）** 与 **Spring Boot 服务端**。

`0.3.2` 及以上客户端可在应用内直接检测到 `v0.4.0 (build 9)` 并下载更新（线上直链托管于 `wenheblue.cn`，无需代理）。

---

## 一、核心升级内容

### 1. 图片与头像无法显示彻底修复（服务端 + 双端）

- **根因定位**：
  1. 阿里云 OSS 默认域名（`*.oss-cn-beijing.aliyuncs.com`）强制返回 `Content-Disposition: attachment` 与 `x-oss-force-download: true`（`x-oss-ec: 0048-00000104`），导致 Edge / WebView2 拒绝在 `<img>` 中内联渲染。
  2. 本地 HTTP 代理（如 `127.0.0.1:7890`）访问 OSS 默认域名触发 SSL/TLS 握手失败，而同源 `https://wenheblue.cn` 在直连与代理下均正常。
  3. 原始头像体积约 `721 KB`，且联系人接口缺失 `avatarUrl`、历史消息返回过期快照、桌面端刷新列表时反复销毁重建 `<img>`、Flutter 端缺少 `cacheWidth` / `gaplessPlayback`。
- **修复措施**：
  - Nginx 新增受限 `GET/HEAD` 前缀反代 `/oss-img/avatar/` 与 `/oss-img/chat/`，剥离强制下载头，改为 `Content-Disposition: inline`、`X-Content-Type-Options: nosniff` 与一年不可变缓存。
  - 后端 `OssStorageService`、`ChatService`、`AuthController` 将本站 OSS 头像与聊天图片统一改写为 `https://wenheblue.cn/oss-img/...`；列表/气泡自动请求 256px 缩略图（实测由 `721,127` B 降至 **`10,926` B**，缩小约 **66 倍**），个人资料大图与聊天图片保留清晰原图；`isManagedChatImageUrl()` 兼容新旧两种前缀，无需迁移历史数据。
  - 历史消息 `listMessages` 批量查库刷新为发送者最新 `avatarUrl`（保留历史昵称）。
  - Windows 端 `renderRooms()` 按会话 ID 原位复用 DOM 节点并加入预加载/缓存；上传头像时 Canvas 自动压缩至 512px JPEG。
  - Flutter 端 `AppAvatar` 补齐 `cacheWidth` / `cacheHeight`、`gaplessPlayback: true` 与 `precacheAll()` 预热；相册选头像自动限制至 512px。

### 2. Apple HIG / Liquid Glass 旗舰视觉 & 灰白朴素图标（含 v0.3.5 演进）

- 参考 `dickwu/apple-design-skill` 的双层材质模型：毛玻璃功能栏悬浮于分组不透明内容之上，配合镜面顶边高光、同心圆角、弹性按压反馈与减弱动态/降低透明度/高对比度无障碍回退。
- Windows 端支持 `prefers-color-scheme: dark` 自动深色模式；共享 WebRTC 通话界面（`call.css`）重做为 FaceTime 风格浮动毛玻璃控制坞（接听 `#167c36` `5.29:1` AA、挂断 `#de332a` `4.55:1` AA）。
- 顶栏操作图标、设置齿轮/入口底座、文件图标、回到最新箭头、登录页服务器折叠按钮等全部改为克制的**灰白色/银灰单色**，仅保留主按钮与未读角标为苹果蓝以保持层级清晰。

### 3. 微信式通讯录、好友资料页与丰富个人资料

- **服务端（向后兼容旧版客户端）**：
  - `game_user` 新增可空列：`bio VARCHAR(160)`（个性签名）、`gender VARCHAR(16)`（性别）、`region VARCHAR(64)`（地区）；WebSocket 握手时同步更新 `last_seen_at`。
  - 新增 `GET /api/chat/profile`（本人）与 `GET /api/chat/profile/{pid}`（好友），扩展 `POST /api/chat/profile`（兼容旧版仅传 `nickname`）；对外仅返回 `WH-XXXX` 聊天号，不暴露他人手机号/邮箱。
  - `GET /api/chat/contacts` 返回 `avatarUrl`、`bio`、`gender`、`region`、`lastSeenAt`，上限提升至 200 并按昵称排序。
- **Windows 桌面端**：
  - 侧边栏新增毛玻璃分段切换 **`消息 | 通讯录`**，支持按昵称/签名/地区搜索、`新建群聊` 与 `A–Z / #` 分组。
  - 新增好友 **`个人资料`** 毛玻璃弹窗（可从通讯录、单聊顶栏、群消息头像进入），支持查看大图、复制聊天号、`发消息` 与语音/视频通话。
  - 底栏个人卡展示本人真实头像；设置弹窗支持头像上传（512px 压缩）、聊天号复制、签名、性别与地区编辑。
- **Flutter Android / iOS 客户端**：
  - 主界面升级为浮动毛玻璃三栏导航：**`消息`**（带未读角标）/ **`通讯录`** / **`我`**。
  - 新增 `FriendProfileScreen` 与 `ProfileEditScreen`，本地 `AuthStore` 持久化头像与资料元数据实现冷启动秒显。
  - 修复窄屏登录页服务器行 28px 溢出，为聊天底栏附件/图片/发送按钮补齐 `Tooltip` 与 `Semantics`。

---

## 二、安装包与校验值

| 产物 | 大小 | SHA-256 |
| --- | --- | --- |
| `WenHeChat-0.4.0-win-x64.zip`（`0.4.0.0`） | `667,396` B | `8b70e06ae35940dd5301cc8be45a462a7ddf451e6f0f29ed4f0808275e23cf94` |
| `WenHeChat-0.4.0-android.apk`（`0.4.0+9`） | `53,750,308` B | `701fc132772a96f103b31d7daa41667f45885a2e3a6ccd24d5048ae3b1bf4b05` |
| `blog-server-1.0.0.jar`（线上后端） | `61,436,984` B | `127cf72d3e8c31b3937aa894b9a34fe62f42c420df107d14404914abca97b483` |

- Windows 直链：`https://wenheblue.cn/downloads/chat/0.4.0/WenHeChat-0.4.0-win-x64.zip`
- Android 直链：`https://wenheblue.cn/downloads/chat/0.4.0/WenHeChat-0.4.0-android.apk`
- Android 包名与调试签名沿用 `0.2.0`–`0.3.5`（支持直接覆盖升级）。

---

## 三、Nginx 反代参考配置

```nginx
location ^~ /oss-img/avatar/ {
    limit_except GET HEAD { deny all; }
    proxy_pass https://myweb-wenhe.oss-cn-beijing.aliyuncs.com/avatar/;
    proxy_set_header Host myweb-wenhe.oss-cn-beijing.aliyuncs.com;
    proxy_ssl_server_name on;
    proxy_hide_header Content-Disposition;
    proxy_hide_header x-oss-force-download;
    proxy_hide_header x-oss-ec;
    add_header Content-Disposition "inline" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header Cache-Control "public, max-age=31536000, immutable" always;
    proxy_read_timeout 15s;
    access_log off;
}

location ^~ /oss-img/chat/ {
    limit_except GET HEAD { deny all; }
    proxy_pass https://myweb-wenhe.oss-cn-beijing.aliyuncs.com/chat/;
    proxy_set_header Host myweb-wenhe.oss-cn-beijing.aliyuncs.com;
    proxy_ssl_server_name on;
    proxy_hide_header Content-Disposition;
    proxy_hide_header x-oss-force-download;
    proxy_hide_header x-oss-ec;
    add_header Content-Disposition "inline" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header Cache-Control "public, max-age=31536000, immutable" always;
    proxy_read_timeout 15s;
    access_log off;
}
```

---

## 四、验证与限制

- **后端**：`mvn -q package` 全量测试通过；线上 `wenhe_blog.game_user` 已幂等新增 `bio`/`gender`/`region`；`blog-server.service` 正常就绪。
- **图片反代**：直连及经 `127.0.0.1:7890` 代理访问 `/oss-img/avatar/`（`10,926` B 缩略图）与 `/oss-img/chat/`（`45,581` B 聊天图片）均返回 `HTTP/1.1 200 OK` 与 `Content-Disposition: inline`；Edge headless 真实渲染测试原图与缩略图均通过。
- **Windows**：`node --check chat.js` 通过，`build.ps1` 构建成功；Edge headless 检视浅色通讯录、浅色好友资料卡与深色主界面正常。
- **Flutter**：`flutter analyze --no-pub` 0 error / 0 warning（19 条 Flutter 3.47+ 既有弃用 `info`）；`flutter test --no-pub` **14 passed, 1 skipped, 0 failed**。
- **线上更新源**：`windows/android` `0.3.5 (8)` → `hasUpdate: true`（指向 `0.4.0 / 9`），`0.4.0 (9)` → `hasUpdate: false`；`GET /api/chat/profile` 未登录返回 `401`；双端下载 `HEAD` 均返回 `HTTP/1.1 200 OK` 与精确字节数。
- **环境限制**：当前在 Windows 环境构建验证，iOS macOS/Xcode 签名与真机触感/帧率/推送仍待后续在 macOS 及真机验收。
