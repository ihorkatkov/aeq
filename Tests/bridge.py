"""Run after check-apple.sh. Real Debug app + isolated route, no live capture."""
import json
import os
from pathlib import Path
import select
import subprocess as sp
import sys
import tempfile
import time
import uuid

app = Path(".build/Check/Build/Products/Debug/AEQ.app/Contents/MacOS/AEQ")
binary = app.with_suffix(".debug.dylib")
if b"PASS Flat, delayed start" not in (binary if binary.exists() else app).read_bytes():
    sys.exit("Missing offscreen harness. Rebuild Debug first.")
agent = [sys.executable, "Agent/aeq.py"]


def cli(*args):
    return sp.run([*agent, *args], env=env, text=True, capture_output=True, timeout=7)


def rpc(method, **params):
    req = dict(jsonrpc="2.0", method=method, id=1, params=params)
    print(json.dumps(req), file=server.stdin, flush=True)
    assert select.select([server.stdout], [], [], 7)[0]
    return json.loads(server.stdout.readline())["result"]


def check(transport, active=True, source="System"):
    def call(op, **args):
        if transport == "CLI":
            flags = []
            for key, value in args.items():
                flags.extend(["--" + key, ("on" if value else "off") if key == "original" else str(value)])
            response = cli(op, *flags)
            assert response.returncode == 0, response.stderr
            return json.loads(response.stdout)
        result = rpc("tools/call", name="aeq_" + op, arguments=args)
        assert not result.get("isError"), result
        return json.loads(result["content"][0]["text"])

    start = call("status")
    assert start["source"] == source
    assert start["active"] is active and start["current"] == start["saved"] and not start["bypass"]
    trial = call("preview", revision=start["revision"], presence=0.75, space=0.65, boost=0.35)
    assert trial["current"] == dict(start["saved"], presence=0.75, space=0.65, boost=0.35)
    stale = cli("restore", "--revision", start["revision"])
    assert stale.returncode and "changed" in stale.stderr
    assert call("status") == trial
    state = trial
    for original in (True, False):
        state = call("compare", revision=state["revision"], original=original)
        assert state["bypass"] is original and state["current"] == trial["current"]
    restored = call("restore", revision=state["revision"])
    assert restored == dict(start, revision=restored["revision"]) == call("status")
    # Keep the active DSP writer sequence check independent of stopped-state preset recall.
    for preset in (() if active else ("airpods", "sony")):
        trial = call("preview", revision=restored["revision"], preset=preset, space=0.25)
        assert trial["current"]["preset"] == preset and trial["current"]["space"] == 0.25
        restored = call("restore", revision=trial["revision"])
        assert restored["current"] == start["saved"]
    print("PASS", source, transport, "playing" if active else "stopped", "status, +0.75 dB, stale rejection, Original, Processed, restore, readback")


def rejected(command, message=None, mode=0o600, linked=False):
    """Write directly to Swift, bypassing Python argument validation."""
    box = marker.parent / marker.read_text()
    ident = str(uuid.uuid4())
    tmp = box / (ident + ".tmp")
    request = tmp.with_suffix(".request")
    reply = tmp.with_suffix(".reply")
    tmp.write_text(json.dumps(command))
    tmp.chmod(mode)
    if linked:
        os.link(tmp, tmp.with_suffix(".copy"))
    tmp.rename(request)
    deadline = time.monotonic() + 4
    while request.exists():
        assert time.monotonic() < deadline
        time.sleep(0.02)
    if message:
        assert reply.stat().st_mode & 0o777 == 0o600
        assert message in json.loads(reply.read_text())["error"]
    else:
        assert not reply.exists()


def check_rejections():
    (home / "start").touch()
    deadline = time.monotonic() + 5
    while not (home / "ready").exists():
        assert time.monotonic() < deadline
        time.sleep(0.02)
    playing = json.loads(cli("status").stdout)
    assert playing["active"]
    base = dict(op="preview", revision=playing["revision"], patch=dict(bass=1))
    rejected(dict(base, expires=time.time()+4), mode=0o644)
    rejected(dict(base, expires=time.time()+4), linked=True)
    rejected(dict(base, expires=time.time()-1), "expired")
    rejected(dict(base, expires=time.time()+4, padding="x"*65536))
    rejected(dict(base, expires=time.time()+4, patch={}), "Supply")
    rejected(dict(base, expires=time.time()+4, patch=dict(bass=9)), "outside")
    for patch in [dict(space=1.1), dict(boost=-0.1)]:
        rejected(dict(base, expires=time.time()+4, patch=patch), "outside")
    assert json.loads(cli("status").stdout) == playing
    print("PASS Swift rejects expired, oversized, empty and out-of-range previews")


with tempfile.TemporaryDirectory(dir=".build") as directory:
    home = Path(directory).resolve()
    env = dict(os.environ, HOME=str(home))
    marker = home / "Library/Application Support/AEQ/Control/active"
    assert cli("status").returncode
    with sp.Popen([app, "--qa", home], env=env) as process:
        try:
            deadline = time.monotonic() + 10
            while not (home / "stopped").exists():
                assert process.poll() is None and time.monotonic() < deadline
                time.sleep(0.05)
            assert marker.stat().st_mode & 0o777 == 0o600
            for directory in (marker.parent, marker.parent / marker.read_text()):
                assert directory.stat().st_mode & 0o777 == 0o700
            check("CLI", active=False)
            with sp.Popen([*agent, "mcp"], env=env, text=True, stdin=sp.PIPE, stdout=sp.PIPE) as server:
                assert rpc("initialize", protocolVersion="2025-11-25")["serverInfo"]["name"] == "aeq"
                print('{"jsonrpc":"2.0","method":"notifications/initialized"}', file=server.stdin)
                assert {t["name"] for t in rpc("tools/list")["tools"]} == {
                    "aeq_status", "aeq_preview", "aeq_compare", "aeq_restore", "aeq_stream", "aeq_enhance", "aeq_playback", "aeq_library_import", "aeq_pairing"}
                check("MCP", active=False)
                check_rejections()
                check("CLI")
                check("MCP")
                (home / "sources").touch()
                (home / "done").touch()
                deadline = time.monotonic() + 5
                while not (home / "library-ready").exists():
                    assert process.poll() is None and time.monotonic() < deadline
                    time.sleep(0.05)
                check("CLI", source="Library")
                check("MCP", source="Library")
        finally:
            (home / "library-done").touch()
            (home / "start").touch()
            (home / "done").touch()
    assert process.returncode == 0 and not marker.exists() and cli("status").returncode
