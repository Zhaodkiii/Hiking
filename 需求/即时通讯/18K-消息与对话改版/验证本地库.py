"""仅在临时目录新建合成 SQLite 数据库。仅用 Python 标准库，无网络访问。"""
import sqlite3
from pathlib import Path
from tempfile import TemporaryDirectory

DDL = Path(__file__).with_name("本地库参考.sql").read_text(encoding="utf-8")


def require(value, reason):
    if not value:
        raise AssertionError(reason)


def check():
    with TemporaryDirectory(prefix="hiking-im-synthetic-") as directory:
        path = Path(directory) / "fixture.sqlite"
        db = sqlite3.connect(path)
        db.executescript(DDL)
        require(db.execute("PRAGMA journal_mode").fetchone()[0] == "wal", "WAL")
        require(db.execute("PRAGMA foreign_keys").fetchone()[0] == 1, "foreign keys")
        count = db.execute("select count(*) from sqlite_master where type='table'").fetchone()[0]
        print("SQLite", sqlite3.sqlite_version, "tables", count)
        with db:
            db.executemany("""INSERT INTO thread
                (room,type,folder,listed,pinned,sort_ms,visibility_rev,generation,access_state,valid_until_ms)
                VALUES(?,'destination','main',1,?,?,1,1,'valid',9999999999999)""",
                (("r"+str(i), int(i%71 == 0), i//2) for i in range(1000)))
            db.execute("INSERT INTO checkpoint VALUES('r0',100000,100000,1,0,1,0)")
            db.executemany("""INSERT INTO message
                (local_id,room,server_id,publish_seq,version,state,generation,kind,mine,submitted_ms)
                VALUES(?,'r0',?,?,1,'published',1,'text',0,?)""",
                (("l"+str(i),"s"+str(i),i,i) for i in range(1,100001)))
        queries = [
            ("thread_order", """SELECT room FROM thread WHERE listed=1 AND folder='main'
             ORDER BY pinned DESC, sort_ms DESC, room ASC LIMIT 20"""),
            ("message_window", """SELECT publish_seq FROM message WHERE room='r0' AND generation=1
             AND publish_seq IS NOT NULL AND publish_seq<99000 AND (expires_ms IS NULL OR expires_ms>1)
             ORDER BY publish_seq DESC LIMIT 30""")]
        for name, sql in queries:
            plan = " ".join(row[-1] for row in db.execute("EXPLAIN QUERY PLAN "+sql))
            print(name, plan)
            require(name in plan and "TEMP B-TREE" not in plan, name)
        require(len(db.execute(queries[0][1]).fetchall())==20,"inbox")
        require([r[0] for r in db.execute(queries[1][1])]==list(range(98999,98969,-1)), "history")
        with db:
            db.execute("""INSERT INTO message(local_id,room,client_id,state,generation,kind,mine,submitted_ms)
                          VALUES('m','r0','c','queued',1,'text',1,100001)""")
            db.execute("""INSERT INTO outbox(client_id,local_id,room,request_blob,request_digest,phase,next_ms,generation,created_ms)
                          VALUES('c','m','r0',X'00','fixture','queued',0,1,0)""")
        for sql in ["UPDATE message SET client_id='c' WHERE local_id='l1'",
                    "UPDATE message SET publish_seq=1 WHERE local_id='l2'",
                    "UPDATE message SET server_id='s1' WHERE local_id='l2'",
                    "DELETE FROM message WHERE local_id='m'"]:
            try:
                with db:
                    db.execute(sql)
            except sqlite3.IntegrityError:
                continue
            raise AssertionError("constraint missing")
        db.execute("BEGIN IMMEDIATE")
        db.execute("DELETE FROM outbox WHERE client_id='c'")
        db.execute("""UPDATE message SET state='published',server_id='s100001',
                      version=1,publish_seq=100001 WHERE local_id='m'""")
        db.execute("UPDATE checkpoint SET scanned_seq=100001,target_seq=100001 WHERE room='r0'")
        db.close()  # 模拟提交前退出，SQLite 未提交事务应回滚
        db=sqlite3.connect(path)
        db.execute("PRAGMA foreign_keys=ON")
        require(db.execute("SELECT scanned_seq FROM checkpoint").fetchone()==(100000,), "checkpoint rollback")
        require(db.execute("SELECT phase FROM outbox").fetchone()==("queued",), "intent rollback")
        require(db.execute("SELECT state FROM message WHERE local_id='m'").fetchone()==("queued",), "bubble rollback")
        with db:
            db.execute("INSERT INTO draft VALUES('r0','body',2,X'00',0)")
            db.execute("DELETE FROM draft WHERE room='r0' AND slot='body' AND edit_version=1")
            db.execute("INSERT INTO history_span(room,generation,lo,hi,snapshot_seq) VALUES('r0',1,1,100000,100000)")
            db.execute("DELETE FROM media_cache")
        require(db.execute("SELECT edit_version FROM draft").fetchone()==(2,), "draft version")
        require(db.execute("SELECT COUNT(*) FROM message").fetchone()==(100001,), "retained history")
        require(db.execute("PRAGMA foreign_key_check").fetchall()==[], "references")
        require(db.execute("PRAGMA quick_check").fetchone()==("ok",), "database")
        db.close()
        print("PASS: synthetic schema, plans, keyset, unique IDs, foreign keys, rollback, draft guard")


if __name__ == "__main__":
    check()

