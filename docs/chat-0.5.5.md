# WenHeChat v0.5.5（Build 22）版本更新说明

- **版本号**：`0.5.5`（Build `22`）
- **发布平台**：Spring Boot 服务端（ECS 私有本地存储 `/var/lib/wenhe-blog/images`）、Windows 桌面端（WebView2）、Android 客户端（Flutter + 原生 Kotlin Camera2）
- **发布状态**：已上线（支持应用内自动检测并更新）

---

## 一、本次核心升级

### 1. 高清图片分层传输体系（按规格文档 v1.0 全量落地）
- **原件与衍生图分离**：
  - `NORMAL`（普通模式，默认）：服务端异步生成缩略图（长边 ≤ 360px）与高清预览（长边 ≤ 2048px），自动按 EXIF Orientation 1–8 旋转摆正、转 sRGB、保留透明 PNG Alpha 通道并彻底剥离 EXIF/GPS 隐私元数据；处理完成后自动删除原始暂存对象，`/original` 返回 `404`。
  - `ORIGINAL`（原图模式）：原字节流直传且绝不经客户端 Canvas 压缩，服务端写入不可变对象 `images/{imageId}/original` 并核验长度与 SHA-256，接收方可按需下载字节级无损原件并在客户端执行真实 SHA-256 完整性校验。
- **按需加载与流量节省**：
  - PC 与 Android 聊天列表仅请求带 `Authorization` 鉴权头的 `/thumbnail`（附精确宽高比占位，避免布局跳动）；点击图片后加载 `/preview`（失败保留缩略图并支持重试）；仅当 `originalAvailable == true` 时展示「查看原图 (大小)」按钮，普通模式绝不显示虚假原图入口。
- **私有存储与实时鉴权**：
  - 生产环境启用 `IMAGE_STORAGE_TYPE=local`，存储于 ECS 私有目录 `/var/lib/wenhe-blog/images`（`0700 www-data:www-data`，零额外 OSS 流量费，不经 Nginx 公开暴露）。
  - 所有查询、读取与短期签名链接均实时复核会话成员/白名单权限；支持 `ETag`/`304`、`Range`/`206`/`416`、魔数白名单 + 解压炸弹拦截、幂等键、并发/速率限制、有界工作池租约恢复及多引用撤回隔离与孤儿 GC。

### 2. 微信风格一体化拍摄（单点拍照，长按 15 秒摄像）
- **PC 桌面端**（[index.html](../desktop/chat/web/index.html)、[chat.css](../desktop/chat/web/chat.css)、[chat.js](../desktop/chat/web/chat.js)）：
  - 移除繁琐的「拍照 / 录视频」模式切换 Tab，统一为单个微信风格快门（带 SVG 绿色环形进度条）：**轻触（< 260ms）立即拍高清照片**，**长按（≥ 260ms）自动开始录制最长 15 秒短视频、松手即止**（同时支持键盘空格短按拍照 / 长按录像，低于 0.8s 自动防误触取消）。
  - 照片预览页新增「原图」开关，直接接入新版高清图片管道发送。
- **Android 移动端**（[CameraCaptureActivity.kt](../flutter/chat_app/android/app/src/main/kotlin/com/wenheblue/chat_app/CameraCaptureActivity.kt)、[MainActivity.kt](../flutter/chat_app/android/app/src/main/kotlin/com/wenheblue/chat_app/MainActivity.kt)、[chat_screen.dart](../flutter/chat_app/lib/screens/chat_screen.dart)）：
  - 点击聊天输入栏拍摄按钮直接进入原生全屏 Camera2 相机页（不再弹出二次选择菜单）：**单点快门即时拍照**（自动修正 EXIF 方向，预览页支持勾选「原图」直发），**长按快门震动反馈并驱动 60fps 微信绿环形进度条录制 15 秒内 MP4 短视频，松手立即循环预览发送**，支持前后摄像头一键翻转。

---

## 二、构建产物与校验信息

| 平台 | 文件名 | 大小 | SHA-256 |
| --- | --- | ---: | --- |
| Windows x64 | `WenHeChat-0.5.5-win-x64.zip` | 716,655 B (~0.68 MB) | `8213eede817918def4f97b99c7c9264e22fbb72b4b4e006d66b5f6c25d484895` |
| Android APK | `WenHeChat-0.5.5-android.apk` | 55,244,040 B (~52.7 MB) | `bb9e3a86f7943f08648dd79b345e60b5701cde72bf9c7ff0db16a26b98514c14` |

---

## 三、验证记录

- **服务端测试**：`mvn clean package` — **49 / 49 通过**（含 `HdImageTransferAcceptanceTest` 覆盖 `AC-01`–`AC-16` 全部 16 项验收标准）。
- **PC 端验证**：`node --check desktop/chat/web/chat.js` 通过；无头 Edge CDP 端到端审计验证列表仅加载 `/thumbnail`、普通模式隐藏原图入口、原图按需加载与 `crypto.subtle` SHA-256 校验、一体化快门 UI，0 控制台报错。
- **Android 端测试**：`flutter test --no-pub` — **28 通过 / 1 跳过 / 0 失败**；`flutter build apk --release --no-pub` 完整编译原生 Kotlin `CameraCaptureActivity` 并打包成功。
- **线上部署验证**：`blog-server.service` 处于 `active`；`/var/lib/wenhe-blog/images` 权限 `0700 www-data:www-data`；MySQL `image_asset`/`image_variant`/`image_reference` 表与 `chat_message.image_asset_id` 就绪；`/api/images/*` 未登录返回 `401`；Windows/Android 安装包下载 `200`/`206 Range` 及 `/api/chat/update` 返回 `v0.5.5` (Build `22`) 正常。
