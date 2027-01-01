#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
xcodebuild -project AEQ.xcodeproj -scheme AEQ -configuration Debug -destination 'platform=macOS' \
  -derivedDataPath "$PWD/.build/Check" CODE_SIGNING_ALLOWED=NO build -quiet
app="$PWD/.build/Check/Build/Products/Debug/AEQ.app/Contents/MacOS/AEQ"
binary="$app.debug.dylib"
[[ -f "$binary" ]] || binary="$app"
grep -aq -- '--paste-test' "$binary" || { echo 'Rebuild Debug first'; exit 1; }
home=$(mktemp -d "$PWD/.build/paste.XXXXXX")
trap 'rm -rf "$home"' EXIT
cc -std=c11 -O2 -ICore Tests/Lab/fixture.c Core/PlinkDSP.c -lm -o "$home/render"
"$home/render" > "$home/ref"
node Tests/Lab/test.cjs "$home/ref" "$home/legacy"
node PersonalProfile/test-session.cjs "$home/profile"
ffmpeg -v error -f lavfi -i "anoisesrc=seed=257:r=48000:d=1:a=0.05" -f lavfi -i "anoisesrc=seed=258:r=48000:d=1:a=0.05" -filter_complex amerge -c:a pcm_f32le "$home/noise.wav"
HOME="$home" "$app" --qa "$home" --paste-test
