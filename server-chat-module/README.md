# 服务端聊天与高清图片核心模块（源码摘录）

本目录收录 **WenHeChat** 在宿主 Spring Boot 3.5 项目（`cn.wenheblue.blog`）中的全部聊天与高清图片分层传输核心源码、表结构与单元测试，便于独立阅读、审计与二次集成：

- `schema-chat.sql`：8 张 `chat_*` 与 3 张 `image_*` MySQL 建表及增量迁移脚本（含 `chat_org_group`、`chat_sticker`、`image_asset`、`image_variant`、`image_reference` 与 `chat_message.image_asset_id`，幂等可执行）。
- `src/main/java/cn/wenheblue/blog/chat/`：`ChatService`、`ApnsClient`、`ChatPushService`、`ChatUpdateService`、实体、Mapper、DTO 与事件（含企业分组、云端表情包、群聊设置、2 分钟撤回、已读回执与更新广播）。
- `src/main/java/cn/wenheblue/blog/image/`：高清图片分层存储与权限模块（`ImageController`、`ImageService`、`ImageProcessingService`、`ImageProcessor`、`ImageAccessPolicy`、`LocalImageObjectStore`、`OssPrivateImageObjectStore` 与实体/Mapper）。
- `src/main/java/cn/wenheblue/blog/controller/ChatController.java`：聊天 REST 接口（准入、资料、群聊管理、企业分组/注销、云端表情包、音视频、撤回、已读、附件与版本更新）。
- `src/main/java/cn/wenheblue/blog/ws/ChatWebSocketHandler.java` 与 `ChatCalls.java`：WebSocket 实时推送、心跳、单节点通话信令与离线 VoIP 唤醒重放。
- `src/test/`：全量测试套件，含 `HdImageTransferAcceptanceTest`（覆盖 `AC-01`–`AC-16`）、`ChatIntegrationTest`、`ApnsAndPushTest`、`ChatUpdateTest`、`OssImageDetectionAndCorsTest` 与 `ChatCallsTest`。

> 本模块依赖宿主站点的账号鉴权（`SiteAuthService`）、对象存储（`OssStorageService`）、配置（`BlogProperties`，含 `blog.images.*` 与 `blog.chat.*`）与可选 Redis 封装（`RedisStateStore`）。完整开发与部署说明见 [docs/DEVELOPMENT.md](../docs/DEVELOPMENT.md)、[docs/hd-image-transfer.md](../docs/hd-image-transfer.md) 与 [docs/chat-0.5.5.md](../docs/chat-0.5.5.md)。
