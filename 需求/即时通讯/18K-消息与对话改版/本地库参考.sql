-- HK-18K V1.3 评审用空库结构。仅在全新临时 SQLite 库运行，不接受现有库升级。
-- 单库限定一个环境、一个账号。BLOB 类型意为客户端密封后的载荷，SQL 自身不实施密封。
PRAGMA foreign_keys=ON;
PRAGMA journal_mode=WAL;
PRAGMA synchronous=FULL;
BEGIN IMMEDIATE;
CREATE TABLE account_sync(
 singleton INTEGER PRIMARY KEY CHECK(singleton=1), sync_token BLOB,
 snapshot_id TEXT, bootstrap_complete INTEGER NOT NULL DEFAULT 0,
 visibility_rev INTEGER NOT NULL, generation INTEGER NOT NULL, verified_ms INTEGER NOT NULL,
 badge INTEGER NOT NULL DEFAULT 0 CHECK(badge>=0), unread_threads INTEGER NOT NULL DEFAULT 0 CHECK(unread_threads>=0),
 request_unread INTEGER NOT NULL DEFAULT 0 CHECK(request_unread>=0), counter_rev INTEGER NOT NULL DEFAULT 0);
CREATE TABLE sync_batch(
 stream TEXT PRIMARY KEY CHECK(stream IN ('delta','bootstrap')), batch_id TEXT NOT NULL,
 generation INTEGER NOT NULL, base_token BLOB, next_cursor BLOB NOT NULL, started_ms INTEGER NOT NULL);
CREATE TABLE suppressed_thread(
 room TEXT PRIMARY KEY, projection_rev INTEGER NOT NULL, reason TEXT NOT NULL, purge_after_ms INTEGER NOT NULL);
CREATE TABLE thread(
 room TEXT PRIMARY KEY, type TEXT NOT NULL CHECK(type IN ('destination','team','direct')),
 folder TEXT NOT NULL CHECK(folder IN ('main','requests')), listed INTEGER NOT NULL DEFAULT 0,
 pinned INTEGER NOT NULL DEFAULT 0, muted INTEGER NOT NULL DEFAULT 0, followed INTEGER NOT NULL DEFAULT 0,
 pref TEXT NOT NULL DEFAULT 'default' CHECK(pref IN ('default','mute','notify')),
 sort_ms INTEGER NOT NULL DEFAULT 0, latest_id TEXT, latest_seq INTEGER NOT NULL DEFAULT 0,
 summary BLOB, unread INTEGER NOT NULL DEFAULT 0 CHECK(unread>=0), first_unread_id TEXT,
 read_seq INTEGER NOT NULL DEFAULT 0, hidden_through INTEGER,
 thread_rev INTEGER NOT NULL DEFAULT 0, projection_rev INTEGER NOT NULL DEFAULT 0,
 visibility_rev INTEGER NOT NULL, membership_epoch INTEGER NOT NULL DEFAULT 0,
 generation INTEGER NOT NULL, access_state TEXT NOT NULL CHECK(access_state IN ('valid','locked','revoked')),
 valid_until_ms INTEGER NOT NULL, next_expiry_ms INTEGER, seen_snapshot_id TEXT);
CREATE INDEX thread_order ON thread(folder,pinned DESC,sort_ms DESC,room ASC) WHERE listed=1;
CREATE INDEX thread_type_order ON thread(folder,type,pinned DESC,sort_ms DESC,room ASC) WHERE listed=1;
CREATE INDEX thread_unread_order ON thread(folder,pinned DESC,sort_ms DESC,room ASC) WHERE listed=1 AND unread>0;
CREATE TABLE service_item(
 kind TEXT PRIMARY KEY CHECK(kind IN ('plan','outing')), value BLOB NOT NULL, sort_ms INTEGER NOT NULL,
 rev INTEGER NOT NULL, valid_until_ms INTEGER NOT NULL);
CREATE TABLE room_access(
 room TEXT PRIMARY KEY REFERENCES thread ON DELETE CASCADE, room_rev INTEGER NOT NULL,
 relation_rev INTEGER, itinerary_rev INTEGER, member_rev INTEGER, boundary_rev INTEGER,
 capability_blob BLOB NOT NULL, verified_ms INTEGER NOT NULL, write_until_ms INTEGER NOT NULL);
CREATE TABLE checkpoint(
 room TEXT PRIMARY KEY REFERENCES thread ON DELETE CASCADE, scanned_seq INTEGER NOT NULL DEFAULT 0,
 target_seq INTEGER NOT NULL DEFAULT 0, visibility_rev INTEGER NOT NULL, membership_epoch INTEGER NOT NULL,
 generation INTEGER NOT NULL, verified_ms INTEGER NOT NULL,CHECK(target_seq>=scanned_seq));
CREATE TABLE history_span(
 room TEXT NOT NULL REFERENCES thread ON DELETE CASCADE, generation INTEGER NOT NULL,
 lo INTEGER NOT NULL, hi INTEGER NOT NULL, snapshot_seq INTEGER NOT NULL, reached_start INTEGER NOT NULL DEFAULT 0,
 before_cursor BLOB, cursor_expiry_ms INTEGER, PRIMARY KEY(room,generation,lo),
 CHECK(lo>=0 AND hi>=lo AND snapshot_seq>=hi));
CREATE INDEX span_end ON history_span(room,generation,hi);
CREATE TABLE message(
 local_id TEXT PRIMARY KEY, room TEXT NOT NULL REFERENCES thread ON DELETE CASCADE,
 client_id TEXT, server_id TEXT UNIQUE, publish_seq INTEGER, version INTEGER NOT NULL DEFAULT 0,
 state TEXT NOT NULL CHECK(state IN ('queued','uploading','submitting','unknown','retry','failed','published','withdrawn')),
 generation INTEGER NOT NULL, kind TEXT NOT NULL, author_id TEXT, mine INTEGER NOT NULL,
 submitted_ms INTEGER NOT NULL, published_ms INTEGER, expires_ms INTEGER, reply_to TEXT, payload BLOB,
 UNIQUE(room,client_id), UNIQUE(room,publish_seq),
 CHECK((publish_seq IS NOT NULL AND publish_seq>0 AND server_id IS NOT NULL AND state IN ('published','withdrawn'))
 OR (publish_seq IS NULL AND client_id IS NOT NULL AND state NOT IN ('published','withdrawn'))));
CREATE INDEX message_window ON message(room,generation,publish_seq DESC) WHERE publish_seq IS NOT NULL;
CREATE INDEX message_kind ON message(room,generation,kind,publish_seq DESC) WHERE publish_seq IS NOT NULL;
CREATE INDEX message_pending ON message(room,submitted_ms,local_id) WHERE publish_seq IS NULL;
CREATE INDEX message_reply ON message(room,reply_to) WHERE reply_to IS NOT NULL;
CREATE INDEX message_expiry ON message(expires_ms) WHERE expires_ms IS NOT NULL;
CREATE TABLE tombstone(
 room TEXT NOT NULL REFERENCES thread ON DELETE CASCADE, server_id TEXT NOT NULL,
 version INTEGER NOT NULL, removed_seq INTEGER NOT NULL, reason TEXT NOT NULL, purge_after_ms INTEGER NOT NULL,
 PRIMARY KEY(room,server_id));
CREATE INDEX tombstone_purge ON tombstone(purge_after_ms);
CREATE TABLE draft(
 room TEXT NOT NULL REFERENCES thread ON DELETE CASCADE, slot TEXT NOT NULL,
 edit_version INTEGER NOT NULL, content BLOB NOT NULL, edited_ms INTEGER NOT NULL, PRIMARY KEY(room,slot));
CREATE TABLE image_draft(
 room TEXT PRIMARY KEY REFERENCES thread ON DELETE CASCADE, selection TEXT UNIQUE NOT NULL,
 info BLOB NOT NULL, file_ref TEXT NOT NULL, expires_ms INTEGER NOT NULL);
CREATE TABLE reading_anchor(
 room TEXT NOT NULL REFERENCES thread ON DELETE CASCADE, surface TEXT NOT NULL, generation INTEGER NOT NULL,
 local_id TEXT, anchor_seq INTEGER, offset_pt REAL NOT NULL DEFAULT 0, was_at_end INTEGER NOT NULL,
 layout_key TEXT NOT NULL, saved_ms INTEGER NOT NULL, PRIMARY KEY(room,surface));
CREATE TABLE outbox(
 client_id TEXT PRIMARY KEY, local_id TEXT UNIQUE NOT NULL REFERENCES message(local_id) ON DELETE RESTRICT,
 room TEXT NOT NULL REFERENCES thread ON DELETE RESTRICT, request_blob BLOB NOT NULL, request_digest TEXT NOT NULL,
 phase TEXT NOT NULL, retry_count INTEGER NOT NULL DEFAULT 0, next_ms INTEGER NOT NULL, lease_until_ms INTEGER,
 lease_owner TEXT, generation INTEGER NOT NULL, error_code TEXT, created_ms INTEGER NOT NULL);
CREATE INDEX due_outbox ON outbox(phase,next_ms,lease_until_ms);
CREATE INDEX room_outbox ON outbox(room,created_ms);
CREATE TABLE transfer(
 client_media_id TEXT PRIMARY KEY, client_id TEXT UNIQUE NOT NULL REFERENCES outbox ON DELETE CASCADE,
 media_id TEXT UNIQUE, file_ref TEXT NOT NULL, sha256 TEXT NOT NULL, byte_count INTEGER NOT NULL,
 state TEXT NOT NULL, task_id INTEGER, task_generation INTEGER NOT NULL DEFAULT 0, etag TEXT);
CREATE TABLE pending_read(
 room TEXT PRIMARY KEY REFERENCES thread ON DELETE CASCADE, target_seq INTEGER NOT NULL,
 request_id TEXT NOT NULL, next_ms INTEGER NOT NULL, generation INTEGER NOT NULL);
CREATE TABLE media_cache(
 room TEXT NOT NULL REFERENCES thread ON DELETE CASCADE, media_id TEXT NOT NULL,
 variant TEXT NOT NULL CHECK(variant IN ('thumb','display')), resource_rev TEXT NOT NULL, generation INTEGER NOT NULL,
 server_id TEXT NOT NULL, file_ref TEXT UNIQUE NOT NULL, byte_count INTEGER NOT NULL,
 valid_until_ms INTEGER NOT NULL, expires_ms INTEGER NOT NULL, last_access_ms INTEGER NOT NULL,
 PRIMARY KEY(room,media_id,variant,resource_rev,generation));
CREATE INDEX media_owner ON media_cache(room,server_id);
CREATE INDEX media_lru ON media_cache(variant,last_access_ms);
CREATE INDEX media_expiry ON media_cache(expires_ms);
CREATE TABLE entity_cache(
 scope TEXT NOT NULL, kind TEXT NOT NULL, entity_id TEXT NOT NULL, rev TEXT NOT NULL,
 visibility_rev INTEGER NOT NULL, value BLOB NOT NULL, valid_until_ms INTEGER NOT NULL,
 PRIMARY KEY(scope,kind,entity_id));
CREATE INDEX entity_expiry ON entity_cache(valid_until_ms);
CREATE TABLE file_gc(
 file_ref TEXT PRIMARY KEY, queued_ms INTEGER NOT NULL, retry_at_ms INTEGER NOT NULL, attempts INTEGER NOT NULL DEFAULT 0);
CREATE INDEX file_gc_due ON file_gc(retry_at_ms);
PRAGMA user_version=1;
COMMIT;
