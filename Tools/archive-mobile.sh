#!/bin/bash
# Local by default. Only --upload-internal sends a signed build to TestFlight.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
usage() {
  echo "Usage: $0 [--check | --signed TEAM_ID BUNDLE_ID BUILD_NUMBER | --upload-internal TEAM_ID BUNDLE_ID BUILD_NUMBER]" >&2
  exit 2
}
mode=${1:---check}
case "$mode" in
  --check)
    [[ $# -le 1 ]] || usage
    flags=(CODE_SIGNING_ALLOWED=NO)
    ;;
  --signed|--upload-internal)
    [[ $# == 4 && $2 =~ ^[A-Z0-9]{10}$ && $3 =~ ^[a-zA-Z0-9-]+(\.[a-zA-Z0-9-]+)+$ && $4 =~ ^[1-9][0-9]*$ ]] || usage
    [[ "$3" != local.aeq.pocket ]] || usage
    flags=(DEVELOPMENT_TEAM="$2" AEQ_MOBILE_BUNDLE_ID="$3" CURRENT_PROJECT_VERSION="$4" -allowProvisioningUpdates)
    ;;
  *) usage ;;
esac
mkdir -p .build
work=$(mktemp -d "$PWD/.build/iphone-archive.XXXXXX")
archive="$work/AEQ Mobile.xcarchive"
echo "Build log at $work/archive.log"
if ! xcodebuild -project AEQ.xcodeproj -scheme AEQPocket -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$PWD/.build/Check" \
    -archivePath "$archive" "${flags[@]}" archive >"$work/archive.log" 2>&1; then
  grep -m 5 'error:' "$work/archive.log" >&2 || true
  exit 1
fi
app="$archive/Products/Applications/AEQPocket.app"
live="$app/PlugIns/AEQLive.appex"
test -x "$app/AEQPocket"
test -x "$live/AEQLive"
test -s "$app/Assets.car"
plutil -lint "$app/PrivacyInfo.xcprivacy"
read_key() { plutil -extract "$2" raw "$1/Info.plist"; }
bundle=$(read_key "$app" CFBundleIdentifier)
build=$(read_key "$app" CFBundleVersion)
require_key() {
  local actual
  actual=$(read_key "$1" "$2")
  if [[ "$actual" != "$3" ]]; then
    echo "Unexpected $2 in ${1##*/}. Aborting distribution." >&2
    exit 1
  fi
}
version=$(read_key "$app" CFBundleShortVersionString)
require_key "$live" CFBundleIdentifier "$bundle.live"
require_key "$live" CFBundleVersion "$build"
require_key "$live" CFBundleShortVersionString "$version"
require_key "$app" CFBundleIcons.CFBundlePrimaryIcon.CFBundleIconName AppIcon
require_key "$app" NSSupportsLiveActivities true
require_key "$app" ITSAppUsesNonExemptEncryption false
[[ -n "$(read_key "$app" NSCameraUsageDescription)" ]] || exit 1
require_key "$app" UIBackgroundModes.0 audio
require_key "$app" CFBundleURLTypes.0.CFBundleURLSchemes.0 aeq
require_key "$app" NSBonjourServices.0 _aeq._tcp
require_key "$live" NSExtension.NSExtensionPointIdentifier com.apple.widgetkit-extension
for target in "$app" "$live"; do
  require_key "$target" CFBundleSupportedPlatforms.0 iPhoneOS
  binary="$target/$(read_key "$target" CFBundleExecutable)"
  lipo "$binary" -verify_arch arm64
  if LC_ALL=C grep -aEq -- '--qa-(safety|island|control|files)|aeq-qa-pipe|Silent Studio\.wav' "$binary"; then
    echo "Unexpected Simulator fixture in the device archive." >&2
    exit 1
  fi
done
if [[ "$mode" != --check ]]; then
  require_key "$app" CFBundleIdentifier "$3"
  require_key "$app" CFBundleVersion "$4"
  codesign --verify --deep --strict "$app"
  codesign --verify --strict "$live"
  echo "Verified both local signatures."
else
  echo "Unsigned build check only. This archive cannot be installed or distributed."
fi
echo "PASS $bundle build $build and its Live Activity in $archive"

if [[ "$mode" == --upload-internal ]]; then
  options="$work/Internal.plist"
  plutil -create xml1 "$options"
  plutil -insert teamID -string "$2" "$options"
  plutil -insert method -string app-store-connect "$options"
  plutil -insert destination -string upload "$options"
  plutil -insert testFlightInternalTestingOnly -bool YES "$options"
  plutil -insert signingStyle -string automatic "$options"
  plutil -insert manageAppVersionAndBuildNumber -bool NO "$options"
  echo "Uploading $bundle build $build for internal TestFlight testing."
  if ! xcodebuild -exportArchive -archivePath "$archive" -exportPath "$work/upload" \
      -exportOptionsPlist "$options" -allowProvisioningUpdates >"$work/upload.log" 2>&1; then
    echo "Upload failed. Inspect $work/upload.log locally." >&2
    exit 1
  fi
  echo "Xcode reported upload success. Check processing and group access in App Store Connect."
fi
