-- WenHeChat MySQL 表结构（提取自站点 schema-mysql.sql，同步至 v0.5.5）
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
  announcement VARCHAR(500) NULL,
  announcement_at DATETIME NULL,
  announcement_by VARCHAR(40) NULL,
  invite_confirm TINYINT NOT NULL DEFAULT 0,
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
  nickname_in_group VARCHAR(32) NULL,
  remark VARCHAR(60) NULL,
  muted TINYINT NOT NULL DEFAULT 0,
  pinned TINYINT NOT NULL DEFAULT 0,
  saved_to_contacts TINYINT NOT NULL DEFAULT 0,
  show_member_nicknames TINYINT NOT NULL DEFAULT 1,
  cleared_before_msg_id BIGINT NOT NULL DEFAULT 0,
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
  image_asset_id VARCHAR(36) NULL,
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

CREATE TABLE IF NOT EXISTS chat_org_group (
  id BIGINT NOT NULL AUTO_INCREMENT,
  name VARCHAR(40) NOT NULL,
  sort_order INT NOT NULL DEFAULT 0,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uk_chat_org_group_name (name),
  KEY idx_chat_org_group_sort (sort_order, id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;

CREATE TABLE IF NOT EXISTS chat_sticker (
  id BIGINT NOT NULL AUTO_INCREMENT,
  user_pid VARCHAR(64) NOT NULL,
  name VARCHAR(60) NULL,
  image_url VARCHAR(512) NOT NULL,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  KEY idx_chat_sticker_user (user_pid, id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;

-- v0.5.5 高清图片分层存储与权限控制表
CREATE TABLE IF NOT EXISTS image_asset (
  id VARCHAR(36) NOT NULL,
  owner_id VARCHAR(64) NOT NULL,
  client_request_id VARCHAR(64) NULL,
  upload_mode VARCHAR(16) NOT NULL DEFAULT 'NORMAL',
  original_filename VARCHAR(255) NOT NULL DEFAULT 'image',
  source_mime VARCHAR(100) NOT NULL,
  source_size_bytes BIGINT NOT NULL,
  source_sha256 CHAR(64) NOT NULL,
  source_width INT NOT NULL,
  source_height INT NOT NULL,
  staging_key VARCHAR(255) NULL,
  status VARCHAR(16) NOT NULL DEFAULT 'PENDING',
  failure_code VARCHAR(64) NULL,
  attempt_count INT NOT NULL DEFAULT 0,
  next_retry_at DATETIME NULL,
  lease_expires_at DATETIME NULL,
  deleted_at DATETIME NULL,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uk_image_asset_idemp (owner_id, client_request_id),
  KEY idx_image_asset_owner (owner_id, created_at),
  KEY idx_image_asset_status (status, next_retry_at)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;

CREATE TABLE IF NOT EXISTS image_variant (
  id BIGINT NOT NULL AUTO_INCREMENT,
  image_id VARCHAR(36) NOT NULL,
  kind VARCHAR(16) NOT NULL,
  version INT NOT NULL DEFAULT 1,
  object_key VARCHAR(255) NOT NULL,
  mime_type VARCHAR(100) NOT NULL,
  width INT NOT NULL,
  height INT NOT NULL,
  size_bytes BIGINT NOT NULL,
  sha256 CHAR(64) NOT NULL,
  status VARCHAR(16) NOT NULL DEFAULT 'READY',
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uk_image_variant_kind (image_id, kind, version),
  KEY idx_image_variant_image (image_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;

CREATE TABLE IF NOT EXISTS image_reference (
  id BIGINT NOT NULL AUTO_INCREMENT,
  image_id VARCHAR(36) NOT NULL,
  ref_type VARCHAR(32) NOT NULL,
  ref_id VARCHAR(64) NOT NULL,
  scope_id VARCHAR(64) NULL,
  deleted_at DATETIME NULL,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uk_image_ref (image_id, ref_type, ref_id),
  KEY idx_image_ref_image (image_id, deleted_at),
  KEY idx_image_ref_scope (ref_type, scope_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;

-- 存量库增量迁移（已存在列由 continue-on-error 跳过）
ALTER TABLE game_user ADD COLUMN avatar_url VARCHAR(512) NULL;
ALTER TABLE game_user ADD COLUMN bio VARCHAR(160) NULL;
ALTER TABLE game_user ADD COLUMN gender VARCHAR(16) NULL;
ALTER TABLE game_user ADD COLUMN region VARCHAR(64) NULL;
ALTER TABLE game_user ADD COLUMN org_group_id BIGINT NULL;
ALTER TABLE game_user ADD COLUMN deactivated_at DATETIME NULL;
ALTER TABLE chat_conversation ADD COLUMN announcement VARCHAR(500) NULL;
ALTER TABLE chat_conversation ADD COLUMN announcement_at DATETIME NULL;
ALTER TABLE chat_conversation ADD COLUMN announcement_by VARCHAR(40) NULL;
ALTER TABLE chat_conversation ADD COLUMN invite_confirm TINYINT NOT NULL DEFAULT 0;
ALTER TABLE chat_member ADD COLUMN nickname_in_group VARCHAR(32) NULL;
ALTER TABLE chat_member ADD COLUMN remark VARCHAR(60) NULL;
ALTER TABLE chat_member ADD COLUMN muted TINYINT NOT NULL DEFAULT 0;
ALTER TABLE chat_member ADD COLUMN pinned TINYINT NOT NULL DEFAULT 0;
ALTER TABLE chat_member ADD COLUMN saved_to_contacts TINYINT NOT NULL DEFAULT 0;
ALTER TABLE chat_member ADD COLUMN show_member_nicknames TINYINT NOT NULL DEFAULT 1;
ALTER TABLE chat_member ADD COLUMN cleared_before_msg_id BIGINT NOT NULL DEFAULT 0;
ALTER TABLE chat_message ADD COLUMN reply_to_id BIGINT NULL;
ALTER TABLE chat_message ADD COLUMN recalled_at DATETIME NULL;
ALTER TABLE chat_message ADD COLUMN image_asset_id VARCHAR(36) NULL;
