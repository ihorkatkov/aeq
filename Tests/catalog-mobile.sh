#!/bin/bash
# Headless iPhone 17 UI smoke with the real library API, isolated Keychain and
# --qa-switch transports (neither FileTransport nor Receiver starts audio).
set -euo pipefail
cd "$(dirname "$0")/.."
axe=${AXE_BIN:-axe}
command -v "$axe" >/dev/null
app=${1:-.build/Check/Build/Products/Debug-iphonesimulator/AEQPocket.app}
test -f "$app/AEQPocket.debug.dylib"
work=$(mktemp -d "$PWD/.build/catalog-test.XXXXXX")
export AXE_DEVICE_SET_PATH="$work/devices"
mkdir "$AXE_DEVICE_SET_PATH"
sim() { xcrun simctl --set "$AXE_DEVICE_SET_PATH" "$@"; }
id=$(sim create AEQCatalogQA com.apple.CoreSimulator.SimDeviceType.iPhone-17 "${AEQ_RUNTIME:-com.apple.CoreSimulator.SimRuntime.iOS-27-3}")
cleanup() {
  if [[ -n "${server:-}" ]]; then kill "$server" 2>/dev/null || true; fi
  sim shutdown "$id" >/dev/null 2>&1 || true
  sim delete "$id"
  rm -rf "$work"
}
trap cleanup EXIT
sim boot "$id"
sim install "$id" "$app"
act() { "$axe" "$@" --udid "$id"; }
launch() {
  sim launch --terminate-running-process "$id" "${AEQ_MOBILE_BUNDLE_ID:-local.aeq.pocket}" --qa-switch --qa-live --qa-catalog playing
}
expect() {
  for ((i=0;i<20;i++)); do
    if act describe-ui >"$work/tree" && jq -e --arg term "$1" '[.. | objects | (.AXLabel, .AXValue) | strings | . == $term] | any' "$work/tree" >/dev/null; then return; fi
    sleep 0.4
  done
  echo "Missing $1" >&2
  exit 1
}
for track in 'North Light' 'First Sky'; do
  ffmpeg -loglevel error -f lavfi -i "sine=frequency=440:duration=18" -af volume=16dB -ac 2 -metadata title="$track" \
    -metadata artist="Test Studio" -metadata album=Glass "$work/$track.flac"
  python3 -I Server/library.py --root "$work/songs" import "$work/$track.flac"
done
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
token=$(openssl rand -hex 16)
AEQ_LIBRARY_TOKEN=$token python3 -I Server/library.py --root "$work/songs" serve --port "$port" &
server=$!
launch
expect 'Connect your music'
act tap -x 330 -y 362
sleep 1
for n in {1..5}; do act key 42; done
act type "$port"
expect "http://127.0.0.1:$port"
act tap -x 120 -y 411
act type "$token"
sleep 1
kill -0 "$server"
act tap --label Connect --element-type Button
expect 'First Sky'
act tap -x 120 -y 220
expect 'Pause Library'
act tap --label 'First Sky, Test Studio'
expect 'Collapsed'
act tap --label Pause
expect 'Play'
act tap --label Original
sleep 0.4
act tap --label Play
expect 'Pause'
sleep 0.4
act describe-ui | jq -e '.. | objects | select(.AXLabel == "Original" and .AXValue == "Selected")' >/dev/null
act tap --label Processed
act tap -x 120 -y 790
expect 'Presence'
sleep 0.6
act swipe --start-x 191 --start-y 608 --end-x 229 --end-y 608
expect 'Discard'
act tap --label Save
expect 'Saved to library'
act tap --label Reset
expect 'Discard'
act tap --label Discard
sleep 0.5
act describe-ui | jq -e '.. | objects | select(.AXLabel == "Bass" and (.AXValue | tonumber) != 0)' >/dev/null
act tap --label Spatial
expect 'Crossfeed'
act tap --label Output
expect 'Gain'
gain() {
  act describe-ui | jq -r '.. | objects | select(.AXLabel == "Gain" and .type == "Slider") | .AXValue'
}
gain_y=$(jq -r '.. | objects | select(.AXLabel == "Gain" and .type == "Slider") | (.frame.y + .frame.height/2)' "$work/tree")
baseline=$(gain)
[[ "$baseline" == -* ]]
act swipe --start-x 220 --start-y "$gain_y" --end-x 145 --end-y "$gain_y"
expect 'Discard'
[[ $(gain) != "$baseline" ]]
act tap -x 330 -y "$gain_y" --count 2
sleep 0.6
[[ $(gain) == "$baseline" ]]
act tap --label Reset
expect 'Discard'
act tap -x 55 -y 88
expect 'Pause Library'
act tap -x 120 -y 300
expect 'North Light, Test Studio'
act tap -x 120 -y 220
expect 'First Sky, Test Studio'
act tap --label 'First Sky, Test Studio'
expect 'Restore draft'
act tap --label 'Restore draft'
expect 'Unsaved'
act tap -x 55 -y 88
expect 'Pause Library'
act tap --label Stream
expect 'Listen to Mac'
expect 'Pause Library'
act tap --label 'Listen to Mac' --element-type Button
expect 'Play Library'
act tap --label Library
expect 'Stream · Live'
act tap -x 120 -y 300
expect 'North Light, Test Studio'
expect 'Pause Library'
launch
expect 'North Light'
echo 'PASS Library tap-to-play, player, tuning, save, Stream peek, handoff both ways and saved login'
