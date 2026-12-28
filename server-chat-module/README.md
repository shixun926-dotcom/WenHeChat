# 服务端聊天核心模块（源码摘录）

本目录收录 **WenHeChat** 在宿主 Spring Boot 3.5 项目（`cn.wenheblue.blog`）中的全部聊天核心源码、表结构与单元测试，便于独立阅读、审计与二次集成：

- `schema-chat.sql`：6 张 `chat_*` MySQL 建表脚本（含 `chat_push_device`，全部使用 `CREATE TABLE IF NOT EXISTS`，幂等可执行）。
- `src/main/java/cn/wenheblue/blog/chat/`：`ChatService`、`ApnsClient`、`ChatPushService`、`ChatUpdateService`、实体、Mapper、DTO 与事件（含 `ChatUpdateEvent`）。
- `src/main/java/cn/wenheblue/blog/controller/ChatController.java`：聊天 REST 接口（准入、昵称、ICE、推送设备注册/注销、附件上传/下载、联系人、票据、会话、消息、已读、图片、白名单管理与版本更新检查/发布 `GET /api/chat/update` / `POST /api/chat/admin/release`）。
- `src/main/java/cn/wenheblue/blog/ws/ChatWebSocketHandler.java` 与 `ChatCalls.java`：WebSocket 实时推送、心跳、撤销踢下线、版本更新实时广播、单节点通话信令与离线 VoIP 唤醒重放。
- `src/test/`：集成测试、APNs/Push 测试、版本更新服务测试与多设备通话信令测试。

> 本模块依赖宿主站点的账号鉴权（`SiteAuthService`）、对象存储（`OssStorageService`）、配置（`BlogProperties`，含 `blog.chat.update.manifest-path`）与可选 Redis 封装（`RedisStateStore`）。完整的安装、环境变量与部署步骤见 [docs/chat-0.3.2.md](../docs/chat-0.3.2.md) 与 [docs/chat-0.3.0.md](../docs/chat-0.3.0.md)。
