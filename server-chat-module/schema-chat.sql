-- WenHeChat MySQL 表结构（提取自站点 schema-mysql.sql）
CREATE TABLE IF NOT EXISTS chat_whitelist (
  user_pid VARCHAR(64) NOT NULL,
  added_by VARCHAR(64) NULL,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (user_pid)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;

CREATE TABLE IF NOT EXISTS chat_conversation (
  id BIGINT NOT NULL AUTO_INCREMENT,
  type VARCHAR(10) NOT NULL,
  name VARCHAR(80) NULL,
  owner_pid VARCHAR(64) NOT NULL,
  pair_key VARCHAR(160) NULL,
  last_message VARCHAR(200) NULL,
  last_message_at DATETIME NULL,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uk_chat_pair (pair_key)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;

CREATE TABLE IF NOT EXISTS chat_member (
  id BIGINT NOT NULL AUTO_INCREMENT,
  conversation_id BIGINT NOT NULL,
  user_pid VARCHAR(64) NOT NULL,
  role VARCHAR(10) NOT NULL DEFAULT 'member',
  last_read_message_id BIGINT NOT NULL DEFAULT 0,
  joined_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uk_chat_member (conversation_id, user_pid),
  KEY idx_chat_member_user (user_pid, conversation_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;

CREATE TABLE IF NOT EXISTS chat_message (
  id BIGINT NOT NULL AUTO_INCREMENT,
  conversation_id BIGINT NOT NULL,
  sender_pid VARCHAR(64) NOT NULL,
  sender_name VARCHAR(40) NOT NULL,
  sender_avatar VARCHAR(512) NULL,
  kind VARCHAR(12) NOT NULL DEFAULT 'text',
  content VARCHAR(2000) NOT NULL DEFAULT '',
  image_url VARCHAR(512) NULL,
  reply_to_id BIGINT NULL,
  recalled_at DATETIME NULL,
  client_msg_id VARCHAR(64) NOT NULL,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uk_chat_message_client (conversation_id, client_msg_id),
  KEY idx_chat_message_conv (conversation_id, id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;

CREATE TABLE IF NOT EXISTS chat_ws_ticket (
  ticket VARCHAR(64) NOT NULL,
  user_pid VARCHAR(64) NOT NULL,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  expires_at DATETIME NOT NULL,
  PRIMARY KEY (ticket),
  KEY idx_chat_ticket_expiry (expires_at)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;

CREATE TABLE IF NOT EXISTS chat_push_device (
  id BIGINT NOT NULL AUTO_INCREMENT,
  user_pid VARCHAR(64) NOT NULL,
  platform VARCHAR(16) NOT NULL,
  token_kind VARCHAR(16) CHARACTER SET ascii COLLATE ascii_general_ci NOT NULL,
  device_token VARCHAR(256) CHARACTER SET ascii COLLATE ascii_general_ci NOT NULL,
  environment VARCHAR(16) NOT NULL DEFAULT 'production',
  updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uk_chat_push_token (token_kind, device_token),
  KEY idx_chat_push_user (user_pid, token_kind)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;

-- v0.4.0 宿主用户表 game_user 新增资料扩展列（已存在则跳过）
ALTER TABLE game_user ADD COLUMN bio VARCHAR(160) NULL;
ALTER TABLE game_user ADD COLUMN gender VARCHAR(16) NULL;
ALTER TABLE game_user ADD COLUMN region VARCHAR(64) NULL;

-- v0.4.6 chat_message 新增引用回复与撤回时间戳列（已存在则跳过）
ALTER TABLE chat_message ADD COLUMN reply_to_id BIGINT NULL;
ALTER TABLE chat_message ADD COLUMN recalled_at DATETIME NULL;
