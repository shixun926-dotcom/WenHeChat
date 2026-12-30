# 服务端聊天核心模块（源码摘录）

本目录收录 **WenHeChat** 在宿主 Spring Boot 3.5 项目（`cn.wenheblue.blog`）中的全部聊天核心源码、表结构与单元测试，便于独立阅读、审计与二次集成：

- `schema-chat.sql`：6 张 `chat_*` MySQL 建表脚本（含 `chat_push_device`、`game_user` 资料扩展列及 `v0.4.6` `chat_message` `reply_to_id` / `recalled_at` 迁移语句，幂等可执行）。
- `src/main/java/cn/wenheblue/blog/chat/`：`ChatService`、`ApnsClient`、`ChatPushService`、`ChatUpdateService`、实体、Mapper、DTO 与事件（含 `ChatMessageCreatedEvent`、`ChatMessageRecalledEvent`、`ChatReadEvent`、`ChatUpdateEvent`）。
- `src/main/java/cn/wenheblue/blog/controller/ChatController.java`：聊天 REST 接口（准入、资料、ICE、推送设备注册/注销、附件上传/下载、联系人、票据、会话、消息、引用回复、2 分钟撤回 `POST /api/chat/messages/{id}/recall`、已读游标、图片、白名单管理与版本更新检查/发布 `GET /api/chat/update` / `POST /api/chat/admin/release`）。
- `src/main/java/cn/wenheblue/blog/ws/ChatWebSocketHandler.java` 与 `ChatCalls.java`：WebSocket 实时推送（`message` / `recall` / `read` / `update` / `revoked`）、心跳、单节点通话信令与离线 VoIP 唤醒重放。
- `src/test/`：集成测试（含撤回、引用回复与细化已读回执测试）、APNs/Push 测试、CORS/魔数图片检测测试、版本更新服务测试与多设备通话信令测试。

> 本模块依赖宿主站点的账号鉴权（`SiteAuthService`）、对象存储（`OssStorageService`）、配置（`BlogProperties`，含 `blog.chat.update.manifest-path`）与可选 Redis 封装（`RedisStateStore`）。完整的开发、接口协议与部署说明见 [docs/DEVELOPMENT.md](../docs/DEVELOPMENT.md) 与 [docs/chat-0.4.6.md](../docs/chat-0.4.6.md)。
