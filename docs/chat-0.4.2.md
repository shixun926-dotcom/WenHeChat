# WenHeChat v0.4.2 更新与部署说明

本版本重点修复三项用户反馈的核心体验问题：**更新下载切后台失败与授完安装权限需重下**、**离开应用后收不到消息提醒**，以及**聊天消息上滑穿过输入框**。适用于 **Windows x64**、**Android**、**iOS（源码同步）**，复用 `v0.4.1` 服务端无需重启后端。

`0.3.2` 及以上客户端可在应用内直接检测到 `v0.4.2 (build 11)` 并下载更新（线上直链托管于 `wenheblue.cn`）。

---

## 一、核心修复内容

### 1. 应用内更新：前台下载保活 + 断点续传 + 已校验包本地复用
- **切出应用不再中断**：Android 新增 `UpdateDownloadService`（`foregroundServiceType="dataSync"` + 通知栏下载进度条），切至其他软件或锁屏时系统不再冻结网络套接字；下载写入 `.part` 临时文件并支持 HTTP `Range` 断点续传与最多 4 次自动重试。
- **授完安装权限无需重下**：下载并通过 SHA-256 校验后的 APK 持久化保留在 `cache/updates/`，不再在重试时被删除。若缺少「安装未知应用」权限，前往系统设置开启并返回后，客户端会自动接续调起系统安装器（按钮亦会显示 `立即安装`）；Windows 端同样优先复用已校验的本地更新 zip。
- **后台下载体验**：下载过程中可点击「后台下载」关闭弹窗继续聊天，完成后点击通知栏或重新打开更新弹窗即可立即安装。

### 2. 后台消息提醒可靠性重构（Android）
- **高优先级消息横幅渠道**：升级通知渠道为 `messages_v2`（`IMPORTANCE_HIGH`，开启声音、震动与锁屏可见），并按会话分配独立通知 ID，点击通知直接进入对应会话；进入会话时自动清除该会话未读提醒。
- **前台保活 + 后台兜底检查**：新增 `ChatNotifyService`（静默 `IMPORTANCE_MIN` 后台保活服务），开启「新消息通知」后将进程维持在 ForegroundService 优先级，确保切出应用后 WebSocket 实时不断连；若手机 ROM 在后台冻结引擎或划掉任务卡片导致 WebSocket 心跳中断超过 35 秒，原生线程每 15 秒自动轻量轮询未读会话并弹出高优先级消息横幅提醒。
- **权限与防休眠引导**：设置页在开启通知后自动检测系统通知权限与电池优化状态，未放行时提供一键跳转入口；新增 `BootReceiver` 在设备重启或覆盖更新后恢复后台未读调度。

### 3. 修复消息列表上滑穿过输入框（Flutter + Windows）
- **根因**：此前聊天页消息列表使用 `Positioned.fill` / `height: 100%` 铺满全屏，底部半透明悬浮输入栏叠加在上方，导致消息上滑时直接从输入栏背后及底部圆角缝隙中穿出。
- **修复**：Flutter `ChatScreen` 改为 `Column(Expanded(ClipRect(messageList)), InputBar)` 结构，输入框改为底部独立停靠栏，消息区严格裁剪于输入栏上方，回到底部按钮亦动态停靠在输入栏之上；Windows 桌面端 `chat.css` 同步将 `footer` 改为正常 Flex 布局，彻底杜绝穿模。

---

## 二、安装包与校验值

| 产物 | 大小 | SHA-256 |
| --- | --- | --- |
| `WenHeChat-0.4.2-win-x64.zip`（`0.4.2.0`） | `661,806` B | `d08e6e5226e4ac17d2545b1b8fdde0a44b2ac0d6cbfa177492390977a94a074f` |
| `WenHeChat-0.4.2-android.apk`（`0.4.2+11`） | `54,062,080` B | `260eb38abf95ae85d01134a6cfe2653646b34e234b9ea3e8d0eaadfc129baed5` |

- Windows 直链：`https://wenheblue.cn/downloads/chat/0.4.2/WenHeChat-0.4.2-win-x64.zip`
- Android 直链：`https://wenheblue.cn/downloads/chat/0.4.2/WenHeChat-0.4.2-android.apk`
