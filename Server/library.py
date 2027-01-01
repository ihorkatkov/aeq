"""Private, content-addressed AEQ library. Only the local importer accepts files."""
import argparse
import base64
import contextlib
import datetime
import hashlib
import hmac
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import sqlite3
import stat
import subprocess
import tempfile
import uuid
import warnings
import zipfile
from urllib.parse import parse_qs, urlsplit

FORMATS = {"wav": "audio/wav", "flac": "audio/flac", "m4a": "audio/mp4",
           "alac": "audio/mp4", "mp3": "audio/mpeg"}
PROFILES = ("flat", "clarity", "deep", "airpods", "sony")
LIMITS = {"bass": (-6, 6), "presence": (-6, 6), "air": (-6, 6), "width": (.5, 1.5),
          "space": (0, 1), "boost": (0, 1), "crossfeed": (0, 1), "gain": (-24, 0)}
HEADPHONES = {"flat": "flat", "aventho": "clarity", "aventho-deep": "deep",
              "airpods": "airpods", "sony": "sony"}
HEADPHONE_PATH = "/v1/headphone-profiles"
BANDS = ("subBass", "bass", "lowMid", "presence", "air")


COVERS = ("cover.jpg", "cover.png", "folder.jpg", "folder.png", "front.jpg")


def jpeg(path, stream=None):
    formats = "wav,flac,mp3,mov" if stream is not None else "image2,jpeg_pipe,png_pipe"
    command = ["ffmpeg", "-nostdin", "-v", "error", "-xerror", "-protocol_whitelist", "file",
               "-format_whitelist", formats, "-i", str(path), "-an", "-map", f"0:{stream or 0}",
               "-frames:v", "1", "-map_metadata", "-1", "-vf",
               "scale='min(800,iw)':'min(800,ih)':force_original_aspect_ratio=decrease:flags=lanczos",
               "-pix_fmt", "yuvj444p", "-vcodec", "mjpeg", "-q:v", "3", "-f", "image2pipe", "-"]
    result = subprocess.run(command, capture_output=True)
    data = result.stdout
    if not result.returncode and data.startswith(b"\xff\xd8") and data.endswith(b"\xff\xd9"):
        return data
    warnings.warn("Artwork conversion failed for " + Path(path).name, RuntimeWarning)


def embedded(path, streams):
    for stream in streams:
        if stream.get("disposition", {}).get("attached_pic"):
            data = jpeg(path, stream["index"])
            if data:
                return data


def folder_cover(folder):
    files = {f.name.lower(): f for f in folder.iterdir() if f.name.lower() in COVERS}
    for name in COVERS:
        file = files.get(name)
        if file and not file.is_symlink() and file.is_file():
            data = jpeg(file)
            if data:
                return data


def album_cover(path):
    if path.suffix.lower() != ".zip":
        return jpeg(path)
    with zipfile.ZipFile(path) as archive:
        for item in archive.infolist():
            if Path(item.filename).name.lower() in COVERS and item.file_size <= 32 << 20:
                with tempfile.NamedTemporaryFile() as tmp:
                    tmp.write(archive.read(item))
                    tmp.flush()
                    data = jpeg(tmp.name)
                    if data:
                        return data


def backfill(root, sources):
    with database(root) as db:
        rows = db.execute("SELECT id,album,metadata FROM tracks").fetchall()
    covers = {}
    for album, path in sources:
        if album not in {row[1] for row in rows} or not (data := album_cover(Path(path))):
            raise SystemExit(f"Unknown album or invalid artwork for {album}")
        covers[album] = data
    updates = []
    for key, album, metadata in rows:
        path = root / key
        data = covers.get(album)
        if not data:
            streams = json.loads(subprocess.check_output([
                "ffprobe", "-v", "error", "-protocol_whitelist", "file", "-format_whitelist",
                "wav,flac,mp3,mov", "-show_streams", "-of", "json", str(path)]))["streams"]
            data = embedded(path, streams)
        if data:
            updates.append((data, json.dumps(dict(json.loads(metadata), artwork=True)), key))
    with database(root) as db:
        db.executemany("UPDATE tracks SET artwork=?, metadata=? WHERE id=?", updates)
    print(f"Refreshed {len(updates)}/{len(rows)} tracks")


def analyze(path):
    source = ["-protocol_whitelist", "file", "-format_whitelist", "wav,flac,mp3,mov",
              "-i", str(path)]
    info = json.loads(subprocess.check_output(
        ["ffprobe", "-v", "error", *source, "-show_format", "-show_streams", "-of", "json"]))
    audio = next(s for s in info["streams"] if s["codec_type"] == "audio")
    duration = float(info["format"]["duration"])
    if audio["channels"] not in (1, 2) or not 8000 <= int(audio["sample_rate"]) <= 192000 or not 0 < duration <= 864000:
        raise ValueError("Unsupported audio")
    tags = {k.lower(): v[:1024] for k, v in info["format"].get("tags", {}).items()}
    common = ["ffmpeg", "-nostdin", "-hide_banner", "-nostats", "-filter_complex_threads", "1", "-xerror", *source]
    artwork = embedded(path, info["streams"])
    stats = "=measure_perchannel=none:measure_overall=RMS_level+Peak_level"
    graph = ("[0:a:0]astats@full" + stats + ",ebur128=peak=true:framelog=verbose,"
             "aresample=48000,acrossover=split=60 250 2000 8000:order=4th"
             + "".join(f"[{b}]" for b in BANDS)
             + "".join(f";[{b}]astats@{b}{stats}[out{b}]" for b in BANDS)
             + ";" + "".join(f"[out{b}]" for b in BANDS) + "amix=inputs=5")
    log = subprocess.run([*common, "-filter_complex", graph, "-map_metadata", "-1", "-f", "null", "-"],
                         check=True, stderr=subprocess.PIPE).stderr.decode(errors="replace")

    def read(label):
        value = float(re.findall(label + r"\s*(-?[0-9.]+|-inf)", log)[-1])
        return max(-120, value)

    levels = {b: read(r"astats@" + b + r" [^\n]+RMS level dB:") for b in BANDS + ("full",)}
    rms = levels.pop("full")
    lufs = read(r"\n\s*I:")
    peak = read(r"\n\s*Peak:")
    analysis = dict(lufs=lufs, targetLUFS=-16, truePeak=peak, lra=read(r"\n\s*LRA:"),
                    crest=round(read(r"astats@full [^\n]+Peak level dB:") - rms, 2),
                    rms=rms, bands=levels)
    return dict(duration=duration, codec=audio["codec_name"], tags=tags,
                artwork=bool(artwork), analysis=analysis), artwork


def baseline(a, profile):
    # Corrections relative to Reference.gains, which already models each headset.
    def adjust(band, target, weight):
        if a["rms"] <= -70:
            return 0
        delta = target - (a["bands"][band] - a["rms"])
        return round(max(-1.5, min(1.5, delta * weight)), 2)

    weight = dict(flat=0, clarity=.09, deep=.12, airpods=.10, sony=.08)[profile]
    return dict(bass=adjust("bass", -6, weight), presence=adjust("presence", -10, weight),
                air=adjust("air", -17, weight), width=1, crossfeed=0, space=0, boost=0,
                gain=round(max(-24, min(0, a["targetLUFS"] - a["lufs"], -1 - a["truePeak"])), 2))


@contextlib.contextmanager
def database(root):
    with contextlib.closing(sqlite3.connect(root / "library.sqlite", timeout=30)) as db:
        db.execute("PRAGMA foreign_keys=ON")
        with db:
            yield db


def initialize(root):
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    with database(root) as db:
        # Starting a migrated server must not wait behind a long-running import.
        if db.execute("PRAGMA user_version").fetchone()[0] >= 3:
            return
        db.executescript("""
        BEGIN IMMEDIATE;
        CREATE TABLE IF NOT EXISTS tracks(
          id TEXT PRIMARY KEY, title TEXT, artist TEXT, album TEXT, ext TEXT,
          metadata TEXT, artwork BLOB);
        CREATE TABLE IF NOT EXISTS presets(
          track TEXT, profile TEXT, baseline TEXT, override TEXT,
          revision INTEGER DEFAULT 0, updated TEXT, PRIMARY KEY(track, profile));
        CREATE TABLE IF NOT EXISTS headphone_profiles(
          headphone TEXT PRIMARY KEY NOT NULL,
          bass REAL NOT NULL, presence REAL NOT NULL, air REAL NOT NULL,
          width REAL NOT NULL, crossfeed REAL NOT NULL, space REAL NOT NULL,
          boost REAL NOT NULL, gain REAL NOT NULL,
          revision INTEGER NOT NULL DEFAULT 1, updated_at TEXT NOT NULL);
        -- Keep a reset from making a stale revision valid after recreation.
        CREATE TABLE IF NOT EXISTS headphone_resets(
          headphone TEXT PRIMARY KEY NOT NULL, revision INTEGER NOT NULL);
        CREATE TABLE IF NOT EXISTS playlists(
          id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL CHECK(name=trim(name) AND length(name) BETWEEN 1 AND 120),
          revision INTEGER NOT NULL DEFAULT 1 CHECK(revision>=1),
          created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS playlist_tracks(
          playlist_id TEXT NOT NULL REFERENCES playlists(id) ON DELETE CASCADE,
          position INTEGER NOT NULL, track_id TEXT NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
          added_at TEXT NOT NULL, PRIMARY KEY(playlist_id,position));
        CREATE INDEX IF NOT EXISTS playlist_by_track ON playlist_tracks(track_id,playlist_id);
        CREATE TRIGGER IF NOT EXISTS compact_playlists BEFORE DELETE ON tracks BEGIN
          UPDATE playlists SET revision=revision+1,
            updated_at=strftime('%Y-%m-%dT%H:%M:%f000+00:00','now')
            WHERE id IN (SELECT playlist_id FROM playlist_tracks WHERE track_id=OLD.id);
          -- Stage affected rows at negative positions to avoid transient primary key collisions.
          UPDATE playlist_tracks SET position=-1-position WHERE playlist_id IN
            (SELECT playlist_id FROM playlist_tracks WHERE track_id=OLD.id);
          INSERT INTO playlist_tracks
            SELECT playlist_id,row_number() OVER (PARTITION BY playlist_id ORDER BY position DESC)-1,
                   track_id,added_at FROM playlist_tracks WHERE position<0 AND track_id<>OLD.id;
          DELETE FROM playlist_tracks WHERE position<0;
        END;
        """)
        if "active" not in {row[1] for row in db.execute("PRAGMA table_info(presets)")}:
            db.execute("ALTER TABLE presets ADD COLUMN active INTEGER NOT NULL DEFAULT 0")
            db.execute("UPDATE presets SET active=1 WHERE override IS NOT NULL")
        # A previous server may still PATCH this store during a rolling upgrade.
        db.execute("""CREATE TRIGGER IF NOT EXISTS sync_preset_active
                      AFTER UPDATE OF override ON presets
                      WHEN NEW.active != (NEW.override IS NOT NULL)
                      BEGIN
                        UPDATE presets SET active=(NEW.override IS NOT NULL)
                        WHERE track=NEW.track AND profile=NEW.profile;
                      END""")
        db.execute("PRAGMA user_version=3")


def ingest(root, file):
    ext = file.suffix[1:].lower()
    if ext not in FORMATS or not file.is_file() or file.is_symlink():
        raise ValueError("Unsupported file")
    digest = hashlib.sha256()
    with tempfile.NamedTemporaryFile(dir=root, delete=False) as copy:
        tmp = Path(copy.name)
    try:
        with file.open("rb") as src, tmp.open("wb") as dst:
            for chunk in iter(lambda: src.read(1024 * 1024), b""):
                digest.update(chunk)
                dst.write(chunk)
        key = digest.hexdigest()
        with database(root) as db:
            db.execute("BEGIN IMMEDIATE")
            if db.execute("SELECT 1 FROM tracks WHERE id=?", (key,)).fetchone():
                return key
            meta, art = analyze(tmp)
            if not art:
                art = folder_cover(file.parent)
                meta["artwork"] = bool(art)
            tags = meta["tags"]
            db.execute("INSERT INTO tracks VALUES(?,?,?,?,?,?,?)", (
                key, tags.get("title") or file.stem, tags.get("artist", ""), tags.get("album", ""),
                ext, json.dumps(meta), art))
            for profile in PROFILES:
                db.execute("INSERT INTO presets(track,profile,baseline) VALUES(?,?,?)",
                           (key, profile, json.dumps(baseline(meta["analysis"], profile))))
            tmp.replace(root / key)
        return key
    finally:
        tmp.unlink(missing_ok=True)


def _tag_int(value):
    match = re.match(r"\s*([0-9]+)", str(value or ""))
    number = int(match.group(1)) if match else 0
    return number if number > 0 else None


def _track_fields(meta):
    tags = meta.get("tags") or {}
    album_artist = (
        tags.get("album_artist")
        or tags.get("albumartist")
        or tags.get("album artist")
        or ""
    ).strip()
    track_no = _tag_int(tags.get("track") or tags.get("tracknumber"))
    disc_no = _tag_int(tags.get("disc") or tags.get("discnumber"))
    extra = {}
    if album_artist:
        extra["albumArtist"] = album_artist
    if disc_no is not None:
        extra["discNumber"] = disc_no
    if track_no is not None:
        extra["trackNumber"] = track_no
    return extra


def summary(row):
    return dict(zip(("id", "title", "artist", "album", "ext"), row))


def detail(db, key):
    row = db.execute("SELECT id,title,artist,album,ext,metadata FROM tracks WHERE id=?", (key,)).fetchone()
    if not row:
        return None
    presets = {}
    for name, base, edit, rev, date, active in db.execute("SELECT profile,baseline,override,revision,updated,active FROM presets WHERE track=?", (key,)):
        presets[name] = dict(baseline=json.loads(base), values=json.loads(edit if active else base),
                             active=bool(active), overridden=bool(active),
                             revision=rev, updated=date)
    meta = json.loads(row[5])
    return {**summary(row), **meta, **_track_fields(meta), "presets": presets,
            "overrides": [name for name, row in presets.items() if row["active"]]}



def track_profile(track, headphone):
    preset = track["presets"][HEADPHONES[headphone]]
    return {**preset["baseline"], **preset["values"], "trackId": track["id"],
            "active": preset["active"], "overridden": preset["overridden"],
            "headphone": headphone, "revision": preset["revision"], "updatedAt": preset["updated"]}


def validate_adjustments(data):
    if not data or not data.keys() <= LIMITS.keys():
        raise ValueError
    for field, value in data.items():
        low, high = LIMITS[field]
        if type(value) not in (int, float) or not low <= value <= high:
            raise ValueError


def headphone_profiles(db):
    rows = db.execute("SELECT headphone,bass,presence,air,width,crossfeed,space,boost,gain,"
                      "revision,updated_at AS updatedAt FROM headphone_profiles")
    fields = [column[0] for column in rows.description]
    profiles = {}
    for row in rows:
        profile = dict(zip(fields, row))
        profiles[profile["headphone"]] = profile
    return profiles


def reset_revision(db, key):
    row = db.execute("SELECT revision FROM headphone_resets WHERE headphone=?", (key,)).fetchone()
    return row[0] if row else 0


def edit_headphone(db, method, key, data):
    """Apply one unconditional or revision-checked edit inside BEGIN IMMEDIATE."""
    current = headphone_profiles(db).get(key)
    revision = current["revision"] if current else reset_revision(db, key)
    expected = data.pop("expectedRevision", revision)
    if type(expected) != int or expected < 0:
        raise ValueError
    if method == "DELETE":
        if data:
            raise ValueError
    else:
        validate_adjustments(data)
    if expected != revision:
        return 409, {"current": current}
    if method == "DELETE":
        if current:
            db.execute("INSERT OR REPLACE INTO headphone_resets VALUES(?,?)", (key, revision+1))
            db.execute("DELETE FROM headphone_profiles WHERE headphone=?", (key,))
        return 200, {"headphone": key, "deleted": True}

    if not current:
        current = dict.fromkeys(LIMITS, 0)
        current["width"] = 1
    values = dict(current, **data, headphone=key, revision=revision+1,
                  updatedAt=datetime.datetime.now(datetime.timezone.utc).isoformat())
    db.execute("""INSERT OR REPLACE INTO headphone_profiles
                  (headphone,bass,presence,air,width,crossfeed,space,boost,gain,revision,updated_at)
                  VALUES(:headphone,:bass,:presence,:air,:width,:crossfeed,:space,:boost,:gain,
                         :revision,:updatedAt)""", values)
    return 200, headphone_profiles(db)[key]


PLAYLISTS = "/v1/playlists"
TRACK_ID = re.compile("[a-f0-9]{64}")


def playlist(db, key, full=True):
    row = db.execute("SELECT id,name,revision,created_at,updated_at FROM playlists WHERE id=?",
                     (key,)).fetchone()
    if not row:
        return None
    result = dict(zip(("id", "name", "revision", "createdAt", "updatedAt"), row))
    ids, covers, tracks = [], [], []
    duration = 0.0
    for item in db.execute("""
            SELECT t.id,title,artist,album,ext,metadata,length(artwork),added_at
            FROM playlist_tracks p JOIN tracks t ON t.id=p.track_id
            WHERE playlist_id=? ORDER BY position""", (key,)):
        meta = json.loads(item[5])
        seconds = meta["duration"]
        ids.append(item[0])
        duration += seconds
        if item[6] and len(covers) < 4 and item[0] not in covers:
            covers.append(item[0])
        if full:
            tracks.append(dict(summary(item), duration=seconds, artwork=bool(item[6]),
                               addedAt=item[7], position=len(tracks), **_track_fields(meta)))
    if full:
        result["tracks"] = tracks
    return dict(result, trackIds=ids, trackCount=len(ids), totalDuration=duration,
                artworkTrackIds=covers)


def validated_ids(db, values):
    if not isinstance(values, list) or any(
            not isinstance(v, str) or not TRACK_ID.fullmatch(v) for v in values):
        raise ValueError
    for value in set(values):
        if not db.execute("SELECT 1 FROM tracks WHERE id=?", (value,)).fetchone():
            raise ValueError
    return values


def edit_playlist(db, method, key, data):
    """Apply one edit inside the caller's BEGIN IMMEDIATE transaction."""
    creating = method == "POST"
    current = None if creating else playlist(db, key)
    if not creating and current is None:
        return 404, {"error": "not found"}
    if not creating and "expectedRevision" in data:
        expected = data.pop("expectedRevision")
        if type(expected) != int or expected < 1:
            raise ValueError
        if expected != current["revision"]:
            return 409, {"error": "reload before editing", "current": current}
    if method == "DELETE":
        if data:
            raise ValueError
        db.execute("DELETE FROM playlists WHERE id=?", (key,))
        return 200, {"id": key, "deleted": True}

    incremental = {"addTrackIds", "removeTrackIds", "removePositions"}
    allowed = {"name", "trackIds"}
    if not creating and "trackIds" not in data:
        allowed |= incremental
    if not data or data.keys() - allowed:
        raise ValueError
    name = data.get("name", None if creating else current["name"])
    if not isinstance(name, str) or not 1 <= len(name.strip()) <= 120 or "\x00" in name:
        raise ValueError
    now = datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="microseconds")
    if creating:
        key = str(uuid.uuid4())
        db.execute("INSERT INTO playlists VALUES(?,?,1,?,?)", (key, name.strip(), now, now))
    else:
        db.execute("UPDATE playlists SET name=?,revision=revision+1,updated_at=? WHERE id=?",
                   (name.strip(), now, key))
    if "trackIds" in data:
        entries = [(v, now) for v in validated_ids(db, data["trackIds"])]
    elif incremental & data.keys():
        old = current["tracks"]
        positions = data.get("removePositions", [])
        if not isinstance(positions, list) or any(
                type(p) != int or not 0 <= p < len(old) for p in positions):
            raise ValueError
        positions = set(positions)
        remove = set(validated_ids(db, data.get("removeTrackIds", [])))
        add = validated_ids(db, data.get("addTrackIds", []))
        if not (positions or remove or add) or not remove.issubset(current["trackIds"]):
            raise ValueError
        entries = [(t["id"], t["addedAt"]) for i, t in enumerate(old)
                   if i not in positions and t["id"] not in remove]
        entries.extend((v, now) for v in add)
    else:
        entries = None
    if entries is not None:
        db.execute("DELETE FROM playlist_tracks WHERE playlist_id=?", (key,))
        db.executemany("INSERT INTO playlist_tracks VALUES(?,?,?,?)",
                       ((key, i, v, date) for i, (v, date) in enumerate(entries)))
    return (201 if creating else 200), playlist(db, key)


class API(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass  # Never persist request lines, headers or query strings.

    def setup(self):
        super().setup()
        self.connection.settimeout(30)

    def reply(self, status, data):
        body = json.dumps(data, allow_nan=False).encode()
        self.send_response(status)
        challenge = self.headers.get("X-AEQ-Challenge", "")
        if (status == 401 and self.client_address[0] == "127.0.0.1" and self.path == "/tracks"
                and re.fullmatch(r"[A-F0-9-]{36}", challenge)):
            proof = hmac.digest(self.server.auth[7:], ("AEQ-library:" + challenge).encode(), "sha256")
            self.send_header("X-AEQ-Proof", base64.b64encode(proof).decode())
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def handle_api(self):
        auth = self.headers.get_all("Authorization", [])
        if len(auth) != 1 or not hmac.compare_digest(auth[0].encode(), self.server.auth):
            return self.reply(401, {"error": "unauthorized"})
        try:
            self.route()
        except (ValueError, RecursionError, OverflowError):
            self.reply(400, {"error": "invalid request"})
        except (sqlite3.Error, FileNotFoundError):
            self.reply(503, {"error": "library unavailable"})

    do_GET = do_HEAD = do_PUT = do_PATCH = do_POST = do_DELETE = handle_api

    def read_object(self, limit):
        lengths = self.headers.get_all("Content-Length", [])
        size = int(lengths[0]) if lengths else 0
        if len(lengths) > 1 or not 0 <= size <= limit or "Transfer-Encoding" in self.headers:
            raise ValueError
        data = json.loads(self.rfile.read(size)) if size else {}
        if not isinstance(data, dict):
            raise ValueError
        return data

    def route(self):
        url = urlsplit(self.path)
        with database(self.server.root) as db:
            match = re.fullmatch(HEADPHONE_PATH + r"(?:/([^/]+))?", url.path)
            if match:
                key = match.group(1)
                if key and key not in HEADPHONES:
                    return self.reply(404, {"error": "not found"})
                if self.command in ("GET", "HEAD"):
                    db.execute("BEGIN")
                    profiles = headphone_profiles(db)
                    if not key:
                        return self.reply(200, {"profiles": profiles})
                    if key not in profiles:
                        return self.reply(404, {"error": "not found", "headphone": key,
                                                "revision": reset_revision(db, key)})
                    return self.reply(200, profiles[key])
                if not key or self.command not in ("PUT", "PATCH", "DELETE"):
                    return self.reply(405, {"error": "method not allowed"})
                data = self.read_object(4096)
                db.execute("PRAGMA busy_timeout=3000")
                db.execute("BEGIN IMMEDIATE")
                status, result = edit_headphone(db, self.command, key, data)
                db.commit()
                return self.reply(status, result)
            if self.command == "PUT":
                return self.reply(404, {"error": "not found"})
            match = re.fullmatch(PLAYLISTS + r"(?:/([0-9a-fA-F-]{36}))?", url.path)
            if match:
                key = match.group(1)
                if key:
                    key = str(uuid.UUID(key))
                if self.command in ("GET", "HEAD"):
                    db.execute("BEGIN")
                    if key:
                        result = playlist(db, key)
                        status = 200 if result else 404
                        result = result or {"error": "not found"}
                    else:
                        rows = db.execute("SELECT id FROM playlists ORDER BY updated_at DESC,name,id")
                        result = {"playlists": [playlist(db, r[0], False) for r in rows]}
                        status = 200
                elif (key and self.command in ("PATCH", "DELETE")) or (not key and self.command == "POST"):
                    data = self.read_object(1048576)
                    # Fail before the agent's 15-second deadline if an import owns the lock.
                    db.execute("PRAGMA busy_timeout=3000")
                    db.execute("BEGIN IMMEDIATE")
                    status, result = edit_playlist(db, self.command, key, data)
                else:
                    return self.reply(405, {"error": "method not allowed"})
                db.commit()
                return self.reply(status, result)
            if self.command == "POST":
                return self.reply(404, {"error": "not found"})
            if url.path in ("/tracks", "/v1/tracks") and self.command in ("GET", "HEAD"):
                term = parse_qs(url.query).get("q", [""])[0].casefold()
                rows = db.execute("SELECT id,title,artist,album,ext,metadata FROM tracks ORDER BY title,id")
                overrides = {}
                for key, profile in db.execute("SELECT track,profile FROM presets WHERE active=1"):
                    overrides.setdefault(key, []).append(profile)

                def listing(row):
                    meta = json.loads(row[5])
                    analysis = meta["analysis"]
                    extra = _track_fields(meta)
                    return dict(summary(row), lufs=analysis["lufs"], lra=analysis["lra"],
                                overrides=overrides.get(row[0], []), **extra)

                items = []
                for r in rows:
                    item = listing(r)
                    haystack = " ".join((r[1], r[2], r[3], item.get("albumArtist", ""))).casefold()
                    if term in haystack:
                        items.append(item)
                return self.reply(200, items)
            direct = re.fullmatch(r"/v1/tracks/([a-f0-9]{64})/profile", url.path)
            preset = re.fullmatch(r"/tracks/([a-f0-9]{64})/presets/([a-z-]+)", url.path)
            if direct or preset:
                return self.track_settings(db, url, direct, preset)
            match = re.fullmatch(r"/tracks/([a-f0-9]{64})(?:/(audio|artwork))?", url.path)
            if match:
                key, part = match.groups()
                if self.command in ("GET", "HEAD"):
                    track = detail(db, key)
                    if track and not part:
                        return self.reply(200, track)
                    if track and part == "audio":
                        return self.media(key, track["ext"])
                    if track and part == "artwork" and track["artwork"]:
                        data = db.execute("SELECT artwork FROM tracks WHERE id=?", (key,)).fetchone()[0]
                        self.send_response(200)
                        self.headers_for("image/jpeg", len(data))
                        if self.command != "HEAD":
                            self.wfile.write(data)
                        return
        self.reply(404, {"error": "not found"})

    def track_settings(self, db, url, direct, preset):
        key = (direct or preset).group(1)
        writing = self.command in ("PATCH", "DELETE")
        clearing = self.command == "DELETE"
        data = self.read_object(4096) if writing else {}
        query = parse_qs(url.query, keep_blank_values=True, strict_parsing=True) if url.query else {}
        allowed = {"revision", "expectedRevision"} if writing else set()
        if direct:
            allowed.add("headphone")
        for field, values in query.items():
            if field not in allowed or len(values) != 1 or field in data:
                raise ValueError
            value = values[0]
            if field != "headphone":
                if not re.fullmatch("[0-9]+", value):
                    raise ValueError
                value = int(value)
            data[field] = value
        if direct:
            headphone = data.pop("headphone", None if clearing else "flat")
            if not isinstance(headphone, str) or headphone not in HEADPHONES:
                raise ValueError
            profile = HEADPHONES[headphone]
        else:
            name = preset.group(2)
            profile = HEADPHONES.get(name, name)
            headphone = next((h for h, p in HEADPHONES.items() if p == profile), name)

        if writing:
            field = "expectedRevision" if "expectedRevision" in data else "revision"
            expected = data.get(field)
            if field in data and (type(expected) is not int or expected < 0):
                raise ValueError
            data.pop(field, None)
            if clearing:
                if data:
                    raise ValueError
            else:
                if expected is None:
                    raise ValueError
                validate_adjustments(data)
            db.execute("BEGIN IMMEDIATE")
        track = detail(db, key)
        if not track or profile not in track["presets"]:
            db.rollback()
            return self.reply(404, {"error": "not found"})
        prior = track["presets"][profile]
        if not writing:
            return self.reply(200, track_profile(track, headphone) if direct else
                              {**prior, **track_profile(track, headphone)})
        # Legacy clients omit the revision. Only the original save can
        # be cleared this way. An inactive retry never changes the row.
        if clearing and expected is None:
            expected = 1 if prior["active"] else prior["revision"]
        if prior["revision"] != expected:
            db.rollback()
            if clearing or not direct:
                return self.reply(409, {"error": "revision_conflict", "current": track})
            return self.reply(409, {"current": track_profile(track, headphone)})
        if not clearing or prior["active"]:
            edit = None if clearing else json.dumps({**prior["baseline"], **prior["values"], **data})
            db.execute("""UPDATE presets SET override=?, active=?, revision=revision+1, updated=?
                          WHERE track=? AND profile=?""",
                       (edit, not clearing, datetime.datetime.now(datetime.timezone.utc).isoformat(),
                        key, profile))
            track = detail(db, key)
        db.commit()
        if clearing:
            return self.reply(200, {**track, **track_profile(track, headphone), "deleted": True})
        self.reply(200, {**track, **track_profile(track, headphone)} if direct else track)

    def headers_for(self, mime, length):
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(length))
        self.send_header("Cache-Control", "private, no-store")
        self.end_headers()

    def media(self, key, ext):
        with (self.server.root / key).open("rb") as src:
            total = os.fstat(src.fileno()).st_size
            start, end = 0, total - 1
            header = self.headers.get("Range")
            if header is not None:
                m = re.fullmatch(r"bytes=([0-9]{0,19})-([0-9]{0,19})", header)
                if m and m[1]:
                    start = int(m[1])
                    if m[2]:
                        end = min(end, int(m[2]))
                elif m and m[2]:
                    start = max(0, total - int(m[2]))
                else:
                    start = total
                if start > end:
                    self.send_response(416)
                    self.send_header("Content-Range", f"bytes */{total}")
                    return self.headers_for("text/plain", 0)
                self.send_response(206)
                self.send_header("Content-Range", f"bytes {start}-{end}/{total}")
            else:
                self.send_response(200)
            self.send_header("Accept-Ranges", "bytes")
            remaining = end - start + 1
            self.headers_for(FORMATS[ext], remaining)
            if self.command == "HEAD":
                return
            src.seek(start)
            while remaining:
                chunk = src.read(min(remaining, 65536))
                if not chunk:
                    break
                self.wfile.write(chunk)
                remaining -= len(chunk)


def read_token(path):
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd, "rb") as source:
            info = os.fstat(source.fileno())
            if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
                    or stat.S_IMODE(info.st_mode) != 0o600):
                raise SystemExit("Token file must be owner-only (0600)")
            data = source.read(4097)
            if len(data) > 4096:
                raise SystemExit("Invalid token file")
            return data.decode().strip()
    except (OSError, UnicodeError):
        raise SystemExit("Cannot read token file") from None


def service(root, token, host="127.0.0.1", port=47832):
    if not re.fullmatch(r"[A-Za-z0-9_-]{32,128}", token):
        raise SystemExit("Set AEQ_LIBRARY_TOKEN to a random 32–128 character base64url secret")
    server = ThreadingHTTPServer((host, port), API)
    server.root = root
    server.auth = ("Bearer " + token).encode()
    return server


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=Path, default=Path.home() / ".aeq-library")
    commands = parser.add_subparsers(dest="action", required=True)
    serve = commands.add_parser("serve")
    serve.add_argument("--token-file", type=Path)
    serve.add_argument("--host", default="127.0.0.1")
    serve.add_argument("--port", type=int, default=47832)
    commands.add_parser("import").add_argument("files", nargs="+", type=Path)
    commands.add_parser("backfill-artwork").add_argument("--album", nargs=2, action="append",
        metavar=("EXACT_TITLE", "COVER_OR_ZIP"), default=[])
    args = parser.parse_args()
    root = args.root.resolve()
    initialize(root)
    if args.action == "serve":
        secret = read_token(args.token_file) if args.token_file else os.environ.get("AEQ_LIBRARY_TOKEN", "").strip()
        service(root, secret, args.host, args.port).serve_forever()
    elif args.action == "backfill-artwork":
        backfill(root, args.album)
    else:
        for path in args.files:
            print(ingest(root, path))
