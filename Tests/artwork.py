"""Opt-in loopback readback. Export a small QA fixture into an empty private directory."""
import argparse
import http.client
import json
import os
from pathlib import Path
import re
import subprocess


def get(path, secret):
    # No redirect following or HTTP debug output. Never send the credential off loopback.
    conn = http.client.HTTPConnection("127.0.0.1", 47832, timeout=15)
    try:
        conn.request("GET", "/tracks" + path, headers={"Authorization": "Bearer " + secret})
        response = conn.getresponse()
        if response.status != 200:
            raise RuntimeError(f"HTTP {response.status}")
        if path and response.getheader("Content-Type") != "image/jpeg":
            raise ValueError("Expected JPEG")
        return response.read()
    finally:
        conn.close()


def run(output):
    os.umask(0o077)
    output.mkdir(mode=0o700)
    secret = (Path.home() / ".aeq-library" / "token").read_text().strip()
    if not re.fullmatch(r"[A-Za-z0-9_-]{32,128}", secret):
        raise ValueError("Invalid library configuration")
    songs = json.loads(get("", secret))
    if not songs:
        raise ValueError("Empty catalog")
    albums = {}
    for song in songs:
        key = song["id"]
        if not re.fullmatch("[a-f0-9]{64}", key):
            raise ValueError("Invalid track ID")
        data = get("/" + key + "/artwork", secret)
        if not data.startswith(b"\xff\xd8") or not data.endswith(b"\xff\xd9"):
            raise ValueError("Invalid JPEG")
        subprocess.run(["ffmpeg", "-v", "error", "-xerror", "-f", "mjpeg", "-i", "pipe:0",
                        "-frames:v", "1", "-f", "null", "-"], input=data, check=True)
        albums.setdefault(song["album"], song)
        (output / (key + ".jpg")).write_bytes(data)
    ordered = list(albums.values()) + [song for song in songs if song not in albums.values()]
    (output / "songs.json").write_text(json.dumps(ordered))
    print(f"PASS {len(songs)} authenticated JPEG responses across {len(albums)} albums")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("output", type=Path)
    run(parser.parse_args().output)
