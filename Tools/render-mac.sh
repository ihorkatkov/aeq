#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="$PWD/.build/Check/Build/Products/Debug/AEQ.app/Contents/MacOS/AEQ"
binary="$app.debug.dylib"
[[ -f "$binary" ]] || binary="$app"
grep -aq -- '--interact' "$binary" || { echo "Rebuild Debug with Tools/check-apple.sh"; exit 1; }
home=$(mktemp -d "$PWD/.build/render.XXXXXX")
trap 'rm -rf "$home"' EXIT
HOME="$home" "$app" --qa "$home" "$PWD/docs/screenshots"
