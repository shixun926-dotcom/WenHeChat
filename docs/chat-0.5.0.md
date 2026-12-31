# WenHeChat v0.5.0 (Build 17) 发布说明

发布日期：2026-12-30

## 核心企业级能力（大版本更新）

1. **企业级「管理员设置」控制台（Windows + Android）**
   - 由现有管理员令牌（`X-Chat-Admin-Token`）独立鉴权（令牌仅存内存，退出界面自动清除），在设置页通过「管理员设置」进入独立管理界面，分为三大模块：
     - **通讯录分组**：新建分组、重命名、**上移 / 下移调整展示顺序**、删除分组（删除仅将组内成员移回「未分组」，绝不误删员工）。
     - **员工管理**：搜索全部在职员工（姓名 / 聊天号 / 脱敏账号 / 分组），直接通过下拉菜单或底部选择器将员工指派至任意分组（或移回「未分组」），并支持**注销员工账号**（带二次确认）。
     - **白名单准入**：完整保留原有全站开放 / 严格白名单模式状态查看与授权/移除管理。

2. **扁平有序的企业通讯录分组（由管理员统一管控）**
   - 通讯录不再采用个人自定义或字母 A–Z 分组，而是严格按照管理员维护的**扁平顺序**（非嵌套文件夹层级）平铺展示（如 `管理层 · 2` → `研发部 · 5` → …… → `未分组 · N`），员工不可自行修改分组。
   - 搜索联系人支持按分组名称过滤；发起会话选人列表同步展示所属分组标签；「个人资料」与「个人信息」页均只读展示「所属分组」。
   - 管理员调整分组顺序、指派员工分组或注销用户后，服务端通过 WebSocket 实时广播 `directory_updated` 事件，所有在线客户端即时刷新通讯录。

3. **管理员注销用户权限（安全软注销 + 即时踢线）**
   - 管理员执行注销后，服务端原子写入 `deactivated_at` 并清空该账号的 `username` / `password_hash` / `token` / `org_group_id`，清除全部 `site_session`、`chat_whitelist`、`chat_ws_ticket`、`chat_push_device`，并通过 WebSocket 实时发送 `revoked` 踢下线。
   - 被注销员工立即无法登录、不可被搜索或发起新会话，且既有历史聊天记录完整保留不破坏上下文。

## 后端数据库与接口变更

- 新增表：`chat_org_group`（`id`、`name` 唯一、`sort_order`、`created_at`、`updated_at`）。
- `game_user` 新增可空列：`org_group_id BIGINT NULL`、`deactivated_at DATETIME NULL`（完全向后兼容）。
- 新增接口：
  - 员工只读：`GET /api/chat/org-groups`（`GET /api/chat/contacts` 与 `/api/chat/profile` 同步返回 `groupId` / `groupName` / `groupOrder`）。
  - 管理员端（`X-Chat-Admin-Token`）：`GET/POST /api/chat/admin/org-groups`、`PUT /api/chat/admin/org-groups/reorder`、`PUT/DELETE /api/chat/admin/org-groups/{id}`、`GET /api/chat/admin/users`、`PUT /api/chat/admin/users/{pid}/group`、`DELETE /api/chat/admin/users/{pid}`。
- `WebConfig` 新增放行 `PUT` 跨域方法。

## 构建产物与 SHA-256 校验

| 平台 | 文件名 | 大小 (Bytes) | SHA-256 |
| --- | --- | ---: | --- |
| Windows (x64) | `WenHeChat-0.5.0-win-x64.zip` | `676460` | `f85f3edde12d4a6064ed87044372fa14780f96dc3a930976a32bd2ae8d983fa1` |
| Android (APK) | `WenHeChat-0.5.0-android.apk` | `54374264` | `3100818c747ab59e06abfc9b5eafc8d03025a259b9b73d62712669a74d2706aa` |
