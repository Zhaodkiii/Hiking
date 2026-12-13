nonisolated enum ChatSchema {
    static let initial = """
    -- 每个 server fingerprint + account 各一个受保护数据库。实例切换时关闭全部旧连接。
    PRAGMA foreign_keys=ON;
    PRAGMA journal_mode=WAL;
    BEGIN;
    CREATE TABLE thread(
     room TEXT PRIMARY KEY, type TEXT NOT NULL CHECK(type IN ('destination','team','direct')),
     title TEXT NOT NULL, folder TEXT NOT NULL, preview TEXT, latest_ms INTEGER,
     unread INTEGER NOT NULL DEFAULT 0 CHECK(unread>=0), pinned INTEGER NOT NULL DEFAULT 0,
     muted INTEGER NOT NULL DEFAULT 0, followed INTEGER NOT NULL DEFAULT 0,
     read_seq INTEGER NOT NULL DEFAULT 0, revision INTEGER NOT NULL, visibility_rev INTEGER NOT NULL,
     permission_checked_ms INTEGER NOT NULL, capabilities TEXT NOT NULL DEFAULT '[]');
    CREATE INDEX thread_order ON thread(folder,pinned DESC,latest_ms DESC,room);
    CREATE TABLE checkpoint(
     room TEXT PRIMARY KEY REFERENCES thread ON DELETE CASCADE, scanned_seq INTEGER NOT NULL DEFAULT 0,
     visibility_rev INTEGER NOT NULL, generation INTEGER NOT NULL, verified_ms INTEGER NOT NULL);
    CREATE TABLE history_page(
     room TEXT NOT NULL REFERENCES thread ON DELETE CASCADE, filter_hash TEXT NOT NULL,
     cursor TEXT, upper_seq INTEGER NOT NULL, visibility_rev INTEGER NOT NULL, PRIMARY KEY(room,filter_hash));
    CREATE TABLE message(
     local_id TEXT PRIMARY KEY, room TEXT NOT NULL REFERENCES thread ON DELETE CASCADE,
     client_id TEXT, server_id TEXT UNIQUE, publish_seq INTEGER, version INTEGER NOT NULL DEFAULT 0,
     kind TEXT NOT NULL, author_id TEXT, mine INTEGER NOT NULL, state TEXT NOT NULL,
     submitted_ms INTEGER NOT NULL, published_ms INTEGER, expires_ms INTEGER, reply_to TEXT,
     payload BLOB, UNIQUE(room,client_id), UNIQUE(room,publish_seq));
    CREATE INDEX timeline ON message(room,state,publish_seq DESC);
    CREATE INDEX references_to ON message(reply_to);
    CREATE INDEX expiring ON message(expires_ms);
    CREATE TABLE tombstone(room TEXT NOT NULL, server_id TEXT NOT NULL, version INTEGER NOT NULL,
     reason TEXT NOT NULL, purge_after_ms INTEGER NOT NULL, PRIMARY KEY(room,server_id));
    CREATE TABLE draft(room TEXT PRIMARY KEY REFERENCES thread ON DELETE CASCADE,
     content BLOB NOT NULL, relative_file TEXT, edited_ms INTEGER NOT NULL);
    CREATE TABLE outbox(
     client_id TEXT PRIMARY KEY, local_id TEXT UNIQUE NOT NULL REFERENCES message ON DELETE CASCADE,
     room TEXT NOT NULL REFERENCES thread ON DELETE CASCADE, request_blob BLOB NOT NULL, request_digest TEXT NOT NULL,
     phase TEXT NOT NULL, retry_count INTEGER NOT NULL DEFAULT 0, next_ms INTEGER,
     lease_until_ms INTEGER, generation INTEGER NOT NULL, error_code TEXT, created_ms INTEGER NOT NULL);
    CREATE INDEX due_outbox ON outbox(phase,next_ms,lease_until_ms);
    CREATE TABLE transfer(
     client_media_id TEXT PRIMARY KEY, client_id TEXT UNIQUE NOT NULL REFERENCES outbox ON DELETE CASCADE,
     media_id TEXT UNIQUE, file_rel TEXT NOT NULL, sha256 TEXT NOT NULL, byte_count INTEGER NOT NULL,
     state TEXT NOT NULL, task_id INTEGER, task_generation INTEGER NOT NULL DEFAULT 0, etag TEXT);
    CREATE TABLE pending_read(room TEXT PRIMARY KEY REFERENCES thread ON DELETE CASCADE,
     target_seq INTEGER NOT NULL, request_id TEXT NOT NULL, next_ms INTEGER NOT NULL);
    CREATE TABLE media_cache(media_id TEXT NOT NULL,variant TEXT NOT NULL,room TEXT NOT NULL REFERENCES thread ON DELETE CASCADE,
     server_id TEXT NOT NULL,version INTEGER NOT NULL,path TEXT NOT NULL,expires_ms INTEGER NOT NULL,PRIMARY KEY(media_id,variant));
    PRAGMA user_version=1;
    COMMIT;
    """
}
