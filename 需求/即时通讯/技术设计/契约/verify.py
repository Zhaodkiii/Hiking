"""离线校验。依赖 jsonschema 和 openapi-spec-validator。不连接业务服务。"""
import json
import re
import sqlite3
from pathlib import Path

from jsonschema import Draft202012Validator as Validator, FormatChecker
from openapi_spec_validator import validate

root = Path(__file__).resolve().parent


def load(name):
    return json.loads((root / name).read_text(encoding='utf-8'))


spec = load('openapi.json')
validate(spec)
ops = {}
for path, methods in spec['paths'].items():
    for method, operation in methods.items():
        key = operation['operationId']
        assert key not in ops
        ops[key] = path, method.upper(), operation


def check(schema, value):
    Validator({**schema, 'components': spec['components']}, format_checker=FormatChecker()).validate(value)


cases = load('http-examples.json')
for case in cases:
    path, method, op = ops[case['operation']]
    assert case['method'] == method
    match = re.fullmatch(re.sub(r'\{(\w+)\}', r'(?P<\1>[^/]+)', path), case['path'])
    assert match
    values = {**match.groupdict(), **case['params']}
    for param in op.get('parameters', []):
        key = param['name']
        if param['required'] or key in values:
            check(param['schema'], values.pop(key))
    assert not values
    if 'requestBody' in op:
        check(op['requestBody']['content']['application/json']['schema'], case['body'])
    else:
        assert case['body'] is None
    if case['operation'] == 'send':
        assert case['params']['Idempotency-Key'] == case['body']['client_message_id']
    response = op['responses'][str(case['status']) if case['status'] < 400 else 'default']
    check(response['content']['application/json']['schema'], case['response'])

ws = load('ws.schema.json')
Validator.check_schema(ws)
frames = load('ws-examples.json')
for frame in frames:
    Validator(ws, format_checker=FormatChecker()).validate(frame)

send = next(x['body'] for x in cases if x['operation'] == 'send')
negative = [dict(send, body=' '), dict(send, kind='image'), dict(send, sender_id=1),
            dict(send, kind='team_pin'), dict(send, location={'state':'attached'}),
            dict(send, presence_snapshot={'identity':'onsite'})]
for bad in negative:
    assert not Validator({'$ref':'#/components/schemas/Send','components':spec['components']}).is_valid(bad)

db = sqlite3.connect(':memory:')
db.executescript((root / 'ios.sqlite.sql').read_text())
db.execute("INSERT INTO thread(room,type,title,folder,revision,visibility_rev,permission_checked_ms) VALUES('r','team','A','main',1,1,1)")
db.execute("INSERT INTO checkpoint VALUES('r',405,1,1,1)")
db.commit()
try:
    with db:
        db.execute("UPDATE checkpoint SET scanned_seq=406")
        for local in ('one','duplicate'):
            db.execute("""INSERT INTO message(local_id,room,client_id,kind,mine,state,submitted_ms)
                          VALUES(?,'r','c','text',1,'queued',1)""", (local,))
except sqlite3.IntegrityError as exc:
    assert 'UNIQUE' in str(exc)
else:
    raise AssertionError('missing client id uniqueness')
assert db.execute('SELECT scanned_seq FROM checkpoint').fetchone() == (405,)
assert db.execute('SELECT count(*) FROM message').fetchone() == (0,)
assert not db.execute('PRAGMA foreign_key_check').fetchall()
print(f"OK {len(ops)} operations, {len(spec['components']['schemas'])} schemas, {len(cases)} HTTP examples, "
      f"{len(frames)} WS frames, {len(negative)} rejected bodies, SQLite uniqueness & rollback")

