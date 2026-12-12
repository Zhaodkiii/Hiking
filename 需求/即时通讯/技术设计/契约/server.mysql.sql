-- MySQL 8 设计基线。仅供隔离空库评审，不直接执行到业务库。真实部署由 Django migrations 生成。
-- 内部身份 BIGINT，外露 uuid CHAR(32)，HTTP 用带连字符 UUID。外部 FK 在迁移时按目标模型实际 PK 类型生成。
-- _id 指内部 PK，_uuid 指外部稳定资源 ID。DATETIME(6) 全部 UTC，正文 utf8mb4。
SET NAMES utf8mb4;
CREATE TABLE map_chat_pair (
 id BIGINT AUTO_INCREMENT PRIMARY KEY, uuid CHAR(32) NOT NULL UNIQUE,
 user_low_id BIGINT NOT NULL, user_high_id BIGINT NOT NULL, friend_state VARCHAR(16) NOT NULL DEFAULT 'none',
 friend_since DATETIME(6), revision BIGINT NOT NULL DEFAULT 1, UNIQUE(user_low_id,user_high_id),
 CHECK(user_low_id<user_high_id), INDEX(user_high_id,friend_state,id),INDEX(user_low_id,friend_state,id)
) ENGINE=InnoDB;
CREATE TABLE map_chat_room (
 id BIGINT AUTO_INCREMENT PRIMARY KEY, uuid CHAR(32) NOT NULL UNIQUE,
 type VARCHAR(16) NOT NULL, destination_id BIGINT UNIQUE, plan_id BIGINT UNIQUE, pair_id BIGINT UNIQUE,
 state VARCHAR(16) NOT NULL, timezone VARCHAR(64) NOT NULL, revision BIGINT NOT NULL DEFAULT 1,
 last_seq BIGINT NOT NULL DEFAULT 0, min_after BIGINT NOT NULL DEFAULT 0, member_revision BIGINT NOT NULL DEFAULT 1,
 image_enabled BOOLEAN NOT NULL, presence_enabled BOOLEAN NOT NULL, avatar_enabled BOOLEAN NOT NULL,
 operator_disabled BOOLEAN NOT NULL DEFAULT FALSE, reason VARCHAR(255), until_at DATETIME(6),
 archive_target_id BIGINT, created_at DATETIME(6) NOT NULL, updated_at DATETIME(6) NOT NULL,
 FOREIGN KEY(pair_id) REFERENCES map_chat_pair(id), FOREIGN KEY(archive_target_id) REFERENCES map_chat_room(id),
 CHECK((type='destination' AND destination_id IS NOT NULL AND plan_id IS NULL AND pair_id IS NULL)
 OR (type='team' AND plan_id IS NOT NULL AND destination_id IS NULL AND pair_id IS NULL)
 OR (type='direct' AND pair_id IS NOT NULL AND destination_id IS NULL AND plan_id IS NULL)),
 INDEX(state,updated_at,id)
) ENGINE=InnoDB;
CREATE TABLE map_chat_author (
 id BIGINT AUTO_INCREMENT PRIMARY KEY, public_uuid CHAR(32) NOT NULL UNIQUE, room_id BIGINT NOT NULL,
 user_id BIGINT, privacy_revision BIGINT NOT NULL DEFAULT 1, disabled_at DATETIME(6),
 UNIQUE(room_id,user_id), INDEX(user_id,room_id), FOREIGN KEY(room_id) REFERENCES map_chat_room(id)
) ENGINE=InnoDB;
CREATE TABLE map_chat_team_member (
 id BIGINT AUTO_INCREMENT PRIMARY KEY, room_id BIGINT NOT NULL,user_id BIGINT NOT NULL,
 membership_epoch BIGINT NOT NULL, visible_from_seq BIGINT NOT NULL, itinerary_revision BIGINT NOT NULL,
 joined_at DATETIME(6) NOT NULL, revoked_at DATETIME(6), terminal_readable BOOLEAN NOT NULL DEFAULT FALSE,
 UNIQUE(room_id,user_id), INDEX(user_id,revoked_at), FOREIGN KEY(room_id) REFERENCES map_chat_room(id)
) ENGINE=InnoDB;
CREATE TABLE map_chat_inbox (
 id BIGINT AUTO_INCREMENT PRIMARY KEY, user_id BIGINT NOT NULL, room_id BIGINT NOT NULL,
 last_read_seq BIGINT NOT NULL DEFAULT 0, hidden_until_seq BIGINT, muted BOOLEAN NOT NULL,
 pinned BOOLEAN NOT NULL, followed BOOLEAN NOT NULL, folder VARCHAR(16) NOT NULL,
 revision BIGINT NOT NULL, updated_at DATETIME(6) NOT NULL, UNIQUE(user_id,room_id),
 INDEX(user_id,folder,pinned,updated_at,id), FOREIGN KEY(room_id) REFERENCES map_chat_room(id)
) ENGINE=InnoDB;
CREATE TABLE map_chat_place (
 id BIGINT AUTO_INCREMENT PRIMARY KEY, uuid CHAR(32) NOT NULL UNIQUE,room_id BIGINT NOT NULL,
 name VARCHAR(120) NOT NULL,public_lon DOUBLE NOT NULL,public_lat DOUBLE NOT NULL,state VARCHAR(16) NOT NULL,
 revision BIGINT NOT NULL, sort_order INT NOT NULL, INDEX(room_id,state,sort_order,id),
 FOREIGN KEY(room_id) REFERENCES map_chat_room(id)
) ENGINE=InnoDB;
CREATE TABLE map_chat_area (
 id BIGINT AUTO_INCREMENT PRIMARY KEY, room_id BIGINT NOT NULL,boundary_id BIGINT NOT NULL,
 area_key VARCHAR(64) NOT NULL,name VARCHAR(120) NOT NULL,public_geometry JSON NOT NULL,
 grid_version INT NOT NULL,state VARCHAR(16) NOT NULL,UNIQUE(room_id,boundary_id,area_key),
 FOREIGN KEY(room_id) REFERENCES map_chat_room(id)
) ENGINE=InnoDB;
CREATE TABLE map_chat_area_place (
 id BIGINT AUTO_INCREMENT PRIMARY KEY, area_id BIGINT NOT NULL, place_id BIGINT NOT NULL, UNIQUE(area_id,place_id),
 FOREIGN KEY(area_id) REFERENCES map_chat_area(id),FOREIGN KEY(place_id) REFERENCES map_chat_place(id)
) ENGINE=InnoDB;
CREATE TABLE map_chat_message (
 id BIGINT AUTO_INCREMENT PRIMARY KEY, uuid CHAR(32) NOT NULL UNIQUE, room_id BIGINT NOT NULL,
 author_id BIGINT, client_message_id CHAR(32) NOT NULL, request_hash CHAR(64) NOT NULL,
 kind VARCHAR(24) NOT NULL, schema_version SMALLINT NOT NULL DEFAULT 1, entry_kind VARCHAR(16) NOT NULL,
 body TEXT, reply_to_id BIGINT, topic_place_id BIGINT, topic_name_snapshot VARCHAR(120), room_name_snapshot VARCHAR(160),
 nickname_snapshot VARCHAR(128), avatar_asset_id BIGINT, extension JSON,
 state VARCHAR(16) NOT NULL, version BIGINT NOT NULL, publish_seq BIGINT,
 submitted_at DATETIME(6) NOT NULL, observed_at DATETIME(6), published_at DATETIME(6), expires_at DATETIME(6),
 removed_at DATETIME(6), reason_code VARCHAR(64), UNIQUE(author_id,client_message_id), UNIQUE(room_id,publish_seq),
 CHECK(kind='system' OR author_id IS NOT NULL),CHECK(state<>'published' OR (publish_seq IS NOT NULL AND published_at IS NOT NULL AND expires_at IS NOT NULL)),
 FOREIGN KEY(room_id) REFERENCES map_chat_room(id), FOREIGN KEY(author_id) REFERENCES map_chat_author(id),
 FOREIGN KEY(reply_to_id) REFERENCES map_chat_message(id) ON DELETE SET NULL,
 FOREIGN KEY(topic_place_id) REFERENCES map_chat_place(id),
 INDEX(room_id,state,publish_seq), INDEX(room_id,topic_place_id,publish_seq),INDEX(room_id,kind,publish_seq),
 INDEX(author_id,publish_seq), INDEX(reply_to_id,publish_seq), INDEX(state,expires_at,id),INDEX(state,submitted_at,id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;
CREATE TABLE map_chat_message_location (
 id BIGINT AUTO_INCREMENT PRIMARY KEY,message_id BIGINT NOT NULL UNIQUE,state VARCHAR(20) NOT NULL,
 level VARCHAR(16),area_id BIGINT,label VARCHAR(128),boundary_id BIGINT,sampled_at DATETIME(6),consent_at DATETIME(6),policy_version INT,
 FOREIGN KEY(message_id) REFERENCES map_chat_message(id) ON DELETE CASCADE,FOREIGN KEY(area_id) REFERENCES map_chat_area(id)
) ENGINE=InnoDB;
CREATE TABLE map_chat_presence_snapshot (
 id BIGINT AUTO_INCREMENT PRIMARY KEY,message_id BIGINT NOT NULL UNIQUE,identity_label VARCHAR(12) NOT NULL,
 sampled_at DATETIME(6),boundary_id BIGINT,consent_version INT,
 FOREIGN KEY(message_id) REFERENCES map_chat_message(id) ON DELETE CASCADE
) ENGINE=InnoDB;
CREATE TABLE map_chat_team_pin (
 id BIGINT AUTO_INCREMENT PRIMARY KEY,message_id BIGINT NOT NULL UNIQUE,source VARCHAR(16) NOT NULL,
 point_cipher BLOB,key_version INT,label VARCHAR(128),sampled_at DATETIME(6),route_version_id BIGINT,removed_at DATETIME(6),
 FOREIGN KEY(message_id) REFERENCES map_chat_message(id) ON DELETE CASCADE
) ENGINE=InnoDB;
CREATE TABLE map_chat_media (
 id BIGINT AUTO_INCREMENT PRIMARY KEY,uuid CHAR(32) NOT NULL UNIQUE,owner_id BIGINT NOT NULL,room_id BIGINT NOT NULL,
 client_media_id CHAR(32) NOT NULL,message_id BIGINT UNIQUE,source VARCHAR(16) NOT NULL,
 source_file_id BIGINT,display_file_id BIGINT,thumb_file_id BIGINT,object_version VARCHAR(256),etag VARCHAR(128),
 mime VARCHAR(80) NOT NULL,width INT,height INT,byte_count BIGINT NOT NULL,sha256 CHAR(64) NOT NULL,
 state VARCHAR(16) NOT NULL,phase VARCHAR(32) NOT NULL,generation INT NOT NULL DEFAULT 1,
 failure_code VARCHAR(64),expires_at DATETIME(6) NOT NULL,updated_at DATETIME(6) NOT NULL,
 UNIQUE(owner_id,client_media_id),INDEX(state,expires_at,id),INDEX(phase,updated_at,id),
 FOREIGN KEY(room_id) REFERENCES map_chat_room(id),FOREIGN KEY(message_id) REFERENCES map_chat_message(id)
) ENGINE=InnoDB;
CREATE TABLE map_chat_event (
 id BIGINT AUTO_INCREMENT PRIMARY KEY,room_id BIGINT NOT NULL,seq BIGINT NOT NULL,kind VARCHAR(48) NOT NULL,
 subject_uuid CHAR(32) NOT NULL,subject_version BIGINT NOT NULL,created_at DATETIME(6) NOT NULL,
 dispatch_state VARCHAR(16) NOT NULL,attempts INT NOT NULL DEFAULT 0,next_attempt_at DATETIME(6) NOT NULL,
 lease_token CHAR(32),lease_until DATETIME(6),UNIQUE(room_id,seq),INDEX(dispatch_state,next_attempt_at,id),
 INDEX(dispatch_state,lease_until,id),INDEX(created_at,id),FOREIGN KEY(room_id) REFERENCES map_chat_room(id)
) ENGINE=InnoDB;
CREATE TABLE map_chat_receipt (
 id BIGINT AUTO_INCREMENT PRIMARY KEY,user_id BIGINT NOT NULL,operation VARCHAR(80) NOT NULL,request_uuid CHAR(32) NOT NULL,
 digest CHAR(64) NOT NULL,resource_uuid CHAR(32),state VARCHAR(24) NOT NULL,expires_at DATETIME(6) NOT NULL,
 UNIQUE(user_id,operation,request_uuid),INDEX(expires_at,id)
) ENGINE=InnoDB;
CREATE TABLE map_chat_reaction (
 id BIGINT AUTO_INCREMENT PRIMARY KEY,message_id BIGINT NOT NULL,user_id BIGINT NOT NULL,reaction_key VARCHAR(32) NOT NULL,
 UNIQUE(message_id,user_id,reaction_key),FOREIGN KEY(message_id) REFERENCES map_chat_message(id) ON DELETE CASCADE
) ENGINE=InnoDB;
CREATE TABLE map_chat_dm_quota (
 id BIGINT AUTO_INCREMENT PRIMARY KEY,pair_id BIGINT NOT NULL,sender_id BIGINT NOT NULL,used SMALLINT NOT NULL DEFAULT 0,
 reserved SMALLINT NOT NULL DEFAULT 0,version BIGINT NOT NULL DEFAULT 1,UNIQUE(pair_id,sender_id),
 CHECK(used>=0 AND reserved>=0 AND used+reserved<=3), FOREIGN KEY(pair_id) REFERENCES map_chat_pair(id)
) ENGINE=InnoDB;
CREATE TABLE map_chat_dm_reservation (
 id BIGINT AUTO_INCREMENT PRIMARY KEY,message_id BIGINT NOT NULL UNIQUE,pair_id BIGINT NOT NULL,sender_id BIGINT NOT NULL,
 state VARCHAR(12) NOT NULL,generation BIGINT NOT NULL,updated_at DATETIME(6) NOT NULL,
 FOREIGN KEY(message_id) REFERENCES map_chat_message(id),FOREIGN KEY(pair_id,sender_id) REFERENCES map_chat_dm_quota(pair_id,sender_id),
 INDEX(pair_id,sender_id,state)
) ENGINE=InnoDB;
CREATE TABLE map_chat_friend_request (
 id BIGINT AUTO_INCREMENT PRIMARY KEY,uuid CHAR(32) NOT NULL UNIQUE,pair_id BIGINT NOT NULL,sender_id BIGINT NOT NULL,
 recipient_id BIGINT NOT NULL,request_id CHAR(32) NOT NULL,state VARCHAR(16) NOT NULL,revision BIGINT NOT NULL,
 created_at DATETIME(6) NOT NULL,expires_at DATETIME(6) NOT NULL,resolved_at DATETIME(6),
 pending_pair BIGINT GENERATED ALWAYS AS (CASE WHEN state='pending' THEN pair_id ELSE NULL END) STORED,
 UNIQUE(pending_pair),UNIQUE(sender_id,request_id),INDEX(recipient_id,state,id),INDEX(sender_id,state,id),
 FOREIGN KEY(pair_id) REFERENCES map_chat_pair(id)
) ENGINE=InnoDB;
CREATE TABLE map_chat_preferences (
 id BIGINT AUTO_INCREMENT PRIMARY KEY,user_id BIGINT NOT NULL UNIQUE,visibility_revision BIGINT NOT NULL,
 allow_stranger_dm BOOLEAN NOT NULL,allow_requests BOOLEAN NOT NULL,revision BIGINT NOT NULL,location_cutoff DATETIME(6)
) ENGINE=InnoDB;
CREATE TABLE map_chat_block (
 id BIGINT AUTO_INCREMENT PRIMARY KEY,uuid CHAR(32) NOT NULL UNIQUE,actor_id BIGINT NOT NULL,target_id BIGINT NOT NULL,
 created_at DATETIME(6) NOT NULL,UNIQUE(actor_id,target_id),CHECK(actor_id<>target_id),INDEX(target_id,actor_id)
) ENGINE=InnoDB;
CREATE TABLE map_chat_deny LIKE map_chat_block;
CREATE TABLE map_chat_location_cleanup (
 id BIGINT AUTO_INCREMENT PRIMARY KEY,uuid CHAR(32) NOT NULL UNIQUE,user_id BIGINT NOT NULL,room_id BIGINT,
 cutoff DATETIME(6) NOT NULL,state VARCHAR(16) NOT NULL,affected_count INT NOT NULL,completed_at DATETIME(6),
 INDEX(user_id,room_id,cutoff),FOREIGN KEY(room_id) REFERENCES map_chat_room(id)
) ENGINE=InnoDB;
CREATE TABLE map_chat_report (
 id BIGINT AUTO_INCREMENT PRIMARY KEY,uuid CHAR(32) NOT NULL UNIQUE,reporter_id BIGINT NOT NULL,
 message_uuid CHAR(32) NOT NULL,category VARCHAR(32) NOT NULL,detail TEXT,state VARCHAR(20) NOT NULL,
 assigned_to BIGINT,resolution VARCHAR(255),revision BIGINT NOT NULL,created_at DATETIME(6) NOT NULL,handled_at DATETIME(6),
 INDEX(reporter_id,message_uuid,category,state),INDEX(state,created_at,id)
) ENGINE=InnoDB;
CREATE TABLE map_chat_appeal (
 id BIGINT AUTO_INCREMENT PRIMARY KEY,uuid CHAR(32) NOT NULL UNIQUE,case_id BIGINT NOT NULL,actor_id BIGINT NOT NULL,
 reason TEXT NOT NULL,state VARCHAR(20) NOT NULL,created_at DATETIME(6) NOT NULL,FOREIGN KEY(case_id) REFERENCES map_chat_report(id)
) ENGINE=InnoDB;
CREATE TABLE map_chat_restriction (
 id BIGINT AUTO_INCREMENT PRIMARY KEY,uuid CHAR(32) NOT NULL UNIQUE,user_id BIGINT NOT NULL,room_id BIGINT,
 kind VARCHAR(24) NOT NULL,starts_at DATETIME(6) NOT NULL,ends_at DATETIME(6),reason VARCHAR(255) NOT NULL,
 operator_id BIGINT NOT NULL,revision BIGINT NOT NULL,revoked_at DATETIME(6),INDEX(user_id,room_id,kind,ends_at),
 FOREIGN KEY(room_id) REFERENCES map_chat_room(id)
) ENGINE=InnoDB;
CREATE TABLE map_chat_audit (
 id BIGINT AUTO_INCREMENT PRIMARY KEY,uuid CHAR(32) NOT NULL UNIQUE,actor_id BIGINT NOT NULL,action VARCHAR(40) NOT NULL,
 subject_uuid CHAR(32) NOT NULL,prior_state VARCHAR(64),next_state VARCHAR(64),reason VARCHAR(255) NOT NULL,
 request_id CHAR(32) NOT NULL,created_at DATETIME(6) NOT NULL,INDEX(subject_uuid,id),INDEX(request_id)
) ENGINE=InnoDB;
