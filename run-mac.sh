#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")"
if [[ "$(uname -s)" != Darwin ]]; then
    echo "AEQ requires macOS 14.4 or newer and Xcode 16 or newer." >&2
    exit 1
fi
if ! xcodebuild -version >/dev/null 2>&1; then
    echo "Install Xcode and choose its command line tools in Xcode Settings > Locations." >&2
    exit 1
fi

derived="$PWD/.build/DerivedData"
bash Tools/build-mac.sh
open "$derived/Build/Products/Release/AEQ.app"
