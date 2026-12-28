"""Bootstrap an empty production catalog. Pipe gzip SQL over SSH."""
import sys,gzip,pymysql
from dotenv import dotenv_values
d=dotenv_values('.env')
assert d['DB_NAME']=='hiking_local' and d['DB_HOST']=='127.0.0.1'
db=pymysql.connect(host=d['DB_HOST'],user=d['DB_USER'],password=d['DB_PASSWORD'],db=d['DB_NAME'],charset='utf8mb4')
c=db.cursor()
c.execute("START TRANSACTION WITH CONSISTENT SNAPSHOT, READ ONLY")
v="(SELECT published_version_id FROM hiking_route WHERE status='published')"
u="(SELECT owner_id FROM hiking_route WHERE status='published')"
p="(SELECT id FROM hiking_destination WHERE status='published')"
tables={
'auth_user':('id IN '+u,dict(password="'!'",username="concat('catalog_',id)",last_login='NULL',email="''",first_name="''",last_name="''",is_superuser='0',is_active='0',is_staff='0')),
'hiking_routes_hikingprofile':('user_id IN '+u,{}),
'hiking_destination':("status='published'",dict(draft='NULL',created_by_id='NULL')),
'hiking_destination_alias':('destination_id IN '+p,{}),
'hiking_destination_boundary':('destination_id IN '+p,dict(operator_id='NULL')),
'hiking_route':("status='published'",{}),
'hiking_route_version':('id IN '+v,dict(source_activity_id='NULL',assignment_confirmed_by_id='NULL',source_trim="JSON_OBJECT()")),
'hiking_route_version_file':('version_id IN '+v,{}),
'hiking_routes_trackindex':('activity_id IS NULL AND version_id IN '+v,{}),
'hiking_routes_trackplace':(f'source_id IN (SELECT id FROM hiking_routes_trackindex WHERE version_id IN {v})',{}),
'map_chat_room':("type='destination' AND destination_id IN "+p,dict(last_seq='0',min_after='0',member_revision='0')),
}
out=gzip.GzipFile(fileobj=sys.stdout.buffer,mode='wb',compresslevel=3)
def emit(s):
    out.write((s+';\n').encode())
emit("SET NAMES utf8mb4; START TRANSACTION; SET FOREIGN_KEY_CHECKS=0")
for table,(where,overrides) in tables.items():
    c.execute('SHOW COLUMNS FROM '+table)
    fields=[r[0] for r in c.fetchall() if 'STORED GENERATED' not in r[5]]
    quote=lambda f:chr(96)+f+chr(96)
    names=','.join(map(quote,fields))
    expr=','.join(overrides.get(f,quote(f)) for f in fields)
    n=c.execute(f'SELECT {expr} FROM {table} WHERE {where}')
    print(table,n,file=sys.stderr)
    while rows:=c.fetchmany(25):
        emit(f'INSERT INTO {table} ({names}) VALUES '+','.join(db.escape(row) for row in rows))
emit('SET FOREIGN_KEY_CHECKS=1')
# A duplicate primary key aborts the batch if any FK is missing.
emit('CREATE TEMPORARY TABLE import_guard (ok int primary key); INSERT INTO import_guard VALUES (0)')
for table in tables:
    c.execute("SELECT column_name,referenced_table_name,referenced_column_name FROM information_schema.key_column_usage WHERE table_schema=database() AND table_name=%s AND referenced_table_name IS NOT NULL",(table,))
    for f,ref,key in c.fetchall():
        emit(f'INSERT INTO import_guard SELECT 0 FROM {table} t LEFT JOIN {ref} r ON t.{f}=r.{key} WHERE t.{f} IS NOT NULL AND r.{key} IS NULL LIMIT 1')
emit('COMMIT')
out.close()
