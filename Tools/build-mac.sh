#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
identity=${AEQ_CODE_SIGN_IDENTITY:--}
xcodebuild -project AEQ.xcodeproj -scheme AEQ \
    -configuration Release -destination 'platform=macOS' \
    -derivedDataPath "$PWD/.build/DerivedData" "CODE_SIGN_IDENTITY=$identity" build
