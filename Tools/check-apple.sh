#!/bin/bash
# Compile both native targets without opening them or changing playback.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $(uname -s) != Darwin ]]; then
    echo "Run on macOS with Xcode 16+ and the iOS simulator SDK." >&2
    exit 1
fi
project=(-project AEQ.xcodeproj -derivedDataPath "$PWD/.build/Check")
xcodebuild "${project[@]}" -scheme AEQ -configuration Debug -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO build
xcodebuild "${project[@]}" -scheme AEQPocket -configuration Debug -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
# The test translation unit substitutes all HAL calls before importing production code.
xcrun clang -fobjc-arc -fblocks -mmacosx-version-min=14.4 -ICore \
    Mac/Capture/Tests/Lifecycle.m Core/PlinkDSP.c -framework Foundation -framework CoreAudio \
    -o .build/Check/lifecycle
nm -u .build/Check/lifecycle > .build/Check/lifecycle.symbols
if grep -E '(^|[[:space:]])_?Audio(Hardware|Device|Object)' .build/Check/lifecycle.symbols; then
    echo "Unexpected real HAL call in isolated test" >&2
    exit 1
fi
.build/Check/lifecycle
# Exercise the shared iPhone state rules on the host without opening Simulator.
xcrun swiftc Core/Headphone.swift iOS/PlaybackState.swift Tests/PhoneState.swift -o .build/Check/phone-state
.build/Check/phone-state
xcodebuild "${project[@]}" -scheme AEQ -configuration Release -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO build
mac_bundle="$PWD/.build/Check/Build/Products/Release/AEQ.app"
test -x "$mac_bundle/Contents/PlugIns/AEQWidget.appex/Contents/MacOS/AEQWidget"
[[ "$(plutil -extract NSExtension.NSExtensionPointIdentifier raw "$mac_bundle/Contents/PlugIns/AEQWidget.appex/Contents/Info.plist")" == com.apple.widgetkit-extension ]] || exit 1
[[ "$(plutil -extract CFBundleIdentifier raw "$mac_bundle/Contents/PlugIns/AEQWidget.appex/Contents/Info.plist")" == local.aeq.audio.widget ]] || exit 1
host_group=$(plutil -extract AEQAppGroup raw "$mac_bundle/Contents/Info.plist")
widget_group=$(plutil -extract AEQAppGroup raw "$mac_bundle/Contents/PlugIns/AEQWidget.appex/Contents/Info.plist")
[[ -n "$host_group" && "$host_group" == "$widget_group" && "$host_group" != *'$('* ]] || exit 1
[[ "$(plutil -extract CFBundleURLTypes.0.CFBundleURLSchemes.0 raw "$mac_bundle/Contents/Info.plist")" == aeq ]] || exit 1
python3 -I - <<'PY'
import plistlib
host = plistlib.loads(open("Mac/AEQ.entitlements.plist", "rb").read())
widget = plistlib.loads(open("Mac/Widget/AEQWidget.entitlements.plist", "rb").read())
assert widget.get("com.apple.security.app-sandbox") is True
assert host.get("com.apple.security.application-groups") == ["$(AEQ_APP_GROUP)"]
assert widget.get("com.apple.security.application-groups") == ["$(AEQ_APP_GROUP)"]
PY
grep -q 'CODE_SIGN_INJECT_BASE_ENTITLEMENTS = NO;' AEQ.xcodeproj/project.pbxproj
echo "PASS macOS embeds AEQWidget with sandbox + matching App Group ($host_group) and aeq:// scheme"
widget_qa=$(mktemp -d "$PWD/.build/Check/widget-qa.XXXXXX")
trap 'rm -rf "$widget_qa"' EXIT
"$PWD/.build/Check/Build/Products/Debug/AEQ.app/Contents/MacOS/AEQ" --qa "$widget_qa" --widget-test
xcodebuild "${project[@]}" -scheme AEQPocket -configuration Debug -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
for platform in iphonesimulator iphoneos; do
    bundle="$PWD/.build/Check/Build/Products/Debug-$platform/AEQPocket.app"
    [[ "$(plutil -extract NSSupportsLiveActivities raw "$bundle/Info.plist")" == true ]] || exit 1
    test -x "$bundle/PlugIns/AEQLive.appex/AEQLive"
    plutil -lint "$bundle/PrivacyInfo.xcprivacy"
    [[ "$(plutil -extract CFBundleIcons.CFBundlePrimaryIcon.CFBundleIconName raw "$bundle/Info.plist")" == AppIcon ]] || exit 1
    [[ "$(plutil -extract NSExtension.NSExtensionPointIdentifier raw "$bundle/PlugIns/AEQLive.appex/Info.plist")" == com.apple.widgetkit-extension ]] || exit 1
    echo "PASS $platform embeds the AEQ player Live Activity"
done
python3 -I Tests/Distribution.py "$PWD/.build/Check/Build/Products/Debug-iphoneos/AEQPocket.app"
bash Tests/stream.sh
python3 Tests/icons.py .build/Check/Build/Products/{Release/AEQ.app,Debug-iphoneos/AEQPocket.app,Debug-iphonesimulator/AEQPocket.app}
# Validate the actual bundled importer against a disposable store without touching the user's library.
(
    script=".build/Check/Build/Products/Release/AEQ.app/Contents/Resources/library.py"
    cmp Server/library.py "$script"
    work=$(mktemp -d "$PWD/.build/Check/import.XXXXXX")
    trap 'rm -rf "$work"' EXIT
    ffmpeg -v error -f lavfi -i sine=frequency=440:duration=2 "$work/fixture.wav"
    key=$(python3 -I "$script" --root "$work/store" import "$work/fixture.wav")
    cmp "$work/fixture.wav" "$work/store/$key"
    echo 'PASS Release bundle importer in isolated store'
)
