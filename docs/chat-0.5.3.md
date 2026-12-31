# WenHeChat v0.5.3（Build 20）版本更新说明

- **版本号**：`0.5.3`（Build `20`）
- **发布平台**：Windows 桌面端（WebView2）、Android 客户端（Flutter）、Spring Boot 服务端与 Nginx 图片加速链路
- **发布状态**：已上线（支持应用内自动检测并更新）

---

## 一、本次核心升级与修复

### 1. PC 端自由拖动调节布局占比（类微信 PC）
- 在左侧会话/通讯录栏与右侧主工作区之间新增竖向分隔拖动手柄（`#splitSidebar`），支持在 `220 px – 480 px` 范围内平滑拖动调节宽度。
- 在聊天记录区与底部输入区之间新增横向分隔拖动手柄（`#splitComposer`），支持在 `122 px – 50 vh` 范围内自由调节输入区高度。
- 自动持久化到 `localStorage`（`wenhe_sidebar_w` / `wenhe_composer_h`），重启后保持个人习惯；双击任意分隔线可一键恢复默认占比。

### 2. 图片发送与加载全面提速 + 高清 Retina 大图预览
- **服务端与反代切换阿里云内网 OSS 专线**：
  - 后端 `OssStorageService` 支持 `OSS_INTERNAL_ENDPOINT=https://oss-cn-beijing-internal.aliyuncs.com`，写入对象走阿里云北京 VPC 内网高速通道，对外 URL 与签名保持公网一致。
  - Nginx `/oss-img/avatar/` 与 `/oss-img/chat/` 反代切换为阿里云北京内网 OSS 域名，同时补充 `Access-Control-Allow-Origin: *` 以支持客户端原生复制图片到剪贴板与保存原图。
- **0 ms 乐观秒发 + 智能高画质 WebP 压缩**：
  - PC 端选图或贴图后立即以本地 `blob:` 上屏（并带“发送中…”微动效），同时通过 `localImageCache` 复用本地缓冲避免回显重下。
  - 大于 `260 KB` 的非 GIF 图片在客户端自动压缩为高画质 WebP（长边 ≤ 2200 px，质量 0.90），体积缩小 5–12 倍。
- **聊天页清晰度大幅提升**：
  - PC 端气泡图片最大展示尺寸由 `260 × 280` 升级至 `min(460px, 52vw) × 460px`，使用 OSS 2× Retina WebP 缩略图（`?x-oss-process=image/resize,l_1200,limit_1/format,webp/quality,q_90`），文字截图清晰可读、体积仅约原图 1/30。
  - Android 端 `MessageBubble` 同步放大气泡尺寸（`240 × 320`）并使用 OSS WebP 缩略图（`l_1080`），点击查看仍加载完整无损原图。

### 3. 微信 PC 风格专业看图器（`#viewer.wxViewer`）
- 暗色专业看图窗口，始终加载完整无损原图并显示真实分辨率与画廊序号。
- 支持鼠标滚轮无级缩放（`20% – 800%`）、按住左键拖拽平移、双击/点击 `1:1` 切换 1:1 像素原图与适应窗口、顺时针 90° 旋转（`R`）、键盘 `← / →` 切换本会话前后图片。
- 底部工具栏集成：**缩小 / 放大 / 1:1 / 适应窗口 / 旋转 / 复制图片到剪贴板 / 存为自定义表情包 / 另存为原图**。

### 4. 输入框与聊天记录右键菜单（微信 4.0 交互）
- **WebView2 剪贴板权限放行**：`Program.cs` 为受信任应用来源放行 `CoreWebView2PermissionKind.ClipboardRead`。
- **聊天输入框与所有文本框右键菜单**：支持 **粘贴**（同时支持直接粘贴剪贴板截图弹出预览直发与粘贴纯文本）、**复制**、**剪切**、**全选**、**清空输入**。
- **聊天记录气泡右键菜单**：
  - 文本消息：复制、放大阅读（大字独立弹窗）、搜一搜（一键定位本会话搜索）、引用、转发…、多选、撤回（本人 2 分钟内）、删除（本机视图隐藏）。
  - 图片 / 表情包：复制图片、放大查看、存为表情、另存为…、引用、转发…、多选、撤回、删除。
  - 文件消息：复制文件名、另存为…、引用、多选、撤回、删除。
- **多选操作栏与转发弹窗**：支持多选消息后的逐条转发（支持最近会话与全企业通讯录搜索）、合并复制、批量删除。

### 5. 修复 PC 端自定义表情包上传异常（确认存储于阿里云 OSS）
- **存储说明**：自定义表情包确实全部存储在阿里云 OSS（`myweb-wenhe` Bucket 的 `chat/yyyy/MM/` 路径），数据库 `chat_sticker` 表保存元信息与 `/oss-img/chat/...` 访问 URL。
- **异常根因**：此前 `desktop/chat/web/chat.js` 中 `$('#stickerFile').onchange` 在异步迭代前先执行了 `$('#stickerFile').value = ''`，Chromium/WebView2 会同步清空实时 `FileList`，导致上传列表为空且静默无响应。
- **修复**：先通过 `Array.from($('stickerFile').files || [])` 拷贝文件快照后再清空 input，并完善错误提示与 OSS 缩略图加载兜底。

---

## 二、构建产物与校验信息

| 平台 | 文件名 | 大小 | SHA-256 |
| --- | --- | ---: | --- |
| Windows x64 | `WenHeChat-0.5.3-win-x64.zip` | 703,341 B (~0.67 MB) | `f805bd75c46204e9e9f5634dcf1222eca08edfce2a834cff2ddf1b89149a50a7` |
| Android APK | `WenHeChat-0.5.3-android.apk` | 54,948,604 B (~52.4 MB) | `1b9da548066477e352fbe8c3612eabd2f089100b3c612b6ea93f406bca027559` |

---

## 三、验证记录

- **服务端测试**：`mvn clean package` — 33/33 单元测试通过。
- **PC 端前端**：`node --check chat.js` 通过；无头 Edge CDP 全链路回归通过（0 报错），验证了侧栏/输入区拖拽记忆、高清 460×259 OSS WebP 气泡、专业看图器原图缩放、消息/输入框右键菜单、多选栏以及自定义表情包快照上传。
- **Android 端测试**：`flutter test --no-pub` — 22/22 单元测试与 Widget 测试通过；`flutter build apk --release` 构建成功。
- **线上验证**：阿里云北京内网 OSS 反代与 `Access-Control-Allow-Origin: *` 生效，双端安装包 HTTPS `HEAD` / `Range` 与 `/api/chat/update` 接口校验通过。
