#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
work=$(mktemp -d "$PWD/.build/phone-catalog.XXXXXX")
trap 'rm -rf "$work"' EXIT
xcrun clang -ICore -c Core/PlinkDSP.c -o "$work/dsp.o"
xcrun swiftc -D LIBRARY_TEST -import-objc-header Shared/BlindMix.h -ICore Shared/{BlindABEngine,BlindPreview}.swift \
    Core/{Headphone,FileTransport,OwnedLibrary,LibraryClient}.swift Mac/RangeDecoder.swift \
    iOS/PlaybackState.swift Tests/PhoneCatalog.swift "$work/dsp.o" -o "$work/check"
python3 - "$work" <<'PYTHON'
import os, secrets, subprocess, sys, threading, time
from pathlib import Path
from Server import library
work = Path(sys.argv[1])
root = work / "songs"
library.initialize(root)
for hz in (440, 660):
    path = work / f"{hz}.wav"
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", f"sine=frequency={hz}:duration=2", "-ac", "2", path], check=True)
    library.ingest(root, path)
class Delayed(library.API):
    def media(self, *args):
        time.sleep(0.35)
        return super().media(*args)
token = secrets.token_hex(24)
with library.service(root, token, port=0) as server:
    server.RequestHandlerClass = Delayed
    threading.Thread(target=server.serve_forever, daemon=True).start()
    subprocess.run([work / "check"], check=True, env=dict(os.environ, CACHE=str(work / "cache"),
        TOKEN=token, URL="http://127.0.0.1:%d" % server.server_port))
PYTHON
