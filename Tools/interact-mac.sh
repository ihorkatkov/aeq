#!/bin/bash
# Inject clicks into the isolated Debug Studio. Top-left x,y points with optional vertical drag delta in points.
set -euo pipefail
cd "$(dirname "$0")/.."
app="$PWD/.build/Check/Build/Products/Debug/AEQ.app/Contents/MacOS/AEQ"
binary="$app.debug.dylib"
[[ -f "$binary" ]] || binary="$app"
grep -aq -- '--interact' "$binary" || { echo "Rebuild Debug with Tools/check-apple.sh"; exit 1; }
home=$(mktemp -d "$PWD/.build/ax.XXXXXX")
trap 'rm -rf "$home"' EXIT
smoke=false
if (( $# == 0 )); then
  smoke=true
  set -- 155,150 770,70 650,150 745,150 100,500 730,638 230,150 580,638 770,70
fi
HOME="$home" "$app" --qa "$home" --interact "$PWD/.build/interaction" "$@" | tee "$home/events"
if $smoke; then
  diff -u - "$home/events" <<'EXPECTED'
155,150 Stopped Clarity Bass 0.0 modified true saved none
770,70 Processing Clarity Bass 0.0 modified true saved none
650,150 Original Clarity Bass 0.0 modified true saved none
745,150 Processing Clarity Bass 0.0 modified true saved none
100,500 Processing Clarity Bass -2.5 modified true saved none
730,638 Processing Clarity Bass -2.5 modified false saved Clarity
230,150 Processing Deep Bass -2.5 modified true saved Clarity
580,638 Processing Clarity Bass -2.5 modified false saved Clarity
770,70 Stopped Clarity Bass -2.5 modified false saved Clarity
EXPECTED
fi
