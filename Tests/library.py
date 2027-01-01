"""Loopback only. Generate all media, credentials and database in isolation."""
import base64
import concurrent.futures
import contextlib
import hashlib
import http.client
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
import plistlib
from pathlib import Path
import secrets
import subprocess
import sys
import tempfile
import threading
import time
import uuid
import zipfile
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Server"))
import library

token = secrets.token_hex(32)


class Redirect(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        if self.path == "/tracks/" + "a" * 64 + "/audio":
            self.server.delayed = True
            time.sleep(2)
            return
        if self.path == "/tracks":
            self.send_response(302)
            self.send_header("Location", "/leak")
        else:
            if self.path == "/leak":
                self.server.followed = True
            self.send_response(200)
        self.end_headers()
        if self.path == "/tracks/" + key:
            invalid = json.loads(json.dumps(before))
            invalid["presets"]["sony"]["values"]["gain"] = 1
            self.wfile.write(json.dumps(invalid).encode())
        else:
            self.wfile.write(b"bad audio")


def request(path, data=None, auth=token, headers=None, method="GET"):
    headers = dict(headers or {})
    if auth:
        headers["Authorization"] = "Bearer " + auth
    with contextlib.closing(http.client.HTTPConnection(*server.server_address, timeout=10)) as conn:
        conn.request("PATCH" if data else method, path, json.dumps(data) if data else None, headers)
        res = conn.getresponse()
        return res.status, res.read(), res.getheader("Content-Range")


def mcp(tool, **args):
    message = dict(jsonrpc="2.0", id=1, method="tools/call",
                   params=dict(name="aeq_library_" + tool, arguments=args))
    result = subprocess.run([sys.executable, ROOT / "Agent/aeq.py", "mcp"], env=env, check=True,
                            input=json.dumps(message) + "\n", text=True, capture_output=True)
    assert token not in result.stdout + result.stderr
    return json.loads(json.loads(result.stdout)["result"]["content"][0]["text"])


(ROOT / ".build").mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(dir=ROOT / ".build") as directory:
    work = Path(directory)
    root = work / "db"
    library.initialize(root)
    private = work / "token"
    private.write_text(" \n" + token + "\r\n")
    private.chmod(0o600)
    assert library.read_token(private) == token
    link = work / "linked"
    link.symlink_to(private)
    fifo = work / "fifo"
    os.mkfifo(fifo, 0o600)
    large = work / "oversize"
    large.write_bytes(b" " * 4097)
    large.chmod(0o600)
    for invalid in [link, work / "missing", work, fifo, large]:
        try:
            library.read_token(invalid)
        except SystemExit:
            pass
        else:
            raise AssertionError("accepted unsafe token file")
    if sys.platform == "darwin":
        home = work / "home"
        state = home / ".aeq-library"
        state.mkdir(parents=True)
        os.link(private, state / "token")
        subprocess.run(["bash", ROOT / "Server/install-agent.sh", "--render-only"],
                       env=dict(os.environ, HOME=str(home)), check=True)
        raw = (home / "Library/LaunchAgents/local.aeq-library.plist").read_bytes()
        job = plistlib.loads(raw)
        assert Path(job["StandardErrorPath"]).stat().st_mode & 0o777 == 0o600
        assert job["RunAtLoad"] and job["KeepAlive"] and token.encode() not in raw
        assert job["ProgramArguments"][1:] == [str(ROOT / "Server/library.py"), "serve", "--token-file", str(state / "token")]
    command = [sys.executable, ROOT / "Server/library.py", "--root", root, "serve", "--token-file", private]
    private.chmod(0o644)
    denied = subprocess.run(command + ["--port", "0"], capture_output=True, timeout=5)
    assert denied.returncode and b"0600" in denied.stderr
    private.chmod(0o600)
    with library.service(root, token, port=0) as temporary:
        port = temporary.server_port
        temporary.server_close()
    with subprocess.Popen(command + ["--port", str(port)], env=dict(os.environ, AEQ_LIBRARY_TOKEN="invalid")) as process:
        try:
            for _ in range(100):
                try:
                    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
                    conn.request("GET", "/tracks", headers={"Authorization": "Bearer " + token})
                    assert conn.getresponse().status == 200
                    break
                except ConnectionRefusedError:
                    time.sleep(.02)
                finally:
                    conn.close()
            else:
                raise AssertionError("token-file server unavailable")
        finally:
            process.terminate()
    for codec, ext in [("flac", "flac"), ("aac", "m4a"), ("alac", "m4a"), ("libmp3lame", "mp3"), ("pcm_s16le", "wav")]:
        file = work / (codec + "." + ext)
        subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=440:duration=14" if ext == "wav" else "sine=frequency=440:duration=2",
                        "-metadata", "title=Fixture", "-metadata", "artist=Test", "-c:a", codec, file], check=True)
        key = library.ingest(root, file)
        with patch.object(library, "analyze", side_effect=AssertionError):
            assert library.ingest(root, file) == key
    raw = file.read_bytes()
    assert hashlib.sha256(raw).hexdigest() == key
    loud = work / "loud.wav"
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "sine=d=2", "-af", "volume=6", loud], check=True)
    with library.database(root) as db:
        strong = library.detail(db, library.ingest(root, loud))
    assert -11 < strong["presets"]["flat"]["values"]["gain"] < -8
    for level, peak, expected in [(-32, 0, -1), (12, -3, -24), (-32, -4, 0)]:
        assert library.baseline(dict(strong["analysis"], lufs=level, truePeak=peak), "sony")["gain"] == expected
    cover = work / "cover.jpg"
    tagged = work / "art.mp3"
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=blue:s=64x64",
                    "-frames:v", "1", cover], check=True)
    subprocess.run(["ffmpeg", "-v", "error", "-i", file, "-i", cover, "-map", "0:a", "-map", "1:v",
                    "-c:v", "copy", "-disposition:v", "attached_pic", "-metadata", "title=Artwork", tagged], check=True)
    # Remove the sidecar so embedded extraction cannot silently pass via fallback.
    cover.rename(work / "sample.jpg")
    artwork = library.ingest(root, tagged)
    for ext in ("flac", "m4a"):
        attached = work / ("embedded." + ext)
        subprocess.run(["ffmpeg", "-v", "error", "-i", file, "-i", work / "sample.jpg",
                        "-map", "0:a", "-map", "1:v", "-c:v", "copy", "-disposition:v", "attached_pic",
                        attached], check=True)
        assert library.analyze(attached)[1]
    cover = work / "Folder.JPG"
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "testsrc=size=1600x1200",
                    "-frames:v", "1", cover], check=True)
    data = library.folder_cover(work)
    dimensions = subprocess.check_output(["ffprobe", "-v", "error", "-show_entries", "stream=width,height",
        "-of", "csv=p=0", "pipe:0"], input=data)
    assert dimensions.strip() == b"800,600"
    isolated = work / "art-db"
    library.initialize(isolated)
    album = work / "album"
    album.mkdir()
    original = album / "Song.wav"
    subprocess.run(["ffmpeg", "-v", "error", "-i", file, "-metadata", "album=Test album",
                    "-c:a", "copy", original], check=True)
    sidecar = album / "cover.jpg"
    sidecar.symlink_to(cover)
    assert library.folder_cover(album) is None
    sidecar.unlink()
    sidecar.write_bytes(cover.read_bytes())
    original_id = library.ingest(isolated, original)
    with library.database(isolated) as db:
        assert library.detail(db, original_id)["artwork"]
        assert db.execute("SELECT artwork FROM tracks").fetchone()[0] == data
        db.execute("UPDATE presets SET revision=7")
        before = list(db.execute("SELECT * FROM presets"))
        metadata = db.execute("SELECT metadata FROM tracks").fetchone()[0]
    archive = work / "sample.zip"
    with zipfile.ZipFile(archive, "w") as z:
        z.write(work / "sample.jpg", "nested/Cover.jpg")
    for args in ([("Test album", archive), ("Unknown", cover)], [("Test album", original)]):
        try:
            library.backfill(isolated, args)
            raise AssertionError("Invalid source accepted")
        except SystemExit:
            pass
        with library.database(isolated) as db:
            assert db.execute("SELECT artwork FROM tracks").fetchone()[0] == data
    library.backfill(isolated, [("Test album", archive)])
    library.backfill(isolated, [])  # No embedded art, retain the previous cover.
    with library.database(isolated) as db:
        assert db.execute("SELECT artwork FROM tracks").fetchone()[0] == library.jpeg(work / "sample.jpg")
        assert list(db.execute("SELECT * FROM presets")) == before
        assert db.execute("SELECT metadata FROM tracks").fetchone()[0] == metadata
    assert (isolated / original_id).read_bytes() == original.read_bytes()
    class HandoffFixture(library.API):
        def do_PATCH(self):
            if (work / "hold-save").exists():
                (work / "saving").touch()
                for _ in range(500):
                    if not (work / "hold-save").exists():
                        break
                    time.sleep(.01)
            super().do_PATCH()

        def do_GET(self):
            if self.path.endswith("/audio") and (work / "hold-open").exists():
                (work / "opening").touch()
                for _ in range(500):
                    if not (work / "hold-open").exists():
                        break
                    time.sleep(.01)
                self.reply(503, {})
                return
            super().do_GET()

    with library.service(root, token, port=0) as server:
        server.RequestHandlerClass = HandoffFixture
        threading.Thread(target=server.serve_forever, daemon=True).start()
        env = dict(os.environ, AEQ_LIBRARY_TOKEN=token,
                   AEQ_LIBRARY_URL="http://%s:%d" % server.server_address)
        track = "/tracks/" + key
        media = track + "/audio"
        preset = track + "/presets/sony"
        for auth in (None, "bad"):
            for path in ("/tracks", track, media, track + "/artwork", preset):
                assert request(path, auth=auth, method="PATCH" if path == preset else "GET")[0] == 401
        status, jpeg, _ = request("/tracks/" + artwork + "/artwork")
        assert status == 200 and jpeg.startswith(bytes.fromhex("ffd8"))
        assert request(track + "/artwork")[0] == 404
        assert request("/tracks/" + artwork + "/artwork", auth=None)[0] == 401
        cli = subprocess.run([sys.executable, ROOT / "Agent/aeq.py", "library_list", "--q", "Artwork"],
                             env=env, text=True, capture_output=True, check=True)
        assert json.loads(cli.stdout)[0]["id"] == artwork and token not in cli.stdout + cli.stderr
        assert len(mcp("list", q="fiXture")) == 5
        assert not mcp("list", q="missing")
        before = mcp("track", id=key)
        a = before["analysis"]
        assert -23 < a["lufs"] < -20 and -19 < a["truePeak"] < -17 and 2.9 < a["crest"] < 3.2
        assert max(a["bands"], key=a["bands"].get) == "lowMid"
        assert set(before["presets"]) == set(library.PROFILES)
        for bad in ({"gain": 1}, {"bass": True}, {"air": 7}, {"boost": float("nan")}, {"id": 0}):
            assert request(preset, dict(bad, revision=0))[0] == 400
        after = mcp("save", id=key, preset="sony", revision=0, space=.3, boost=.1)
        assert after["presets"]["sony"]["revision"] == 1
        assert after["presets"]["sony"]["updated"] and after["analysis"] == a
        assert after["presets"]["sony"]["baseline"] == before["presets"]["sony"]["values"]
        assert after["presets"]["flat"] == before["presets"]["flat"]
        with concurrent.futures.ThreadPoolExecutor(2) as pool:
            codes = pool.map(lambda x: request(track + "/presets/deep", dict(revision=0, bass=x))[0], [1, 2])
            assert sorted(codes) == [200, 409]
        assert request(media, method="HEAD")[:2] == (200, b"")
        for spec, start, end in [("7-80", 7, 81), ("-20", len(raw)-20, len(raw)), ("51-", 51, len(raw))]:
            assert request(media, headers={"Range": "bytes="+spec}) == (
                206, raw[start:end], f"bytes {start}-{end-1}/{len(raw)}")
        for spec in ("-0", "9-1", "0-1,4-5", "99999999-"):
            assert request(media, headers={"Range": "bytes="+spec})[0] == 416
        assert request(media)[:2] == (200, raw)
        with ThreadingHTTPServer(("127.0.0.1", 0), Redirect) as trap:
            trap.followed = False
            trap.delayed = False
            threading.Thread(target=trap.serve_forever, daemon=True).start()
            env["TRAP"] = "http://%s:%d" % trap.server_address
            for origin in ("http://example.invalid", "https://user@localhost", env["TRAP"]):
                refused = subprocess.run([sys.executable, ROOT / "Agent/aeq.py", "library_list"],
                                         env=dict(env, AEQ_LIBRARY_URL=origin), text=True, capture_output=True)
                assert refused.returncode and token not in refused.stdout + refused.stderr
            if sys.platform == "darwin":
                subprocess.run(["xcrun", "clang", "-mmacosx-version-min=14.4", "-c", "Core/PlinkDSP.c", "-o", work / "dsp.o"], cwd=ROOT, check=True)
                subprocess.run(["xcrun", "clang", "-fobjc-arc", "-fblocks", "-mmacosx-version-min=14.4", "-ICore",
                                "-c", "Mac/Capture/PlinkCapture.m", "-o", work / "capture.o"], cwd=ROOT, check=True)
                subprocess.run(["xcrun", "swiftc", "-D", "LIBRARY_TEST", "-target",
                                os.uname().machine + "-apple-macosx14.4", "-import-objc-header", "Mac/Bridge.h", "-ICore", "-IMac/Capture",
                                "Core/AACBlock.swift", "Core/StreamAudio.swift", "Core/LibrarySong.swift",
                                "Mac/MusicFolder.swift", "Mac/AudioModel.swift", "Mac/AudioRoute.swift", "Mac/Profiles.swift",
                                "Mac/Control.swift", "Mac/Broadcast.swift", "Mac/Playback.swift", "iOS/StreamPacket.swift",
                                "iOS/Pair.swift", work / "capture.o", "-framework", "CoreAudio",
                                "Core/Headphone.swift", "iOS/PlaybackState.swift", "Core/FileTransport.swift", "Mac/RangeDecoder.swift",
                                "Shared/BlindABEngine.swift", "Shared/BlindPreview.swift", "Shared/BlindABView.swift", "Shared/BlindSources.swift",
                                "Core/OwnedLibrary.swift", "Core/LibraryClient.swift", "Tests/LibraryReadback.swift",
                                work / "dsp.o", "-o", work / "client"], cwd=ROOT, check=True)
                class Outage(library.API):
                    def do_GET(self):
                        if self.server.failures:
                            self.server.failures -= 1
                            self.reply(503, {})
                        else:
                            super().do_GET()

                class Impostor(Redirect):
                    def do_GET(self):
                        if self.headers.get("Authorization"):
                            self.server.leaked = True
                        self.send_response(401)
                        if self.server.requests:
                            self.send_header("X-AEQ-Proof", base64.b64encode(bytes(32)).decode())
                        self.server.requests += 1
                        self.end_headers()

                with library.service(root, token, port=0) as outage, ThreadingHTTPServer(("127.0.0.1", 0), Impostor) as fake:
                    fake.requests, fake.leaked = 0, False
                    threading.Thread(target=fake.serve_forever, daemon=True).start()
                    env["IMPOSTOR"] = "http://localhost:%d" % fake.server_port
                    outage.RequestHandlerClass = Outage
                    outage.failures = 2
                    env["OUTAGE"] = "http://%s:%d" % outage.server_address
                    env["TEST_ACCOUNT"] = str(uuid.uuid4())
                    threading.Thread(target=outage.serve_forever, daemon=True).start()
                    try:
                        subprocess.run([work / "client", work, "-autoEnhance", "NO"], env=env, check=True, timeout=45)
                    finally:
                        outage.shutdown()
                        fake.shutdown()
                        subprocess.run(["security", "delete-generic-password", "-s", "local.aeq.audio.library",
                                        "-a", env["TEST_ACCOUNT"]], capture_output=True)
                assert fake.requests == 2 and not fake.leaked
                assert trap.delayed
            trap.shutdown()
            assert not trap.followed
        server.shutdown()
    with library.database(root) as db:
        persisted = library.detail(db, key)
        assert persisted["analysis"] == a and persisted["presets"]["sony"]["values"]["space"] == .3

    # Verify albumArtist, discNumber, and trackNumber extraction on /tracks & detail (backwards compatible)
    meta_root = work / "meta-db"
    library.initialize(meta_root)
    tagged_album = work / "soundtrack-track.flac"
    subprocess.run(
        ["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=520:duration=2",
         "-metadata", "title=Opening Theme", "-metadata", "artist=Guest Narrator",
         "-metadata", "album=Synthetic Score", "-metadata", "album_artist=Lead Composer",
         "-metadata", "disc=2/2", "-metadata", "track=03/12", "-c:a", "flac", tagged_album],
        check=True,
    )
    meta_key = library.ingest(meta_root, tagged_album)
    with library.service(meta_root, token, port=0) as meta_server:
        threading.Thread(target=meta_server.serve_forever, daemon=True).start()
        with contextlib.closing(http.client.HTTPConnection(*meta_server.server_address, timeout=10)) as conn:
            conn.request("GET", "/tracks", headers={"Authorization": "Bearer " + token})
            res = conn.getresponse()
            assert res.status == 200
            listing = json.loads(res.read())
            assert len(listing) == 1
            assert listing[0]["albumArtist"] == "Lead Composer"
            assert listing[0]["discNumber"] == 2
            assert listing[0]["trackNumber"] == 3
            conn.request("GET", "/tracks?q=Lead+Composer", headers={"Authorization": "Bearer " + token})
            res_q = conn.getresponse()
            assert res_q.status == 200 and len(json.loads(res_q.read())) == 1
        meta_server.shutdown()
    print("PASS", sys.platform, "five codecs, analysis, persistence, auth, MCP, concurrent edits, Range, album metadata")
