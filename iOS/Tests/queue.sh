#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p .build
work=$(mktemp -d "$PWD/.build/queue-transport.XXXXXX")
trap 'rm -rf "$work"' EXIT
xcrun swiftc Core/Headphone.swift iOS/PlaybackState.swift iOS/Tests/ListeningQueue.swift -o "$work/queue"
"$work/queue"
xcrun clang -ICore -c Core/PlinkDSP.c -o "$work/dsp.o"
xcrun swiftc -D LIBRARY_TEST -import-objc-header Shared/BlindMix.h -ICore Shared/{BlindABEngine,BlindPreview}.swift \
    Core/{Headphone,FileTransport,OwnedLibrary,LibraryClient}.swift Mac/RangeDecoder.swift \
    iOS/PlaybackState.swift iOS/Tests/QueueTransport.swift "$work/dsp.o" -o "$work/check"
python3 - "$work" <<'PYTHON'
import os, secrets, subprocess, sys, threading, time
from pathlib import Path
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
class Delayed(library.API):
    def media(self, *args):
        time.sleep(0.35)
        try:
            return super().media(*args)
        except (BrokenPipeError, ConnectionResetError):
            # Reordering cancels the previous speculative download.
            return
token = secrets.token_hex(24)
with library.service(root, token, port=0) as server:
    server.RequestHandlerClass = Delayed
    threading.Thread(target=server.serve_forever, daemon=True).start()
    subprocess.run([work / "check"], check=True, env=dict(os.environ, CACHE=str(work / "cache"),
        TOKEN=token, URL="http://127.0.0.1:%d" % server.server_port))
subprocess.run([work / "check", "--offline"], check=True, env=dict(os.environ, CACHE=str(work / "cache")))
PYTHON
