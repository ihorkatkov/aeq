#!/bin/bash
# Headless synced playlists REST client, conflict handling, queue playback, and cold offline cache tests.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p .build
work=$(mktemp -d "$PWD/.build/playlists-test.XXXXXX")
trap 'rm -rf "$work"' EXIT

xcrun clang -ICore -c Core/PlinkDSP.c -o "$work/dsp.o"
xcrun swiftc -D LIBRARY_TEST -import-objc-header Shared/BlindMix.h -ICore Shared/{BlindABEngine,BlindPreview}.swift \
    Core/{Headphone,FileTransport,OwnedLibrary,LibraryClient}.swift Mac/RangeDecoder.swift \
    iOS/PlaybackState.swift iOS/Tests/Playlists.swift "$work/dsp.o" -o "$work/check"

python3 - "$work" <<'PYTHON'
import datetime, json, os, re, secrets, subprocess, sys, threading, uuid
from pathlib import Path
from urllib.parse import urlsplit
from Server import library

work = Path(sys.argv[1])
root = work / "songs"
library.initialize(root)
for hz in (440, 660, 880):
    path = work / f"{hz}.wav"
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", f"sine=frequency={hz}:duration=2", "-ac", "2", path], check=True)
    library.ingest(root, path)
art = subprocess.check_output(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=c=navy:s=64x64", "-frames:v", "1", "-f", "mjpeg", "-"])
with library.database(root) as db:
    db.execute("UPDATE tracks SET artwork=?, metadata=json_set(metadata, '$.artwork', 1)", (art,))

# In-memory /v1/playlists handler matching Server/library.py on feat/playlists-backend
playlists_lock = threading.Lock()
playlists = {}

def now_iso():
    return datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="microseconds")

def build_playlist(db, pl, full=True):
    ids, covers, tracks = [], [], []
    duration = 0.0
    for pos, (tid, added_at) in enumerate(pl["entries"]):
        row = db.execute("SELECT id,title,artist,album,ext,metadata,length(artwork) FROM tracks WHERE id=?", (tid,)).fetchone()
        if not row:
            continue
        meta = json.loads(row[5])
        dur = meta["duration"]
        ids.append(row[0])
        duration += dur
        if row[6] and len(covers) < 4 and row[0] not in covers:
            covers.append(row[0])
        if full:
            tracks.append({
                "id": row[0], "title": row[1], "artist": row[2], "album": row[3], "ext": row[4],
                "duration": dur, "artwork": bool(row[6]), "addedAt": added_at, "position": len(tracks)
            })
    out = {
        "id": pl["id"], "name": pl["name"], "revision": pl["revision"],
        "createdAt": pl["createdAt"], "updatedAt": pl["updatedAt"],
        "trackIds": ids, "trackCount": len(ids), "totalDuration": duration,
        "artworkTrackIds": covers,
    }
    if full:
        out["tracks"] = tracks
    return out

class PlaylistsAPI(library.API):
    do_POST = do_DELETE = library.API.handle_api

    def route(self):
        url = urlsplit(self.path)
        m = re.fullmatch(r"/v1/playlists(?:/([0-9a-fA-F-]{36}))?", url.path)
        if not m:
            return super().route()
        key = str(uuid.UUID(m.group(1))) if m.group(1) else None
        with playlists_lock, library.database(self.server.root) as db:
            if self.command in ("GET", "HEAD"):
                if key:
                    pl = playlists.get(key)
                    if not pl:
                        return self.reply(404, {"error": "not found"})
                    return self.reply(200, build_playlist(db, pl, full=True))
                ordered = sorted(playlists.values(), key=lambda p: p["updatedAt"], reverse=True)
                return self.reply(200, {"playlists": [build_playlist(db, p, full=False) for p in ordered]})
            length = int(self.headers.get("Content-Length", "0") or "0")
            body = json.loads(self.rfile.read(length)) if length else {}
            if self.command == "POST" and not key:
                name = body.get("name", "").strip()
                if not 1 <= len(name) <= 120:
                    return self.reply(400, {"error": "invalid name"})
                ts = now_iso()
                pid = str(uuid.uuid4())
                pl = {"id": pid, "name": name, "revision": 1, "createdAt": ts, "updatedAt": ts,
                      "entries": [(tid, ts) for tid in body.get("trackIds", [])]}
                playlists[pid] = pl
                return self.reply(201, build_playlist(db, pl, full=True))
            if not key or key not in playlists:
                return self.reply(404, {"error": "not found"})
            pl = playlists[key]
            if "expectedRevision" in body and body["expectedRevision"] != pl["revision"]:
                return self.reply(409, {"error": "reload before editing", "current": build_playlist(db, pl, full=True)})
            if self.command == "DELETE":
                del playlists[key]
                return self.reply(200, {"id": key, "deleted": True})
            if self.command == "PATCH":
                ts = now_iso()
                if "name" in body:
                    name = body["name"].strip()
                    if not 1 <= len(name) <= 120:
                        return self.reply(400, {"error": "invalid name"})
                    pl["name"] = name
                if "trackIds" in body:
                    pl["entries"] = [(tid, ts) for tid in body["trackIds"]]
                else:
                    rm_pos = set(body.get("removePositions", []))
                    rm_ids = set(body.get("removeTrackIds", []))
                    add_ids = body.get("addTrackIds", [])
                    if rm_pos or rm_ids or add_ids:
                        kept = [e for i, e in enumerate(pl["entries"]) if i not in rm_pos and e[0] not in rm_ids]
                        kept.extend((tid, ts) for tid in add_ids)
                        pl["entries"] = kept
                pl["revision"] += 1
                pl["updatedAt"] = ts
                return self.reply(200, build_playlist(db, pl, full=True))
            return self.reply(405, {"error": "method not allowed"})

token = secrets.token_hex(24)
with library.service(root, token, port=0) as server:
    server.RequestHandlerClass = PlaylistsAPI
    threading.Thread(target=server.serve_forever, daemon=True).start()
    subprocess.run([work / "check"], check=True, env=dict(os.environ, CACHE=str(work / "cache"),
        TOKEN=token, URL="http://127.0.0.1:%d" % server.server_port))

# Server stopped: verify cold offline playlist cache fallback & playback
subprocess.run([work / "check", "--offline"], check=True, env=dict(os.environ, CACHE=str(work / "cache")))
PYTHON
