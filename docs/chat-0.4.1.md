# WenHeChat v0.4.1 更新与部署说明

本版本聚焦三项核心体验与故障修复：**应用内注册/重置密码**、**微信式极简个人页面重构**，以及**双端图片与头像上传根因修复**。适用于 **Windows x64**、**Android**、**iOS（源码同步）** 与 **Spring Boot 服务端**。

`0.3.2` 及以上客户端可在应用内直接检测到 `v0.4.1 (build 10)` 并下载更新（线上直链托管于 `wenheblue.cn`）。

---

## 一、核心更新内容

### 1. 软件内置注册与重置密码（Windows + Flutter）
- 登录界面新增 **`登录 | 注册`** 分段切换与 **`忘记密码`** 入口，直接复用站点账号体系（手机号 / 邮箱）。
- 完整支持服务端 `GET /api/auth/captcha` 滑动验证（响应式坐标映射，全屏宽均可准确对齐）、`POST /api/auth/send-code` 60 秒倒计时验证码、`POST /api/auth/register` 注册并自动登录，以及 `POST /api/auth/reset-password` 密码重置。
- 注册失败时自动重置并刷新一次性滑动验证票据，避免重试卡死。

### 2. 微信式极简个人页面与设置分离（Windows + Flutter）
- 参考微信「我」与「个人信息」交互，移除大段解释性文字与重复入口。
- **「我」页 / 侧栏个人卡**：仅保留头像、名字、聊天号（及已设置的签名），点击直接进入 **「个人信息」**。
- **「个人信息」页**：统一为简洁分组行（`头像`、`名字`、`聊天号`、`性别`、`地区`、`个性签名`），每项点击即改即存，告别复杂表单与额外保存按钮。
- **「设置」页**：聚焦消息通知、检查更新、服务器/代理与管理员白名单，移除重复的资料表单与冗长说明。

### 3. 图片与头像上传根因彻底修复（服务端 + 双端）
- **根因 1（Windows 桌面端 CORS 拒绝）**：`WebConfig.java` 此前仅对 `/api/chat/**`、`/api/auth/login`、`/api/auth/logout` 放行 `https://chat-desktop.invalid`，未包含 `/api/auth/avatar`（及注册相关接口），导致桌面端上传头像触发 `403 Invalid CORS request`。现统一放行 `/api/auth/**`。
- **根因 2（Flutter 上传 MIME 丢失）**：`ApiClient.uploadAvatar` 与 `uploadImage` 使用 `http.MultipartFile.fromPath` 未指定 `contentType`，默认发送 `application/octet-stream`，被后端 `OssStorageService` 拒收。现改为按文件头魔数识别真实图片类型并携带标准 `image/*` `MediaType` 上传。
- **根因 3（后端校验加固与超长上传超时）**：`OssStorageService` 改为通过文件头魔数识别真实 JPEG / PNG / GIF / WebP 格式并记录异常日志；Nginx `/api/` 读超时提升至 `60s` 并显式配置 `client_max_body_size 10m`。

---

## 二、安装包与校验值

| 产物 | 大小 | SHA-256 |
| --- | --- | --- |
| `WenHeChat-0.4.1-win-x64.zip`（`0.4.1.0`） | `661,738` B | `b74fc1c5c03eafb0fa38db43d0207b223f52e767e2c704373f59f767cf9013dc` |
| `WenHeChat-0.4.1-android.apk`（`0.4.1+10`） | `53,914,160` B | `928778b7583f0194bc812fa53e6e302514f61f3ad67950eb094e1493dde55d37` |
| `blog-server-1.0.0.jar`（线上后端） | `61,438,588` B | `05dc348506e21b7e92d011f75e21e4265bee5c1d4cf1fc7637b539ef3c3b8791` |

- Windows 直链：`https://wenheblue.cn/downloads/chat/0.4.1/WenHeChat-0.4.1-win-x64.zip`
- Android 直链：`https://wenheblue.cn/downloads/chat/0.4.1/WenHeChat-0.4.1-android.apk`
