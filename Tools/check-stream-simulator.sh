#!/bin/bash
# Optional native UI smoke test. Use a private iPhone 17, never the active device.
set -euo pipefail
cd "$(dirname "$0")/.."
axe=${AXE_BIN:-axe}
command -v "$axe" >/dev/null || { echo "Install the AXe CLI or set AXE_BIN." >&2; exit 1; }
mkdir -p .build
work=$(mktemp -d "$PWD/.build/phone-test.XXXXXX")
export AXE_DEVICE_SET_PATH="$work/devices"
mkdir "$AXE_DEVICE_SET_PATH"
sim() { xcrun simctl --set "$AXE_DEVICE_SET_PATH" "$@"; }
id=$(sim create AEQStreamQA com.apple.CoreSimulator.SimDeviceType.iPhone-17 "${AEQ_RUNTIME:-com.apple.CoreSimulator.SimRuntime.iOS-27-3}")
cleanup() {
  sim shutdown "$id" >/dev/null 2>&1 || true
  sim delete "$id"
}
trap cleanup EXIT
sim boot "$id"
xcodebuild -project AEQ.xcodeproj -scheme AEQPocket -configuration Debug -derivedDataPath "$work/build" \
  -destination 'generic/platform=iOS Simulator' CODE_SIGN_IDENTITY=- build > "$work/build.log"
bundle=$(plutil -extract CFBundleIdentifier raw "$work/build/Build/Products/Debug-iphonesimulator/AEQPocket.app/Info.plist")
sim install "$id" "$work/build/Build/Products/Debug-iphonesimulator/AEQPocket.app"
root=$(sim get_app_container "$id" "$bundle" data)
[[ "$root" == "$AXE_DEVICE_SET_PATH"/* ]] || exit 1
mkdir -p "$root/tmp"
pipe="$root/tmp/aeq-qa-pipe"
mkfifo -m 600 "$pipe"
act() { "$axe" "$@" --udid "$id"; }
choose_profile() {
  act tap --label "${2:-Headphone profile}"
  sleep 0.6
  act tap --label "$1"
  sleep 0.6
}
# Read the actual slider, selected comparison button or preset from the AX tree.
inspect_control() {
  python3 - "$work/$1.ax" "$2" "$3" <<'PYTHON'
import json
import sys

role = "AXButton" if sys.argv[3] == "selected" else "AXSlider"
if sys.argv[2] in ("Quick preset", "Stream details"):
    role = "AXPopUpButton"
if sys.argv[2] == "Show equalizer":
    role = "AXButton"

def controls(tree):
    if isinstance(tree, list):
        for item in tree:
            yield from controls(item)
    if isinstance(tree, dict):
        if tree.get("role") == role and tree.get("AXLabel") == sys.argv[2]:
            yield tree
        yield from controls(tree.get("children"))

with open(sys.argv[1]) as source:
    item = next(controls(json.load(source)))
if role in ("AXButton", "AXPopUpButton"):
    expected = "Selected" if sys.argv[3] == "selected" else sys.argv[3]
    assert item["AXValue"] == expected, (sys.argv[2], item["AXValue"])
    frame = item["frame"]
    assert min(frame["height"], frame["width"]) >= 44, frame
    if sys.argv[2] != "Show equalizer":
        assert frame["y"] > 670, frame
elif sys.argv[3] == "center":
    frame = item["frame"]
    print(round(frame["y"] + frame["height"] / 2))
elif sys.argv[3] == "readout":
    frame = item["frame"]
    print(round(frame["x"] + frame["width"] - 30))
else:
    assert item["AXValue"] == float(sys.argv[3]), (sys.argv[2], item["AXValue"], sys.argv[3])
PYTHON
}

for mode in safety control; do
  bash Tests/stream.sh "--sim-$mode" "$pipe" >"$work/$mode.log" 2>&1 &
  server=$!
  if [[ "$mode" == safety ]]; then
    sim launch --terminate-running-process "$id" "$bundle" --qa-control --qa-safety
  else
    sim launch --terminate-running-process "$id" "$bundle" --qa-control
  fi
  # Include the time swiftc needs for the fixture on a cold machine.
  for _ in {1..45}; do
    sleep 1
    if [[ "$mode" == safety ]]; then
      [[ -f "$root/tmp/aeq-qa-safety" ]] && break
    else
      act describe-ui --minimal-keys > "$work/$mode.ax" || continue
      grep -q '"Show equalizer"' "$work/$mode.ax" && break
    fi
  done
  if [[ "$mode" == safety ]]; then
    grep -qx verified "$root/tmp/aeq-qa-safety"
    cp "$root/tmp/aeq-qa-safety" "$work/receiver-proof"
    echo "PASS iPhone verified stereo Float32 and AAC, disconnect, 401 and post-503 buffer refill"
  else
    grep -q '"Show equalizer"' "$work/$mode.ax"
    sim io "$id" screenshot "$work/stream-player.png"
    act tap --label Original
    sleep 0.6
    act describe-ui --minimal-keys > "$work/live-original.ax"
    inspect_control live-original Original selected
    act tap --label Processed
    sleep 0.6
    act tap --label "Stream details"
    sleep 0.8
    act tap --label "Mute Mac"
    sleep 0.6
    act describe-ui --minimal-keys > "$work/live-muted.ax"
    inspect_control live-muted Processed selected
    inspect_control live-muted "Stream details" "Lossless, Mac muted"
    grep -q '"AirPlay"' "$work/live-muted.ax"
    act tap --label "Show equalizer"
    sleep 0.6
    act tap --label "Stereo, Space & Boost"
    sleep 1
    choose_profile "AirPods Pro"
    act describe-ui --minimal-keys > "$work/remote-pinned.ax"
    inspect_control remote-pinned Boost 0
    grep -Eq '"AXValue"[[:space:]]*:[[:space:]]*"AirPods Pro"' "$work/remote-pinned.ax"
    choose_profile "Sony WH" "Quick preset"
    act describe-ui --minimal-keys > "$work/remote-quick.ax"
    inspect_control remote-quick Boost 0
    inspect_control remote-quick "Quick preset" "Sony WH"
    echo "PASS Quick preset switched headphones over HTTP while Boost stayed open"
    choose_profile "Flat"
    # Comparison and playback must stay in thumb reach as the EQ scrolls.
    original_size=$(sim ui "$id" content_size)
    sim ui "$id" content_size accessibility-medium
    sleep 1.5
    act swipe --start-x 75 --start-y 582 --end-x 75 --end-y 170 --duration 0.6
    sleep 1
    for action in Original Processed; do
      act tap --label "$action"
      sleep 1
      act describe-ui --minimal-keys > "$work/compare-$action.ax"
      grep -q '"Tuning options"' "$work/compare-$action.ax"
      inspect_control "compare-$action" "$action" selected
      inspect_control "compare-$action" Boost 0
    done
    [[ "$(inspect_control compare-Original Boost center)" == "$(inspect_control compare-Processed Boost center)" ]] || exit 1
    sim ui "$id" content_size "$original_size"
    sleep 1
    echo "PASS bottom comparison buttons over HTTP at Accessibility Medium"
    act tap --label "Stereo, Space & Boost"
    sleep 1
    choose_profile "Aventho Deep"
    # Resolve the current slider row from accessibility, independent of chart height.
    act describe-ui --minimal-keys > "$work/tuning.ax"
    bass_y=$(inspect_control tuning Bass center)
    act swipe --start-x 209 --start-y "$bass_y" --end-x 251 --end-y "$bass_y" --duration 1.6
    sleep 1
    sim io "$id" screenshot "$work/controls.png"
    act tap -x "$(inspect_control tuning Bass readout)" -y "$bass_y"
    sleep 0.8
    act tap --label "Increase Bass"
    sleep 0.75
    act describe-ui --minimal-keys > "$work/stream-fine.ax"
    inspect_control stream-fine Bass 3.5
    act tap --label "Decrease Bass"
    sleep 0.75
    act tap --label "Done adjusting Bass"
    sleep 0.5
    act describe-ui --minimal-keys > "$work/stream-restored.ax"
    inspect_control stream-restored Bass 3.25
    echo "PASS Stream inline Bass 3.25 → 3.5 → 3.25"
    act tap --label "Save Aventho Deep on iPhone"
    act describe-ui --minimal-keys > "$work/saved.ax"
    grep -q 'Saved on iPhone' "$work/saved.ax"
    choose_profile "Sony WH"
    sleep 0.5
    choose_profile "Aventho Deep"
    sleep 0.5
    sim io "$id" screenshot "$work/recalled.png"
  fi
  wait "$server"
done
grep 'PASS Simulator HTTP controls confirmed by Mac' "$work/control.log"
grep 'PASS authenticated Mac speaker mute' "$work/control.log"
grep 'PASS synthetic Mac capture resumed' "$work/safety.log"
echo "PASS iOS lossless and AAC decode, route loss, HTTP 401 and automatic recovery after 503. Evidence in $work"

# The loopback server has exited. A failed edit must preserve the player and
# the last confirmed profile. A stale revision must never become writable.
act tap --label "Show player"
sleep 0.8
act describe-ui --minimal-keys > "$work/outage-before.ax"
sim io "$id" screenshot "$work/outage-before.png"
inspect_control outage-before "Quick preset" "Aventho Deep"
act tap --label Original
for _ in {1..20}; do
  sleep 0.5
  act describe-ui --minimal-keys > "$work/outage-player.ax"
  grep -q '"Mac offline"' "$work/outage-player.ax" && break
done
sim io "$id" screenshot "$work/outage-player.png"
act tap --label "Show equalizer"
sleep 0.7
act describe-ui --minimal-keys > "$work/outage-editor.ax"
grep -q '"Last confirmed settings"' "$work/outage-editor.ax"
sim io "$id" screenshot "$work/outage-editor.png"
act tap --label "Show player"
sleep 0.7
act describe-ui --minimal-keys > "$work/outage-return.ax"
sim io "$id" screenshot "$work/outage-return.png"
python3 - "$work" <<'PYTHON'
from pathlib import Path
import json
import sys

def walk(nodes):
    if isinstance(nodes, list):
        for node in nodes:
            yield from walk(node)
    if isinstance(nodes, dict):
        if nodes.get("AXLabel"):
            yield nodes["AXLabel"], nodes
        yield from walk(nodes.get("children"))

def read(name):
    return dict(walk(json.loads((Path(sys.argv[1]) / ("outage-" + name + ".ax")).read_text())))

before = read("before")
for stage in ("player", "return"):
    offline = read(stage)
    assert {"Mac audio", "Mac offline", "Reconnect", "Retry", "Show equalizer"} <= offline.keys()
    assert "Show player" not in offline
    for label in ("Original", "Processed", "Quick preset"):
        assert not offline[label]["enabled"], label
        assert offline[label]["AXValue"] == before[label]["AXValue"], label
    assert offline["Show equalizer"]["AXValue"] == before["Show equalizer"]["AXValue"]
    assert offline["Reconnect"]["frame"] == before["Play"]["frame"]
print("PASS server exit during playback controls preserved player, read-only EQ and Reconnect")
PYTHON

# Real ActivityKit and AppIntent dispatch. The seeded player never opens an
# audio device or URL. These coordinates apply only to this private iPhone 17.
proof="$root/tmp/aeq-qa-activity"
sim terminate "$id" "$bundle"
sim keychain "$id" reset
sim launch --terminate-running-process "$id" "$bundle" --qa-live --qa-island --qa-song
sleep 3
act button home
sleep 1
act swipe --start-x 75 --start-y 1 --end-x 75 --end-y 805 --duration 0.6
sleep 1
act describe-ui --minimal-keys > "$work/activity-permission.ax"
if grep -q 'Allow Live Activities from AEQ Mobile' "$work/activity-permission.ax"; then
  act tap --label "Allow"
  sleep 1
elif grep -q 'continue to allow Live Activities from AEQ Mobile' "$work/activity-permission.ax"; then
  act tap --label "Always Allow"
  sleep 1
fi
sim io "$id" screenshot --mask=black "$work/lock.png"
act button home
sleep 2.7
sim io "$id" screenshot --mask=black "$work/compact.png"
open_island() {
  local evidence=$1
  for _ in {1..8}; do
    act describe-ui --minimal-keys > "$evidence" || continue
    # The app itself also has ±15 s buttons. Wait for SpringBoard, and
    # require the extension's preset label before tapping the Island.
    if grep -q 'Preset ' "$evidence" && grep -q 'Back 15 seconds' "$evidence"; then
      return 0
    fi
    # SpringBoard can omit the Island window from its main accessibility
    # tree. AXe can still inspect the actual buttons at their tap points.
    if grep -q '"Dock"' "$evidence" && grep -q '"AEQ Mobile"' "$evidence"; then
      if act describe-ui --minimal-keys --point 243,77 > "$evidence.preset" 2>/dev/null &&
         grep -q 'Preset .*previous' "$evidence.preset" &&
         act describe-ui --minimal-keys --point 125,132 > "$evidence.back" 2>/dev/null &&
         grep -q 'Back 15 seconds' "$evidence.back"; then
        return 0
      fi
      act touch -x 200 -y 32 --down --up --delay 0.9
    elif grep -q 'Night Drive, City Lights' "$evidence"; then
      act touch -x 200 -y 32 --down --up --delay 0.9
    fi
    sleep 0.6
  done
  echo "Dynamic Island did not expand" >&2
  return 1
}
for button in pause forward back play; do
  open_island "$work/$button.ax"
  sim io "$id" screenshot --mask=black "$work/before-$button.png"
  case "$button" in
    pause) x=200; expected="pause false 78" ;;
    forward) x=277; expected="forward false 93" ;;
    back) x=125; expected="back false 78" ;;
    play) x=200; expected="play true 78" ;;
  esac
  act tap -x "$x" -y 132
  for _ in {1..20}; do
    if [[ -f "$proof" ]] && grep -qx "$expected" "$proof"; then break; fi
    sleep 0.25
  done
  grep -qx "$expected" "$proof"
  sleep 2
done
echo "PASS Dynamic Island, Lock Screen and actual playback intents with seeded player state"

# Now exercise the actual authenticated profile controller from the Island.
bash Tests/stream.sh --sim-island "$pipe" >"$work/island-server.log" 2>&1 &
server=$!
sim launch --terminate-running-process "$id" "$bundle" --qa-control --qa-island --qa-song
for _ in {1..45}; do
  sleep 1
  act describe-ui --minimal-keys > "$work/profile-ready.ax" || continue
  grep -q '"Show equalizer"' "$work/profile-ready.ax" && break
done
grep -q '"Show equalizer"' "$work/profile-ready.ax"
act button home
# Give SpringBoard time to replace the preceding transport fixture. During
# the transition, accessibility can already expose the new Island's labels.
sleep 2.7
changes=0
for next in clarity deep airpods sony flat previous restored; do
  open_island "$work/profile-$next.ax"
  sleep 0.4
  sim io "$id" screenshot --mask=black "$work/before-$next.png"
  if [[ "$next" == previous ]]; then x=243; else x=347; fi
  act tap -x "$x" -y 77
  changes=$((changes + 1))
  for _ in {1..100}; do
    [[ $(grep -c 'PASS authenticated Island preset' "$work/island-server.log" || true) == "$changes" ]] && break
    kill -0 "$server" 2>/dev/null || break
    sleep 0.25
  done
  if [[ $(grep -c 'PASS authenticated Island preset' "$work/island-server.log" || true) != "$changes" ]]; then
    echo "Missing Mac confirmation after the $next preset tap" >&2
    wait "$server" || true
    exit 1
  fi
  sleep 1.8
done
wait "$server"
grep 'PASS authenticated Island preset' "$work/island-server.log"
[[ $(grep -c 'PASS authenticated Island preset' "$work/island-server.log") == 7 ]] || exit 1

bash Tests/switch-mobile.sh "$id"

# Verify the replacement Library and Stream controls at larger type sizes.
sim ui "$id" content_size accessibility-medium
sim launch --terminate-running-process "$id" "$bundle" --qa-owned
sleep 2
act describe-ui --minimal-keys > "$work/owned.ax"
grep -q '"Play Library"' "$work/owned.ax"
grep -q '"Stream"' "$work/owned.ax"
grep -q '"Library"' "$work/owned.ax"
act tap --label "Northern Tide, Studio Sessions"
sleep 1
act describe-ui --minimal-keys > "$work/owned.ax"
sim launch --terminate-running-process "$id" "$bundle" --qa-live
sleep 2
act describe-ui --minimal-keys > "$work/live-large.ax"
grep -q '"Pause"' "$work/live-large.ax"
grep -q '"Library"' "$work/live-large.ax"
python3 - "$work/owned.ax" "$work/live-large.ax" <<'PYTHON'
import json, sys

def buttons(tree):
    if isinstance(tree, list):
        for node in tree:
            yield from buttons(node)
    if isinstance(tree, dict):
        if tree.get("role") in ("AXButton", "AXPopUpButton"):
            yield tree
        yield from buttons(tree.get("children"))

for path, labels in zip(sys.argv[1:], [("Play", "Next track"), ("Pause", "Original", "Processed", "Stream details")]):
    nodes = json.load(open(path))
    frames = {node["AXLabel"]: node["frame"] for node in buttons(nodes) if node.get("AXLabel") in labels}
    assert set(frames) == set(labels), frames
    boxes = []
    for frame in frames.values():
        x, y, w, h = (frame[key] for key in ("x", "y", "width", "height"))
        assert min(w, h) >= 44 and x >= 0 and y >= 0 and x+w <= 403 and y+h <= 875, frame
        for left, top, right, bottom in boxes:
            assert x >= right or x+w <= left or y >= bottom or y+h <= top, frames
        boxes.append((x, y, x+w, y+h))
PYTHON
echo "PASS Library and Stream transport bounds and hit targets at larger text"
