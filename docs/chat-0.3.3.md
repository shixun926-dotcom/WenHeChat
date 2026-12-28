# WenHeChat 0.3.3 更新说明

本版聚焦**全端 Slate 单色系 UI 升级**（参照《前端视觉格调设计规范（Slate 单色系 v1.0）》），并作为首个通过线上 `/api/chat/admin/release` 推送给 `v0.3.2+` 客户端的应用内更新版本发布。

---

## 一、核心变更

### 1. Windows 桌面端（全量切换 Slate 单色系）

- **`desktop/chat/web/chat.css`**：完整引入 Slate 11 档色阶（`--slate-50` ~ `--slate-950`）、结构别名（`--bg #f4f5fa`、`--card #ffffff`、`--line #e6e8ef`、`--line-2 #f0f2f7`、`--ink #171a21`、`--ink-2 #4f5563`）、5 组语义色三件套、`--primary #0f172a` 与冷调阴影（`rgba(20,24,40,α)`，禁用纯黑阴影）。
- **登录页**：将原青色渐变替换为 `#0f172a → #1e293b → #0b1220` 与同色系 Slate 径向光晕；纸飞机轨道 SVG 重绘为白 + Slate 灰阶。
- **按钮层级**：主界面保留单一主按钮（`发送` 为 `#0f172a` 实底，侧栏 `＋` 降为中性 `--slate-100`）；`退出登录` 与白名单「移除」统一为危险样式（白底 + `#b32430` 字 + `#f3d5d8` 边）。
- **表单与状态**：输入/选择框统一 `--slate-500` 聚焦边 + `4px rgba(100,116,139,.14)` 焦点环；在线状态采用「`--slate-100` 底 + `--slate-700` 字 + `7px` 语义圆点」；未读徽标与群头像去除彩色（单聊圆形、群聊圆角方形，与移动端 `AppAvatar` 一致）；弹窗遮罩改为 `rgba(15,23,42,.45)`。
- **消息气泡**：对方白卡 + `--sh-1` 阴影分层，我方 `--slate-100` + `--slate-200` 细边与微弱阴影；「回到最新消息」浮标采用 `--slate-900` 反色。

### 2. 共享 WebRTC 通话界面（Android / iOS / Windows 同步）

- **`assets/rtc/call.css`**（字节级同步至 `ios/Runner/rtc/call.css`）：切换为深色 Slate 渐变 + 同色系径向光晕，`#remote` 改 `transparent` 以免遮挡背景光晕。
- 控制按钮采用 Slate 深色毛玻璃；激活态反色为 `#f8fafc` 底 + `#0f172a` 字（`17.06:1` AAA）；`接听` / `挂断` 使用对比度达标的语义深值底（`#0a7a3c` `5.44:1` AA / `#c42532` `5.74:1` AA），提示文字 `#fbbf24`（`10.69:1` AAA）。

### 3. Flutter 端（补齐规范细节）

- **`theme.dart`**：补充 `dialogTheme`、`switchTheme`、`popupMenuTheme` 与 `listTileTheme`，避免原生组件泄漏默认紫/蓝。
- **`settings_screen.dart`**：重组为浮于 `AppColors.bg` 的分组白卡（账号与资料 / 通知与版本 / 连接与代理 / 授权管理），新增 `v0.3.3` 中性胶囊标签，危险确认按钮改为白底红字红边，同时消除 2 条异步上下文 `info` 提示。
- **`login_screen.dart`**：Logo 阴影纯黑 `Color(0x33000000)` 替换为冷调 `AppColors.shadowColor3`。
- **`conversations_screen.dart` / `chat_screen.dart` / `message_bubble.dart`**：顶栏补充 `line2` 细分隔线，附件按钮视觉与图片按钮对齐，`'已显示全部消息'` 提至 `slate500` 保证可读对比度，文件气泡图标与发送指示统一显式中性色。

### 4. 版本与兼容性

- 客户端版本统一升至 **`0.3.3`**（Windows `0.3.3.0` / Android `0.3.3+6`），服务端保持 `0.3.2` 接口兼容无需重启；Android 沿用相同包名与调试证书支持覆盖升级。

---

## 二、验证结果

- **WCAG 对比度核验**：12 组核心配色全部 **AA / AAA 达标**（主按钮 `17.85:1`、正文 `17.41:1`、次级文字 `6.86:1`、`slate-500` `4.76:1`、危险按钮 `6.54:1`、徽标 `16.30:1`、通话接听 `5.44:1`、挂断 `5.74:1`、激活态 `17.06:1`、提示 `#fbbf24` `10.69:1`）。
- **WebView2 实拍截图**：已确认登录页、会话/消息页与 WebRTC 通话页渲染清晰无错位。
- **构建与测试**：
  - Windows：`FileVersion=0.3.3.0`、`node --check` 通过。
  - Android：`flutter analyze --no-pub` 0 error / 0 warning（仅 14 条既有 `material.dart` 弃用 info）；`flutter test --no-pub` **5 通过 / 1 可选跳过**；`aapt2` 与 `apksigner` 校验通过。
- **iOS 静态同步**：`ios/Runner/rtc/call.css` 与 Android 字节级一致（macOS / Xcode 编译签名与真机验收仍需在 macOS 环境进行）。
