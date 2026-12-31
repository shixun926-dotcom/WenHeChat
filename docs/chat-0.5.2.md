# WenHeChat v0.5.2 (Build 19) 发布说明

发布日期：2026-12-30

## 核心功能升级

1. **微信风格表情面板与云端自定义表情包（Windows + Android + 后端）**
   - 重构表情面板布局（对齐微信 4.0 桌面端与移动端）：
     - 底部图标栏支持 **搜索 (`🔍`)**、**默认表情 (`☺`)**、**自定义表情包 (`♡`)** 与快捷上传 (`+`)；
     - 默认表情页包含 **最近使用**（自动记忆最近 10 个常用表情）与 **所有表情**（120 个常用表情支持中文关键词检索）；
     - 自定义表情包支持从本地上传 PNG / JPG / GIF / WebP（保留 GIF 动图），云端按账号同步（PC 与 Android 互通，单账号上限 100 个），点击即以无边框动画表情消息（`kind = sticker`）发送，悬停/长按可移除；
     - 聊天记录中的任意图片或表情消息均支持一键 **存为表情 / 添加到表情** 直接收藏至个人表情包。

2. **微信风格群聊增强功能与右侧滑出群设置抽屉（Windows + Android + 后端）**
   - 会话标题显示人数（如 `研发讨论群 (6)`），顶栏新增 `...` 入口：PC 端滑出右侧 **聊天信息抽屉**，Android 端进入独立 **聊天信息设置页**。
   - **成员管理**：支持搜索群成员、4/5 列头像网格查看资料、虚线 `+` 邀请同事入群、群主专属虚线 `−` 移出成员；支持 **进群需要群主确认** 开关（开启后仅群主可直接添加成员）。
   - **群信息与个人偏好**：
     - 修改 **群聊名称**、发布/查看/清空 **群公告**（顶栏展示可收起公告横幅并发送系统通知给全员）；
     - 设置 **备注**（仅自己可见，自动作为会话列表显示名）与 **我在本群的昵称**（群内发言实时展示本群昵称）；
     - **群二维码**（本地生成标准可扫码二维码与群号卡片，支持一键复制群名片）与 **查找聊天内容** 快捷入口；
     - **消息免打扰**（静默通知并隐藏红点计数）、**置顶聊天**（会话列表自动置顶高亮）、**保存到通讯录**（在通讯录页新增「群聊」分组直达）、**显示群成员昵称**（实时切换群聊气泡发送者昵称展示）。
   - **会话清理与退群**：支持 **清空聊天记录**（仅清除个人视角历史与本地索引，不影响他人）与 **退出群聊**（群主退出时自动移交群主给最早入群成员）。

## 后端数据库与接口变更

- 新增表：`chat_sticker`（`id`、`user_pid`、`name`、`image_url`、`created_at`）。
- `chat_conversation` 新增列：`announcement`、`announcement_at`、`announcement_by`、`invite_confirm`。
- `chat_member` 新增列：`nickname_in_group`、`remark`、`muted`、`pinned`、`saved_to_contacts`、`show_member_nicknames`、`cleared_before_msg_id`。
- 新增接口：
  - 自定义表情包：`GET/POST /api/chat/stickers`、`POST /api/chat/stickers/from-url`、`DELETE /api/chat/stickers/{id}`；
  - 群聊与会话管理：`GET /api/chat/conversations/{id}`、`PUT /api/chat/conversations/{id}/group`、`PUT /api/chat/conversations/{id}/preferences`、`POST /api/chat/conversations/{id}/members`、`DELETE /api/chat/conversations/{id}/members/{pid}`、`POST /api/chat/conversations/{id}/clear`、`POST /api/chat/conversations/{id}/leave`。
- 新增消息类型 `sticker`、`system` 及 WebSocket 实时事件 `conversation_updated`。

## 构建产物与 SHA-256 校验

| 平台 | 文件名 | 大小 (Bytes) | SHA-256 |
| --- | --- | ---: | --- |
| Windows (x64) | `WenHeChat-0.5.2-win-x64.zip` | `691687` | `4980a2c47a5ccc200a396c9a1efacbc2673eaac9b73ef46490549751b6c98390` |
| Android (APK) | `WenHeChat-0.5.2-android.apk` | `54948600` | `e57927106fa2da1f5fff991144be0ffc88ed4eadc6a967a54481d9d801010e73` |
