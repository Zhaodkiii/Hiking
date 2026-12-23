nonisolated enum ChatSchema {
    static let initial = """
    -- 每个 server fingerprint + account 各一个受保护数据库。实例切换时关闭全部旧连接。
    PRAGMA foreign_keys=ON;
    PRAGMA journal_mode=WAL;
    BEGIN;
    CREATE TABLE thread(
     room TEXT PRIMARY KEY, type TEXT NOT NULL CHECK(type IN ('destination','team','direct')),
     listed INTEGER NOT NULL DEFAULT 0, folder TEXT NOT NULL, projection BLOB, projection_rev INTEGER NOT NULL DEFAULT 0, valid_ms INTEGER NOT NULL DEFAULT 0, latest_ms INTEGER,
     unread INTEGER NOT NULL DEFAULT 0 CHECK(unread>=0), pinned INTEGER NOT NULL DEFAULT 0,
     muted INTEGER NOT NULL DEFAULT 0, followed INTEGER NOT NULL DEFAULT 0,
     read_seq INTEGER NOT NULL DEFAULT 0, revision INTEGER NOT NULL, visibility_rev INTEGER NOT NULL,
     permission_checked_ms INTEGER NOT NULL);
    CREATE INDEX thread_order ON thread(folder,pinned DESC,latest_ms DESC,room) WHERE listed=1;
    CREATE TABLE checkpoint(
     room TEXT PRIMARY KEY REFERENCES thread ON DELETE CASCADE, scanned_seq INTEGER NOT NULL DEFAULT 0,
     visibility_rev INTEGER NOT NULL, generation INTEGER NOT NULL, verified_ms INTEGER NOT NULL);
    CREATE TABLE history_span(
     room TEXT PRIMARY KEY REFERENCES thread ON DELETE CASCADE, lo INTEGER NOT NULL, hi INTEGER NOT NULL,
     reached_start INTEGER NOT NULL, generation_hint TEXT, CHECK(lo<=hi));
    CREATE TABLE room_access(
     room TEXT PRIMARY KEY REFERENCES thread ON DELETE CASCADE, info BLOB NOT NULL,
     read_until INTEGER NOT NULL, write_until INTEGER NOT NULL, membership_epoch INTEGER);
    CREATE TABLE reading_anchor(
     room TEXT PRIMARY KEY REFERENCES thread ON DELETE CASCADE, message_id TEXT NOT NULL, offset REAL NOT NULL);
    CREATE TABLE account_sync(
     singleton INTEGER PRIMARY KEY CHECK(singleton=1), token BLOB, counters BLOB, counter_rev INTEGER NOT NULL DEFAULT -1,
     services BLOB, clock_delta INTEGER NOT NULL DEFAULT 0, verified_ms INTEGER NOT NULL DEFAULT 0);
    INSERT INTO account_sync(singleton) VALUES(1);
    CREATE TABLE sync_batch(stream TEXT PRIMARY KEY, cursor BLOB NOT NULL);
    CREATE TABLE suppressed_thread(room TEXT PRIMARY KEY, projection_rev INTEGER NOT NULL);
    CREATE TABLE history_page(
     room TEXT NOT NULL REFERENCES thread ON DELETE CASCADE, filter_hash TEXT NOT NULL,
     cursor TEXT, upper_seq INTEGER NOT NULL, visibility_rev INTEGER NOT NULL, PRIMARY KEY(room,filter_hash));
    CREATE TABLE message(
     local_id TEXT PRIMARY KEY, room TEXT NOT NULL REFERENCES thread ON DELETE CASCADE,
     client_id TEXT, server_id TEXT UNIQUE, publish_seq INTEGER, version INTEGER NOT NULL DEFAULT 0,
     kind TEXT NOT NULL, author_id TEXT, mine INTEGER NOT NULL, state TEXT NOT NULL,
     submitted_ms INTEGER NOT NULL, published_ms INTEGER, expires_ms INTEGER, reply_to TEXT,
     payload BLOB, UNIQUE(room,client_id), UNIQUE(room,publish_seq));
    CREATE INDEX timeline ON message(room,(publish_seq IS NULL) DESC,publish_seq DESC,submitted_ms DESC);
    CREATE INDEX references_to ON message(reply_to);
    CREATE INDEX expiring ON message(expires_ms);
    CREATE TABLE tombstone(room TEXT NOT NULL, server_id TEXT NOT NULL, version INTEGER NOT NULL,
     reason TEXT NOT NULL, purge_after_ms INTEGER NOT NULL, PRIMARY KEY(room,server_id));
    CREATE TABLE draft(room TEXT PRIMARY KEY REFERENCES thread ON DELETE CASCADE,
     content BLOB NOT NULL, edit_version INTEGER NOT NULL DEFAULT 0, edited_ms INTEGER NOT NULL);
    CREATE TABLE outbox(
     client_id TEXT PRIMARY KEY, local_id TEXT UNIQUE NOT NULL REFERENCES message ON DELETE CASCADE,
     room TEXT NOT NULL REFERENCES thread ON DELETE CASCADE, request_blob BLOB NOT NULL, request_digest TEXT NOT NULL,
     phase TEXT NOT NULL, retry_count INTEGER NOT NULL DEFAULT 0, next_ms INTEGER,
     lease_until_ms INTEGER, generation INTEGER NOT NULL, error_code TEXT, created_ms INTEGER NOT NULL);
    CREATE INDEX due_outbox ON outbox(phase,next_ms,lease_until_ms);
    CREATE TABLE transfer(
     client_media_id TEXT PRIMARY KEY, client_id TEXT NOT NULL REFERENCES outbox ON DELETE CASCADE,
     ordinal INTEGER NOT NULL DEFAULT 0 CHECK(ordinal BETWEEN 0 AND 8),
     media_id TEXT UNIQUE, path TEXT UNIQUE NOT NULL, sha256 TEXT NOT NULL, byte_count INTEGER NOT NULL,
     state TEXT NOT NULL, task_id INTEGER, task_generation INTEGER NOT NULL DEFAULT 0, etag TEXT,
     UNIQUE(client_id,ordinal));
    CREATE TABLE attachment_draft(room TEXT PRIMARY KEY REFERENCES thread ON DELETE CASCADE,
     info BLOB NOT NULL, expires_ms INTEGER NOT NULL);
    CREATE TABLE hidden_ref(room TEXT NOT NULL, server_id TEXT NOT NULL, PRIMARY KEY(room,server_id));
    CREATE TABLE card_state(card_id TEXT PRIMARY KEY,room TEXT NOT NULL REFERENCES thread ON DELETE CASCADE,
     version INTEGER NOT NULL,progress INTEGER NOT NULL,visibility_rev INTEGER NOT NULL,
     membership_epoch INTEGER NOT NULL,valid_ms INTEGER NOT NULL,summary BLOB NOT NULL);
    CREATE TABLE card_personal(card_id TEXT PRIMARY KEY REFERENCES card_state ON DELETE CASCADE,
     version INTEGER NOT NULL,revision INTEGER NOT NULL,payload BLOB NOT NULL);
    CREATE TABLE saved_ref(saved_id TEXT PRIMARY KEY, room TEXT NOT NULL, server_id TEXT);
    CREATE TABLE scheduled_job(schedule_id TEXT PRIMARY KEY, room TEXT NOT NULL REFERENCES thread ON DELETE CASCADE,
     version INTEGER NOT NULL, send_at TEXT NOT NULL, payload BLOB NOT NULL, valid_ms INTEGER NOT NULL,
     visibility_rev INTEGER NOT NULL, membership_epoch INTEGER NOT NULL);
    CREATE INDEX schedule_time ON scheduled_job(room,send_at);
    CREATE TABLE personal_checkpoint(singleton INTEGER PRIMARY KEY CHECK(singleton=1), cursor BLOB);
    CREATE TABLE pending_read(room TEXT PRIMARY KEY REFERENCES thread ON DELETE CASCADE,
     target_seq INTEGER NOT NULL, request_id TEXT NOT NULL, next_ms INTEGER NOT NULL);
    CREATE TABLE media_cache(media_id TEXT NOT NULL,variant TEXT NOT NULL,room TEXT NOT NULL REFERENCES thread ON DELETE CASCADE,
     server_id TEXT NOT NULL REFERENCES message(server_id) ON DELETE CASCADE, version INTEGER NOT NULL,
     path TEXT UNIQUE NOT NULL, byte_count INTEGER NOT NULL, used_ms INTEGER NOT NULL, expires_ms INTEGER NOT NULL,
     PRIMARY KEY(media_id,variant));
    CREATE INDEX media_lru ON media_cache(used_ms);
    CREATE TABLE image_draft(room TEXT PRIMARY KEY REFERENCES thread ON DELETE CASCADE,
     selection TEXT NOT NULL, info BLOB NOT NULL, path TEXT UNIQUE NOT NULL, byte_count INTEGER NOT NULL, expires_ms INTEGER NOT NULL);
    CREATE TABLE file_gc(path TEXT PRIMARY KEY);
    CREATE TRIGGER discard_attachment AFTER DELETE ON image_draft BEGIN
      INSERT OR IGNORE INTO file_gc VALUES(old.path);
    END;
    CREATE TRIGGER discard_transfer AFTER DELETE ON transfer BEGIN
      INSERT OR IGNORE INTO file_gc VALUES(old.path);
    END;
    CREATE TRIGGER discard_cache AFTER DELETE ON media_cache BEGIN
      INSERT OR IGNORE INTO file_gc VALUES(old.path);
    END;
    PRAGMA user_version=14;
    COMMIT;
    """
}
