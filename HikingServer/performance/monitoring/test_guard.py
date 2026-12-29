from guard import alarm, run

base = {
    "cpu": 10,
    "io": 0,
    "free_mb": 680,
    "max_conn": 50,
    "Threads_connected": 2,
    "pid": "123",
    "oom": 0,
    "swap_out": 0,
}
assert alarm(base, None) is None
for key, value in {
    "cpu": 95,
    "io": 41,
    "free_mb": 199,
    "Threads_connected": 43,
    "pid": "124",
    "oom": 1,
    "swap_out": 9000,
}.items():
    assert alarm(dict(base, **{key: value}), base), key
for profile in ("load", "stress", "spike", "endurance"):
    try:
        run("production", profile)
    except SystemExit:
        continue
    raise AssertionError(profile)
print("7 alarm paths and 4 production blocks OK")
