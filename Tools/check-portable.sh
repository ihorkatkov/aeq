#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export OPENBLAS_NUM_THREADS=1
python3 PersonalProfile/build.py --check
bash Tests/run.sh
node PersonalProfile/test-render.cjs
node PersonalProfile/test-session.cjs
node PersonalProfile/test-verification.cjs
if [[ "${AEQ_BROWSER:-0}" == 1 ]]; then
    node PersonalProfile/test-browser.cjs
else
    echo "SKIP headless Web Audio (set AEQ_BROWSER=1 with Playwright installed)"
fi
echo 'Portable checks complete. Listening and live Boom capture remain separate.'
