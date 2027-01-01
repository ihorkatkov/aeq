#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/plink-audio.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
sh Tests/DSP/run.sh
"${CC:-cc}" -std=c11 -O2 -Wall -Wextra -Werror -ICore Mac/Capture/Tests/StereoAdapter.c Core/PlinkDSP.c -lm -o "$tmp/adapter"
"$tmp/adapter"
python3 -B -m unittest discover -s Tests/Agent -v
"${CC:-cc}" -std=c11 -O2 -ICore Tests/Lab/fixture.c Core/PlinkDSP.c -lm -o "$tmp/fixture"
"$tmp/fixture" > "$tmp/reference.f32"
node Tests/Lab/test.cjs "$tmp/reference.f32"
"${CC:-cc}" -std=c11 -O2 -Wall -Wextra -Werror Tests/BlindMix.c Core/PlinkDSP.c -lm -o "$tmp/blind-mix"
"$tmp/blind-mix"
if command -v swiftc >/dev/null; then
    swiftc Core/Headphone.swift iOS/PlaybackState.swift Shared/BlindABEngine.swift Tests/BlindAB.swift -o "$tmp/blind-session"
    "$tmp/blind-session"
fi
