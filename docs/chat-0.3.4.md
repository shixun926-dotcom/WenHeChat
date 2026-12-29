# WenHeChat 0.3.4

本次更新适用于 Windows x64 和 Android，沿用现有网站账号和聊天记录。0.3.2 及以上版本可在设置中检查更新，也可以从 [GitHub Releases](https://github.com/shixun926-dotcom/WenHeChat/releases/tag/v0.3.4) 下载安装包。

## 界面变化

- 消息列表顶部可以搜索会话、成员或最近消息。未读数采用蓝色标记，缺少头像时用昵称首字或群聊图标代替。
- 自己发出的消息显示为蓝色，对方的消息显示为浅灰色。群聊中连续发言共用一组头像和昵称。
- Windows 输入框随文字增高。按 Enter 发送，Shift + Enter 换行。个人设置移到侧栏底部。
- Android 新建会话入口移到右上角。小屏幕上弹出键盘后仍能滚动选择群成员。发送失败的消息可点击重试。
- 语音和视频通话按钮同时显示图标和文字，横屏和竖屏都能使用。

## 安装和校验

| 安装包 | 说明 |
| --- | --- |
| `WenHeChat-0.3.4-win-x64.zip` | Windows 64 位便携包，文件版本 0.3.4.0。请完整解压后运行 WenHeChat.exe，需要 WebView2。EXE 未做发布者签名。 |
| `WenHeChat-0.3.4-android.apk` | Android 0.3.4+7，支持 ARM64、ARMv7、x86_64。沿用 0.3.3 的包名和调试证书，可覆盖安装。 |

下载时可使用同一发布页的 `SHA256SUMS-clients.txt` 校验文件。此次更新为可选更新，不包含服务端或 iOS 安装包。
