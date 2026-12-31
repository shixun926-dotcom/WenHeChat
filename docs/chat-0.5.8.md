# WenHeChat v0.5.8 (Build 25) 发布说明

## 核心更新

1. **微信风格右上角「+」深色菜单（双端，无收付款）**
   - **Android 端** ([conversations_screen.dart](../flutter/chat_app/lib/screens/conversations_screen.dart))：将原底部弹出「开始新对话」抽屉升级为微信风格右上角「+」深色悬浮气泡菜单（带顶部尖角指示），内置 **发起群聊 / 发起单聊 / 扫一扫 / 管理面板** 四项入口（不含收付款）。
   - **Windows PC 端** ([index.html](../desktop/chat/web/index.html)、[chat.css](../desktop/chat/web/chat.css)、[chat.js](../desktop/chat/web/chat.js))：顶部搜索栏右侧「+」按钮升级为微信风格深色下拉菜单，提供 **发起群聊 / 发起单聊 / 管理面板**（发起单聊采用单选直连，发起群聊默认群名必填模式）。

2. **新增原生「扫一扫」功能（Android 端，为后续扫码登录铺垫）**
   - [QrScanActivity.kt](../flutter/chat_app/android/app/src/main/kotlin/com/wenheblue/chat_app/QrScanActivity.kt) & [MainActivity.kt](../flutter/chat_app/android/app/src/main/kotlin/com/wenheblue/chat_app/MainActivity.kt)：内置基于 Camera2 + 官方离线 `zxing-core-3.5.3.jar`（纯 Java 零 GMS 依赖，兼容华为/荣耀/小米等机型）的全屏扫码界面，支持实时扫描框绿色动画扫描线、手电筒开关与相册图片识别二维码。
   - [qr_payload.dart](../flutter/chat_app/lib/utils/qr_payload.dart)：统一路由协议解析，完整预留桌面端/网页端扫码登录协议（`wenhechat://login?token=...` 与 `https://*.wenheblue.cn/*qr-login*`），并支持识别群二维码（`wenhechat://group/<id>`）、用户聊天号（`WH-XXXXXXXX` / `wenhechat://user/<pid>`）、网页链接及纯文本。

3. **彻底修复图片查看器拖动乱移问题，改为双指缩放 + 左右滑动切图（双端）**
   - **Android 端** ([image_preview_screen.dart](../flutter/chat_app/lib/screens/image_preview_screen.dart)、[chat_screen.dart](../flutter/chat_app/lib/screens/chat_screen.dart)、[message_bubble.dart](../flutter/chat_app/lib/widgets/message_bubble.dart))：基于 `PageView.builder` 重构会话图库预览；在 `1.0x` 默认适配窗口状态锁定单指平移（`panEnabled: false`、`boundaryMargin: EdgeInsets.zero`），单指左右滑动流畅切换会话中的上一张/下一张图片；双指捏合或双击（`2.8x`）放大后仅在图片边界内平移查看细节，并自动锁定翻页。
   - **Windows PC 端** ([chat.js](../desktop/chat/web/chat.js)、[chat.css](../desktop/chat/web/chat.css))：`100%` 适配窗口时禁止拖动导致图片乱移，左右拖拽直接切换上一张/下一张图片；滚轮、双击或触控屏双指捏合放大（`> 102%`）后允许在严格计算的图片边界内平移查看细节。

4. **管理员操作面板独立化（双端）**
   - **Windows PC 端** ([index.html](../desktop/chat/web/index.html)、[chat.css](../desktop/chat/web/chat.css)、[chat.js](../desktop/chat/web/chat.js))：移除原藏在「设置」中的弹窗模式，左侧主导航栏新增独立盾牌图标入口，点击后右侧整屏切换为宽敞的独立「企业管理面板」（含分组数 / 员工数 / 白名单数统计卡片、一键刷新与锁定退出清除内存令牌按钮，以及通讯录分组 / 员工管理 / 白名单准入三栏工作台）。
   - **Android 端** ([conversations_screen.dart](../flutter/chat_app/lib/screens/conversations_screen.dart)、[admin_screen.dart](../flutter/chat_app/lib/screens/admin_screen.dart))：在「我」页面中将「管理面板」与「扫一扫」独立卡片置于「设置」之前，并同步出现在右上角「+」菜单中；管理面板顶部新增分组/员工/白名单数量概览及刷新/锁定按钮。

## 自动化测试与验收

- **Flutter 自动化测试**：`flutter test --no-pub` 全部通过（**33 passed / 1 skipped / 0 failed**），覆盖微信「+」菜单项与无收付款校验、`QrScanPayload` 多协议解析单元测试、图片查看器 `1.0x` 锁平移 + `PageView` 左右滑动切图测试。
- **Windows 前端校验**：`node --check desktop/chat/web/chat.js` 通过。

## 发布产物与校验值

| 平台 | 文件名 | 大小（字节） | SHA-256 |
| --- | --- | ---: | --- |
| Android | `WenHeChat-0.5.8-android.apk` | `55769032` | `fdad885e77676fdde704fb16dfb0755eb6753254d7681394e4029da00d3ff17e` |
| Windows (x64) | `WenHeChat-0.5.8-win-x64.zip` | `722434` | `51d78080b9890ec14fc7d8cb88c6b6925ee507a18e9e5d47af0d521749edf4c4` |
