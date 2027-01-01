#!/bin/bash
# Headless B2 Cinema Stage Liquid Glass iOS regression checks.
# Never launches Simulator.app; uses a disposable CoreSimulator device set and cleans it up on exit.
set -euo pipefail
cd "$(dirname "$0")/../.."

echo "1/5 Checking B2 iOS UI & Dynamic Island invariants..."
if grep -En '"(Original|Processed|Show equalizer|Hide equalizer)"|ComparisonPill' iOS/AEQApp.swift iOS/Mobile.swift iOS/Player.swift; then
  echo "FAIL: Found banned Original/Processed or inline equalizer UI strings in iOS/" >&2
  exit 1
fi
grep -q 'struct B2OnSwitch' iOS/AEQApp.swift
grep -q 'struct B2BottomDockScrim' iOS/AEQApp.swift
grep -q 'Text("Sound & EQ")' iOS/Player.swift
grep -q 'Text("Up Next")' iOS/Player.swift
grep -q 'case playlists = "Playlists"' iOS/Player.swift
grep -q 'struct B2PlaylistMosaic' iOS/Player.swift
grep -q 'Label("Add to Playlist…"' iOS/Player.swift
grep -q 'let isPlaying: Bool' iOS/Island/ListeningActivity.swift
grep -q 'variableColor.iterative.dimInactiveLayers.nonReversing' iOS/Island/ListeningWidget.swift
echo "PASS B2 UI & Dynamic Island invariants (zero Original/Processed, B2OnSwitch, B2BottomDockScrim, EQ, Up Next, Playlists, animated Dynamic Island waveform)"

echo "2/5 Running iOS queue, playlists sync/offline cache, downloads, and C11 DSP transport checks..."
bash iOS/Tests/queue.sh
bash iOS/Tests/playlists.sh

echo "3/5 Building AEQPocket for iOS Simulator..."
mkdir -p .build
work=$(mktemp -d "$PWD/.build/b2-checks.XXXXXX")
simset="$work/simset"
device=""
cleanup() {
  if [ -n "$device" ]; then
    xcrun simctl --set "$simset" shutdown "$device" >/dev/null 2>&1 || true
    xcrun simctl --set "$simset" delete "$device" >/dev/null 2>&1 || true
  fi
  rm -rf "$work"
}
trap cleanup EXIT

derived="$PWD/.build/ios-b2-derived"
xcodebuild -project AEQ.xcodeproj -scheme AEQPocket -configuration Debug \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$derived" \
  CODE_SIGNING_ALLOWED=NO build >/dev/null

app="$derived/Build/Products/Debug-iphonesimulator/AEQPocket.app"
test -d "$app"
bundle=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$app/Info.plist")

echo "4/5 Running headless simulator handoff & B2 interactive state checks..."
mkdir -p "$simset"
runtime=$(xcrun simctl list runtimes available -j | python3 -c '
import json, sys
rts = [r for r in json.load(sys.stdin)["runtimes"] if r.get("platform") == "iOS" and r.get("isAvailable")]
rts.sort(key=lambda r: [int(x) for x in r["version"].split(".")])
print(rts[-1]["identifier"])
')
device=$(xcrun simctl --set "$simset" create "AEQ-B2-Check" com.apple.CoreSimulator.SimDeviceType.iPhone-17 "$runtime")
xcrun simctl --set "$simset" boot "$device"
xcrun simctl --set "$simset" bootstatus "$device" -b >/dev/null
xcrun simctl --set "$simset" install "$device" "$app"

# Verify --qa-b2 interactive state assertions (On/Off bypass, EQ draft/profile restore, queue, shuffle, repeat)
xcrun simctl --set "$simset" launch "$device" "$bundle" --qa-b2 player verify >/dev/null
data_dir=$(xcrun simctl --set "$simset" get_app_container "$device" "$bundle" data)
proof="$data_dir/tmp/aeq-b2-verify"
for _ in $(seq 1 40); do
  if [ -f "$proof" ]; then break; fi
  sleep 0.25
done
if [ ! -f "$proof" ]; then
  echo "FAIL: --qa-b2 verify did not write proof file" >&2
  exit 1
fi
cat "$proof"
echo ""
xcrun simctl --set "$simset" terminate "$device" "$bundle" >/dev/null 2>&1 || true

# Verify Library <-> Stream handoff, remote commands, interruption & route unplug
AXE_DEVICE_SET_PATH="$simset" bash Tests/switch-mobile.sh "$device"
xcrun simctl --set "$simset" terminate "$device" "$bundle" >/dev/null 2>&1 || true

echo "5/5 Verifying Dynamic Island safe-area edge-to-edge backdrop (Full Player + post-collapse Playlist/Library)..."
xcrun simctl --set "$simset" status_bar "$device" override --time "9:41" --batteryState charged --batteryLevel 100 --wifiBars 3 --cellularBars 4 >/dev/null

capture_check() {
  local name="$1"; shift
  xcrun simctl --set "$simset" terminate "$device" "$bundle" >/dev/null 2>&1 || true
  xcrun simctl --set "$simset" launch "$device" "$bundle" "$@" >/dev/null
  sleep 2.8
  xcrun simctl --set "$simset" io "$device" screenshot "$work/$name.png" >/dev/null
}

capture_check "player" --qa-b2 player bright-art
capture_check "playlist-collapsed" --qa-b2 playlist-detail bright-art collapse-test
capture_check "library-collapsed" --qa-b2 library collapse-test
xcrun simctl --set "$simset" terminate "$device" "$bundle" >/dev/null 2>&1 || true

swift - "$work" <<'SWIFT'
import Foundation
import ImageIO
import CoreGraphics

let dir = CommandLine.arguments[1]
let checks = ["player", "playlist-collapsed", "library-collapsed"]
var failed = false

for name in checks {
    let url = URL(fileURLWithPath: "\(dir)/\(name).png")
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
        fputs("FAIL: Could not read screenshot \(name).png\n", stderr)
        exit(1)
    }
    let w = img.width, h = img.height
    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    guard let ctx = CGContext(
        data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fputs("FAIL: Could not create CGContext for \(name)\n", stderr)
        exit(1)
    }
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    func rgbSum(_ x: Int, _ y: Int) -> Int {
        let i = (y * w + x) * 4
        return Int(bytes[i]) + Int(bytes[i + 1]) + Int(bytes[i + 2])
    }
    // Sample left/right margins in the Dynamic Island top safe area (y = 0..55 pt => 6..165 px at 3x)
    var topTotal = 0, topMin = Int.max, topCount = 0
    for y in stride(from: 6, to: min(165, h / 6), by: 6) {
        for x in [12, 24, w - 24, w - 12] {
            let s = rgbSum(x, y)
            topTotal += s
            if s < topMin { topMin = s }
            topCount += 1
        }
    }
    // Sample just below the top safe area (y = 195..225 px) to ensure no sharp black-to-backdrop step
    var belowTotal = 0, belowCount = 0
    for y in stride(from: 195, to: 225, by: 6) {
        for x in [12, 24, w - 24, w - 12] {
            belowTotal += rgbSum(x, y)
            belowCount += 1
        }
    }
    // Sample bottom home-indicator safe-area margins
    var botTotal = 0, botMin = Int.max, botCount = 0
    for y in stride(from: max(0, h - 90), to: h - 6, by: 6) {
        for x in [12, 24, w - 24, w - 12] {
            let s = rgbSum(x, y)
            botTotal += s
            if s < botMin { botMin = s }
            botCount += 1
        }
    }
    let topAvg = Double(topTotal) / Double(max(1, topCount))
    let belowAvg = Double(belowTotal) / Double(max(1, belowCount))
    let botAvg = Double(botTotal) / Double(max(1, botCount))
    print(String(format: "CHECK %@ (%dx%d): topAvg=%.1f topMin=%d belowAvg=%.1f botAvg=%.1f botMin=%d",
                 name, w, h, topAvg, topMin, belowAvg, botAvg, botMin))
    if topAvg < 45 || topMin < 30 || botAvg < 28 || botMin < 18 {
        fputs("FAIL: Solid black safe-area band detected in \(name) (topAvg=\(topAvg), topMin=\(topMin), botAvg=\(botAvg), botMin=\(botMin))\n", stderr)
        failed = true
    }
    // Verify top safe area matches ambient backdrop below it (no abrupt black cliff)
    if belowAvg - topAvg > 55 {
        fputs("FAIL: Sharp brightness cliff at top safe area in \(name) (topAvg=\(topAvg), belowAvg=\(belowAvg))\n", stderr)
        failed = true
    }
}
if failed { exit(1) }
print("PASS Dynamic Island top & bottom safe-area edge-to-edge backdrop verified on all states")
SWIFT

echo "PASS all B2 iOS checks"
