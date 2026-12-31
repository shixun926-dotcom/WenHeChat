# WenHeChat v0.5.9 (Build 26) 发布说明

## 核心更新

1. **移除发送栏右下角独立「原图」勾选项，升级为微信风格发图预览与内置图片/文件编辑器（双端）**
   - **Android 端** ([image_send_editor_screen.dart](../flutter/chat_app/lib/screens/image_send_editor_screen.dart)、[chat_screen.dart](../flutter/chat_app/lib/screens/chat_screen.dart))：选择图片后进入微信风格全屏深色发送预览页，底部依次提供 **「编辑」｜「○ 原图 (大小)」｜绿色「发送」**；点击「编辑」即可进行 **画笔涂鸦（6 色）/ 马赛克打码 / 文字标注 / 90° 旋转 / 裁剪（含还原、1:1、4:3、16:9）/ 撤销** 并以高清分辨率导出，未编辑且勾选「原图」则严格直传原始字节。
   - **Windows PC 端** ([index.html](../desktop/chat/web/index.html)、[chat.css](../desktop/chat/web/chat.css)、[chat.js](../desktop/chat/web/chat.js))：彻底移除群聊/单聊输入栏右下角独立的「原图」勾选框；无论是通过相册选择、Ctrl+V 贴图还是拖拽图片，均弹出微信风格深色预览与 HTML5 Canvas 编辑器（支持画笔 / 马赛克 / 文字 / 旋转 / 框选裁剪 / 撤销 / 多图切换 / 按需勾选「原图」）。
   - **发送文件前编辑功能（双端）**：选择或拖拽普通文件时，支持发送前修改文件名（校验合法性），对常见文本/代码/配置/Markdown/JSON/CSV 等 UTF-8 文件还支持直接在线编辑文件内容后再发送。

2. **重构聊天底栏为微信风格并新增「语音消息」全链路互通（后端 + Android + Windows PC）**
   - **Android 端微信风格输入底栏与「+」展开面板** ([chat_screen.dart](../flutter/chat_app/lib/screens/chat_screen.dart))：左侧为「语音 / 键盘」圆形切换键（切至语音模式后中央变为「按住 说话」按压条，支持实时音量条 HUD 与手指上滑取消发送，最长 60 秒）；右侧保留「表情」与「+」按钮（有文字时「+」自动切换为绿色「发送」按钮）；点击「+」展开微信风格四列圆角功能面板（相册 / 拍摄 / 文件 / 单聊语音通话 / 视频通话）。
   - **Windows PC 端微信风格精简输入栏** ([index.html](../desktop/chat/web/index.html)、[chat.js](../desktop/chat/web/chat.js))：输入工具栏收敛为 **语音输入 / 表情 /「+」更多功能**（点击「+」展开相册 / 拍摄 / 文件），支持点击麦克风直接录制并发送语音（带实时频谱动效与 1 分钟倒计时）。
   - **后端与双端语音互通** ([OssStorageService.java](../server/src/main/java/cn/wenheblue/blog/service/OssStorageService.java)、[ChatService.java](../server/src/main/java/cn/wenheblue/blog/chat/ChatService.java)、[ChatController.java](../server/src/main/java/cn/wenheblue/blog/controller/ChatController.java)、[VoiceAudioHelper.kt](../flutter/chat_app/android/app/src/main/kotlin/com/wenheblue/chat_app/VoiceAudioHelper.kt)、[message_bubble.dart](../flutter/chat_app/lib/widgets/message_bubble.dart))：后端新增 `POST /api/chat/voice`（魔数校验 M4A/WebM/OGG/MP3/WAV/AMR，10 MB 上限）及 `kind=voice` 消息类型；Android 原生录制通用 AAC/M4A 并代理友好磁盘缓存播放；双端均渲染微信风格动态三段声波语音气泡（按时长自适应宽度，点击播放/暂停）。

## 自动化测试与验收

- **Spring Boot 后端测试**：`mvn test -Dtest=OssImageDetectionAndCorsTest,ChatIntegrationTest` **12/12 通过**（含 5 种音频格式魔数识别与伪造拦截校验），生产 JAR 已部署上线。
- **Flutter 自动化测试**：`flutter test --no-pub` 全部通过（**34 passed / 1 skipped / 0 failed**），含微信风格输入栏语音切换与「+」功能面板展开测试、语音气泡测试及 `ImageSendEditorScreen` 编辑/原图/发送测试。
- **Windows 前端校验**：`node --check desktop/chat/web/chat.js` 通过。

## 发布产物与校验值

| 平台 | 文件名 | 大小（字节） | SHA-256 |
| --- | --- | ---: | --- |
| Android | `WenHeChat-0.5.9-android.apk` | `56130236` | `cbb133b83a0f46f080875c9c65b2a14d4d850160d8cd0ef31c940cf3bf3031c2` |
| Windows (x64) | `WenHeChat-0.5.9-win-x64.zip` | `731170` | `4db7c169c362dc0558cd2fcd8f56996202aa2f78ecbf12746a8d7208b912b62f` |
