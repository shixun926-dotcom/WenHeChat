# WenHeChat v0.5.7 (Build 24) 发布说明

## 核心更新

1. **Android 端图片查看器重构（参考微信）**
   - [image_preview_screen.dart](../flutter/chat_app/lib/screens/image_preview_screen.dart)：修复旧版顶部 `×` 与 `100%` 胶囊在 `Stack` 中缺少 `Positioned` 约束导致悬浮在屏幕正中央遮挡画面的布局缺陷。
   - 切换为微信风格纯黑 `#000000` 沉浸全屏背景 + 白色状态栏图标，完整等比展示整张图片（绝不裁切），支持双指缩放、双击缩放、轻触即退、下滑手势缩放关闭；仅在左下角保留原图模式「查看原图 (大小)」入口，右下角改为微信风格圆形半透明工具按钮（旋转 90° / 下载保存 / 关闭）。

2. **PC 端图片查看器重构（参考微信 PC）**
   - [chat.css](../desktop/chat/web/chat.css) & [index.html](../desktop/chat/web/index.html) & [chat.js](../desktop/chat/web/chat.js)：根治旧版 CSS Grid 隐式行高导致竖图（如 `932×2048`）被严重放大裁切的 Bug，改为绝对定位弹性舞台 `object-fit: contain` 完整等比展示任意长图/宽图，并在顺时针旋转 90°/270° 时自动计算适配缩放。
   - 整体改为微信 PC 风格清爽浅灰窗口（`#EAECEF`），新增顶部「最大化/还原」按钮与底部经典居中图标工具栏（上一张 / 下一张 / 缩小 / 放大 / `1:1` / 适应窗口 / 旋转 / 查看原图 / 复制 / 另存为）。

3. **彻底修复短视频打开黑屏一直转圈异常（Android + Windows PC）**
   - [VideoPlayerActivity.kt](../flutter/chat_app/android/app/src/main/kotlin/com/wenheblue/chat_app/VideoPlayerActivity.kt) & [MainActivity.kt](../flutter/chat_app/android/app/src/main/kotlin/com/wenheblue/chat_app/MainActivity.kt)：抛弃易在代理/HTTPS 环境下无限转圈的原生 `VideoView` 流式直连，改为通过 `HttpURLConnection`（完整支持应用代理与本地磁盘缓存）先下载视频至本地缓存目录（带微信风格圆形下载进度环与失败一键重试），再由硬件加速 `TextureView + MediaPlayer` 播放，并根据旋转元数据精准等比适配竖屏/横屏画面；提供播放/暂停、进度条拖拽与静音控制；重复打开本地缓存视频秒开。
   - [chat.css](../desktop/chat/web/chat.css) & [chat.js](../desktop/chat/web/chat.js)：同步修复 PC 端视频播放弹窗舞台容器高度约束与加载容错。

4. **群聊默认头像升级为微信风格 1~9 人九宫格成员头像拼图（双端）**
   - [app_avatar.dart](../flutter/chat_app/lib/widgets/app_avatar.dart) & [chat.js](../desktop/chat/web/chat.js) & [chat.css](../desktop/chat/web/chat.css)：完全对齐微信 1~9 人群头像排版（`1:[1]`、`2:[2]`、`3:[1,2]`、`4:[2,2]`、`5:[2,3]`、`6:[3,3]`、`7:[1,3,3]`、`8:[2,3,3]`、`9:[3,3,3]`，浅灰圆角方底 `#DDDFE2` + 居中排列成员头像/渐变首字兜底），全面覆盖会话列表、通讯录群聊、聊天顶栏、搜索结果、群二维码与转发弹窗。

## 自动化测试与验收

- **Flutter 自动化测试**：`flutter test --no-pub` 全部通过（**32 passed / 1 skipped / 0 failed**），含新增微信风格图片查看器底栏与旋转测试、微信 1~9 人群头像拼图布局测试。
- **Windows 前端**：`node --check desktop/chat/web/chat.js` 通过。

## 发布产物与校验值

| 平台 | 文件名 | 大小（字节） | SHA-256 |
| --- | --- | ---: | --- |
| Android | `WenHeChat-0.5.7-android.apk` | `55440828` | `a002971ef4e30e22f79520ffa7ea43331e797b98240b240e34ef568e4efef8b6` |
| Windows (x64) | `WenHeChat-0.5.7-win-x64.zip` | `729160` | `9898bed2600c4da34eaf8e78a474442aa94ecf15a78e6a328a747c84874cfcac` |
