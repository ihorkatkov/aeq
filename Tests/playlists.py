"""Synthetic legacy store and ephemeral loopback server. No user library or playback."""
import concurrent.futures
import contextlib
import http.client
import json
import os
from pathlib import Path
import secrets
import sqlite3
import subprocess
import sys
import tempfile
import threading
import uuid
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Server"))
import library

token = secrets.token_hex(32)
base = "/v1/playlists"
ids = [str(n) * 64 for n in range(6)]
a, b, c, d, e, f = ids


def request(method="GET", path=base, body=None, status=200, auth=token):
    with contextlib.closing(http.client.HTTPConnection(*server.server_address, timeout=5)) as conn:
        conn.request(method, path, None if body is None else json.dumps(body),
                     {"Authorization": "Bearer " + auth} if auth else {})
        response = conn.getresponse()
        value = json.loads(response.read())
        assert response.getheader("Access-Control-Allow-Origin") is None
        if status is None:
            return response.status
        assert response.status == status, (method, path, status, response.status, value)
        return value


def agent(mcp, action, error=None, prefix="playlist_", **args):
    command = [sys.executable, ROOT / "Agent/aeq.py"]
    message = None
    if mcp:
        command.append("mcp")
        message = json.dumps(dict(jsonrpc="2.0", id=1, method="tools/call",
                                  params=dict(name="aeq_" + prefix + action, arguments=args))) + "\n"
    else:
        command.append(prefix + action)
        for key, value in args.items():
            command.append("--" + key)
            command.extend(map(str, value if isinstance(value, list) else [value]))
    result = subprocess.run(command, input=message, env=env, text=True, capture_output=True, timeout=10)
    assert token not in result.stdout + result.stderr
    if error:
        if mcp:
            failure = json.loads(result.stdout)["result"]
            assert failure["isError"] and error in failure["content"][0]["text"]
        else:
            assert result.returncode and error in result.stderr
        return
    assert result.returncode == 0, result.stderr
    value = json.loads(result.stdout)
    if mcp:
        assert not value["result"].get("isError"), value
        value = json.loads(value["result"]["content"][0]["text"])
    return value


def concurrent_edits(path, changes):
    # Hold a writer until both HTTP handlers have reached BEGIN IMMEDIATE.
    original = library.database
    arrived = threading.Barrier(3)

    @contextlib.contextmanager
    def observed(folder):
        with original(folder) as db:
            def trace(statement):
                if statement == "BEGIN IMMEDIATE":
                    arrived.wait(timeout=4)
            db.set_trace_callback(trace)
            yield db

    with concurrent.futures.ThreadPoolExecutor(2) as pool, patch.object(library, "database", observed):
        with original(root) as db:
            db.execute("BEGIN IMMEDIATE")
            futures = [pool.submit(request, "PATCH", path, change, None) for change in changes]
            arrived.wait(timeout=4)
        return sorted(f.result() for f in futures)


def profiles():
    collection = "/v1/headphone-profiles"
    path = collection + "/aventho-deep"
    for method in ("GET", "PUT", "PATCH", "DELETE"):
        request(method, path, auth=None, status=401)
        request(method, collection + "/deep", status=404)
    request(path=collection, auth="wrong", status=401)
    assert request(path=collection) == {"profiles": {}}
    request(path=path, status=404)
    values = dict(bass=4.25, presence=-2.5, air=.375, width=1.125,
                  crossfeed=.45, space=.8, boost=.15, gain=-3.125)
    track = "/tracks/" + a
    patch_path = track + "/presets/flat"
    for bad in [{}, {"boost": True}, {"gain": None}, {"bass": float("nan")}, {"bad": 1}] + [
            {field: value} for field, (lo, hi) in library.LIMITS.items() for value in (lo-.01, hi+.01)]:
        request("PUT", path, bad, 400)
        request("PATCH", patch_path, dict(bad, revision=4), 400)
    for rev in (True, -1, None, "1"):
        request("PATCH", path, dict(values, expectedRevision=rev), 400)
    edited = request("PATCH", patch_path, dict(values, revision=4))
    assert edited == request(path=track) and edited["presets"]["flat"]["values"] == values
    request("PATCH", patch_path, dict(values, revision=4), 409)
    profile = request("PUT", path, dict(values, expectedRevision=0))
    assert profile == dict(values, headphone="aventho-deep", revision=1, updatedAt=profile["updatedAt"])
    assert request(path=collection) == {"profiles": {"aventho-deep": profile}}
    for method in ("PUT", "PATCH", "DELETE"):
        body = {} if method == "DELETE" else values
        assert request(method, path, dict(body, expectedRevision=0), 409) == {"current": profile}
    changed = request("PATCH", path, {"gain": -7})
    assert changed == dict(profile, gain=-7, revision=2, updatedAt=changed["updatedAt"])
    library.initialize(root)
    assert changed == request(path=path)
    assert concurrent_edits(path, [dict(boost=v, expectedRevision=2) for v in (.2, .4)]) == [200, 409]
    assert request("DELETE", path, {"expectedRevision": 3}) == {"headphone": "aventho-deep", "deleted": True}
    reset = request(path=path, status=404)
    assert reset["revision"] == 4
    for stale in (0, 1, 3):
        assert request("PATCH", path, dict(values, expectedRevision=stale), 409) == {"current": None}
    assert request("PUT", path, dict(gain=-5, expectedRevision=reset["revision"]))["revision"] == 5
    request("DELETE", path)
    assert request(path=track) == edited
    baseline = dict.fromkeys(values, 0)
    baseline["width"] = 1
    restored = request("PATCH", patch_path, dict(baseline, revision=5))
    assert restored["presets"]["flat"]["values"] == restored["presets"]["flat"]["baseline"] == baseline
    for mcp, key in enumerate(("flat", "aventho", "airpods", "sony")):
        args = dict(prefix="headphone_", headphone=key)
        result = agent(mcp % 2, "set", **args, expectedRevision=0, bass=1)
        assert result["width"] == 1 and result["revision"] == 1
        assert agent(mcp % 2, "get", **args) == result
        agent(mcp % 2, "set", **args, expectedRevision=0, bass=2, error="409")
        assert agent(mcp % 2, "reset", **args, expectedRevision=1)["deleted"]
    assert request(path=collection) == {"profiles": {}}


def track_alias():
    path = "/v1/tracks/" + a + "/profile"
    legacy = "/tracks/" + a
    values = dict(bass=4.125, presence=-1.375, air=.875, width=1.125,
                  crossfeed=.45, space=.25, boost=.5, gain=-7.25)
    for auth in (None, "bad"):
        request(path=path, auth=auth, status=401)
        request("PATCH", path, dict(values, revision=6), auth=auth, status=401)
    for query in ("?headphone=", "?headphone=unknown", "?headphone=flat&headphone=sony", "?typo=sony"):
        request(path=path+query, status=400)
        request("PATCH", path+query, dict(values, revision=6), status=400)
    request(path="/v1/tracks/" + "f"*64 + "/profile", status=404)
    for bad in (values, dict(values, revision=True), dict(values, revision=6, expectedRevision=6),
                dict(revision=6, boost=1.01), dict(revision=6, headphone="unknown", gain=-1)):
        request("PATCH", path, bad, status=400)
    request("PATCH", path+"?headphone=sony", dict(values, revision=6, headphone="flat"), status=400)
    flat = request(path=path)
    assert flat["headphone"] == "flat" and flat["revision"] == 6 and flat["trackId"] == a
    saved = request("PATCH", path, dict(values, revision=6))
    assert saved == {**request(path=legacy), **request(path=path)}
    saved = request(path=path)
    assert saved == dict(flat, **values, revision=7, updatedAt=saved["updatedAt"])
    assert request(path=legacy)["presets"]["flat"]["values"] == values
    assert request("PATCH", path, dict(values, revision=6), 409) == {"current": saved}
    with library.database(root) as db:
        db.executemany("INSERT INTO presets(track,profile,baseline) VALUES(?,?,?)",
                       [(a, name, json.dumps(values)) for name in library.PROFILES if name != "flat"])
    for key, name in [("aventho", "clarity"), ("aventho-deep", "deep"), ("sony", "sony"), ("airpods", "airpods")]:
        selected = path + "?headphone=" + key
        current = request(path=selected)
        assert current["revision"] == 0 and current["headphone"] == key
        changed = request("PATCH", path, dict(headphone=key, expectedRevision=0, width=.875))
        assert changed == {**request(path=legacy), **request(path=selected)}
        assert request(path=selected) == dict(current, width=.875, revision=1, active=True, overridden=True,
                                                       updatedAt=changed["updatedAt"])
        prior = request("PATCH", legacy+"/presets/"+name, dict(revision=1, gain=-1))
        assert prior["presets"][name]["values"] == dict(values, width=.875, gain=-1)
        assert request(path=selected)["gain"] == -1
        assert concurrent_edits(selected, [dict(revision=2, air=x) for x in (2, 3)]) == [200, 409]
    assert request(path=path) == saved
    assert request(path="/v1/headphone-profiles") == {"profiles": {}}
    print("PASS authenticated GET/PATCH /v1/tracks/<id>/profile, eight fields, legacy readback and conflicts")


def exercise():
    for method in ("GET", "POST", "PATCH", "DELETE"):
        request(method, auth=None, status=401)
        request(method, auth="wrong", status=401)
    assert request() == {"playlists": []}
    for bad in ({}, {"name": " "}, {"name": "x"*121}, {"name": 1},
                {"name": "x", "trackIds": ["bad"]}, {"name": "x", "trackIds": ["a"*64]}):
        request("POST", body=bad, status=400)
    first = request("POST", body=dict(name="  Mix  ", trackIds=[a, b, b, c, d, e, f]), status=201)
    path = base + "/" + first["id"]
    uuid.UUID(first["id"])
    assert first == request(path=path)
    request(path="/v1/tracks", auth=None, status=401)
    listing = request(path="/v1/tracks")
    assert listing == request(path="/tracks") and len(listing) == len(ids)
    assert request(path="/v1/tracks?q=composer") == [listing[0]]
    for row in (listing[0], request(path="/tracks/" + a), first["tracks"][0]):
        assert (row["albumArtist"], row["discNumber"], row["trackNumber"]) == ("Composer", 2, 3)
    assert first["name"] == "Mix" and first["revision"] == 1
    assert first["artworkTrackIds"] == [b, c, d, e] and first["totalDuration"] == 10.5
    assert first["trackCount"] == 7 and first["trackIds"] == [a, b, b, c, d, e, f]
    assert request()["playlists"] == [{k: v for k, v in first.items() if k != "tracks"}]
    second = request("POST", body=dict(name="Alpha"), status=201)
    assert request()["playlists"][0]["id"] == second["id"]
    for bad in ({"removePositions": [-1]}, {"removePositions": [True]}, {"removePositions": [7]},
                {"trackIds": [], "addTrackIds": [a]}, {"name": "Lost", "addTrackIds": ["a"*64]},
                {"expectedRevision": True, "name": "Bad"}, {"trackIds": [None]}, {"extra": 1}):
        request("PATCH", path, bad, 400)
    assert request(path=path) == first
    changed = request("PATCH", path, dict(name="New", expectedRevision=1, removePositions=[2, 4],
                                          removeTrackIds=[e], addTrackIds=[c, c]))
    assert changed["trackIds"] == [a, b, c, f, c, c] and changed["revision"] == 2
    assert changed["tracks"][1]["addedAt"] == first["tracks"][1]["addedAt"]
    assert request()["playlists"][0]["name"] == "New"
    for method in ("PATCH", "DELETE"):
        assert request(method, path, {"expectedRevision": 1}, 409)["current"] == changed
    assert request("PATCH", path, {"removeTrackIds": [c]})["trackIds"] == [a, b, f]
    replaced = request("PATCH", path, {"trackIds": [b, a, b, c, b]})
    assert replaced["revision"] == 4
    assert concurrent_edits(path, [dict(name=name, expectedRevision=4) for name in ("One", "Two")]) == [200, 409]
    with library.database(root) as lock:
        lock.execute("BEGIN IMMEDIATE")
        library.initialize(root)
        agent(False, "create", error="503", name="Late")
    assert len(request()["playlists"]) == 2
    library.initialize(root)
    with library.database(root) as db:
        db.execute("DELETE FROM tracks WHERE id=?", (b,))
        assert db.execute("SELECT position,track_id FROM playlist_tracks ORDER BY position").fetchall() == [
            (0, a), (1, c)]
        assert not db.execute("PRAGMA foreign_key_check").fetchall()
    after = request(path=path)
    assert after["revision"] == 6 and after["trackIds"] == [a, c]
    assert request(path=base + "/" + second["id"]) == second
    assert concurrent_edits(path, [dict(addTrackIds=[v]) for v in (d, e)]) == [200, 200]
    appended = request(path=path)
    assert appended["revision"] == 8 and sorted(appended["trackIds"]) == [a, c, d, e]
    request("DELETE", path)
    for method in ("GET", "PATCH", "DELETE"):
        request(method, path, status=404)
    with library.database(root) as db:
        assert not db.execute("SELECT * FROM playlist_tracks").fetchall()
        assert db.execute("SELECT count(*) FROM tracks").fetchone()[0] == 5
    for mcp in (True, False):
        item = agent(mcp, "create", name="Night", trackIds=[a])
        key = item["id"]
        assert agent(mcp, "list")["playlists"][0]["id"] == key
        assert agent(mcp, "add", id=key, trackIds=[c, c], expectedRevision=1)["trackIds"] == [a, c, c]
        agent(mcp, "remove", error="409", id=key, positions=[1], expectedRevision=1)
        agent(mcp, "delete", error="409", id=key, expectedRevision=1)
        for action, args in (("add", dict(trackIds=[a])), ("remove", dict(positions=[0])),
                             ("rename", dict(name="Changed")), ("delete", {})):
            agent(mcp, action, error="Invalid library fields" if mcp else "Invalid arguments",
                  id=key, **args)
        unchanged = request(path=base + "/" + key)
        assert unchanged["revision"] == 2 and unchanged["trackIds"] == [a, c, c]
        assert agent(mcp, "remove", id=key, positions=[1], trackIds=[a], expectedRevision=2)["trackIds"] == [c]
        assert agent(mcp, "rename", id=key, name="Day", expectedRevision=3)["name"] == "Day"
        assert agent(mcp, "delete", id=key, expectedRevision=4)["deleted"]

        attempts = []

        class DropReply(library.API):
            def reply(self, status, data):
                # The actual handler commits before this point. Close without response bytes.
                attempts.append(status)
                self.close_connection = True

        with patch.object(server, "RequestHandlerClass", DropReply):
            agent(mcp, "create", name="Dropped", error="Playlist change unconfirmed. "
                  "Reload playlists before editing. Do not retry.")
        assert attempts == [201]
        attempts.clear()
        absent = agent(mcp, "get", prefix="headphone_", headphone="sony")
        assert absent["saved"] is False
        with patch.object(server, "RequestHandlerClass", DropReply):
            agent(mcp, "set", prefix="headphone_", headphone="sony", expectedRevision=absent["revision"], bass=2,
                  error="Headphone change unconfirmed. Reload profiles before editing. Do not retry.")
        assert attempts == [200]
        headphone = "/v1/headphone-profiles/sony"
        assert request(path=headphone)["bass"] == 2
        request("DELETE", headphone)
        committed = [p for p in request()["playlists"] if p["name"] == "Dropped"]
        assert len(committed) == 1
        request("DELETE", base + "/" + committed[0]["id"])

        class Gateway(library.API):
            def do_POST(self):
                self.reply(504 if mcp else 502, {})

        with patch.object(server, "RequestHandlerClass", Gateway):
            agent(mcp, "create", name="Gateway", error="Playlist change unconfirmed. "
                  "Reload playlists before editing. Do not retry.")


with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    with contextlib.closing(sqlite3.connect(root / "library.sqlite")) as db, db:
        db.execute("CREATE TABLE tracks(id TEXT PRIMARY KEY,title,artist,album,ext,metadata,artwork)")
        db.execute("""CREATE TABLE presets(track TEXT, profile TEXT, baseline TEXT, override TEXT,
                      revision INTEGER DEFAULT 0, updated TEXT, PRIMARY KEY(track, profile))""")
        preset = (a, "flat", json.dumps(dict.fromkeys(library.LIMITS, 0) | {"width": 1}), '{"gain":-2}', 4, "2026-01-01")
        db.execute("INSERT INTO presets VALUES(?,?,?,?,?,?)", preset)
        db.executemany("INSERT INTO tracks VALUES(?,'Title','Artist','Album','wav',?,?)",
                       [(v, json.dumps(dict(duration=1.5, analysis=dict(lufs=-14, lra=4),
                                            tags=dict(album_artist="Composer", disc="2", track="3/12")
                                            if v == a else {})), b"cover" if v != a else None) for v in ids])
    library.initialize(root)
    with library.database(root) as db:
        db.execute("DROP TABLE headphone_profiles")
        db.execute("DROP TABLE headphone_resets")
        db.execute("PRAGMA user_version=1")
    library.initialize(root)
    library.initialize(root)
    with library.database(root) as db:
        assert db.execute("SELECT * FROM presets").fetchall() == [preset + (1,)]
        assert db.execute("PRAGMA user_version").fetchone() == (3,)
        assert db.execute("PRAGMA foreign_keys").fetchone() == (1,)
    with library.service(root, token, port=0) as server:
        env = dict(os.environ, HOME=directory, AEQ_LIBRARY_TOKEN=token,
                   AEQ_LIBRARY_URL="http://127.0.0.1:" + str(server.server_port))
        thread = threading.Thread(target=server.serve_forever)
        thread.start()
        try:
            profiles()
            track_alias()
            sony = "/tracks/" + a + "/presets/sony"
            profile = "/v1/tracks/" + a + "/profile?headphone=sony"
            # Each request opens a fresh connection, including both concurrent clients.
            for bad in ("?revision=", "?revision=-1", "?revision=2&revision=2"):
                request("DELETE", sony + bad, status=400)
            for bad in ({"revision": None}, {"revision": True}, {"gain": 0}, {"expectedRevision": 3}):
                request("DELETE", sony + "?revision=3", bad, 400)
            request("DELETE", sony, auth=None, status=401)
            with concurrent.futures.ThreadPoolExecutor(2) as pool:
                results = [pool.submit(request, "DELETE", profile + "&expectedRevision=3", None, None),
                           pool.submit(request, "PATCH", sony, dict(revision=3, boost=.9), None)]
                assert sorted(f.result() for f in results) == [200, 409]
            state = request(path=profile)
            assert state["revision"] == 4
            cleared = request("DELETE", sony, dict(expectedRevision=4))
            assert cleared["deleted"] and not cleared["active"] and not cleared["overridden"]
            assert cleared["revision"] == 4 + state["active"]
            assert request("DELETE", profile) == cleared
            exercise()
        finally:
            server.shutdown()
            thread.join()
    library.initialize(root)
    with library.service(root, token, port=0) as server:
        thread = threading.Thread(target=server.serve_forever)
        thread.start()
        try:
            current = request(path=profile)
            record = request(path="/tracks/" + a)
            assert dict(record, **current, deleted=True) == cleared
            assert "sony" not in record["overrides"]
            conflict = {"error": "revision_conflict", "current": record}
            row = request(path=sony)
            assert row["values"] == row["baseline"] and not row["active"]
            assert not request(path="/tracks/" + a)["presets"]["sony"]["overridden"]
            assert "sony" not in request(path="/tracks")[0]["overrides"]
            assert request("PATCH", sony, dict(revision=3, gain=-4), 409) == conflict
            assert request("DELETE", profile, dict(revision=3), 409) == conflict
            rev = current["revision"]
            saved = request("PATCH", profile + "&revision=" + str(rev), dict(boost=.8))
            assert saved["active"] and saved["overridden"] and saved["revision"] == rev + 1
            for endpoint in (profile, sony):
                assert request("DELETE", endpoint, status=409) == {
                    "error": "revision_conflict", "current": request(path="/tracks/" + a)}
            assert request("DELETE", sony + "?revision=" + str(rev), status=409) == {
                "error": "revision_conflict", "current": request(path="/tracks/" + a)}
            assert {**request(path="/tracks/" + a), **request(path=profile)} == saved
            cleared = request("DELETE", profile, dict(expectedRevision=rev + 1))
            assert cleared["revision"] == rev + 2
            assert cleared == {**request(path="/tracks/" + a), **request(path=profile), "deleted": True}
            for endpoint, separator in [(sony, "?"), (profile, "&")]:
                rev = cleared["revision"]
                assert request("DELETE", endpoint + separator + "expectedRevision=" + str(rev)) == cleared
                patch = request("PATCH", sony, dict(expectedRevision=rev, space=.25))
                assert patch["presets"]["sony"]["active"] and "sony" in patch["overrides"]
                cleared = request("DELETE", endpoint + separator + "expectedRevision=" + str(rev + 1))
                assert cleared == {**request(path="/tracks/" + a), **request(path=profile), "deleted": True}
                assert cleared["revision"] == rev + 2 and cleared["headphone"] == "sony"
                assert not cleared["presets"]["sony"]["active"] and "sony" not in cleared["overrides"]
                assert request("DELETE", endpoint, dict(revision=rev + 1), 409) == {
                    "error": "revision_conflict", "current": request(path="/tracks/" + a)}
            with library.database(root) as db:
                db.execute("UPDATE presets SET override=baseline,revision=revision+1 WHERE track=? AND profile='sony'", (a,))
            assert request(path=profile)["active"]
            assert "sony" in request(path="/tracks/" + a)["overrides"]
            print("PASS two clients, atomic clear, exact inactive record, restart, redelete and resave")
        finally:
            server.shutdown()
            thread.join()
print("PASS two-tier EQ, headphone and playlist migration, REST, concurrent edits, cascade, CLI and MCP")
