#!/bin/bash
# Supply a disposable, headless Simulator with the Debug app installed.
set -euo pipefail
id=${1:?pass the disposable simulator UDID}
bundle=${AEQ_MOBILE_BUNDLE_ID:-local.aeq.pocket}
simctl=(xcrun simctl)
if [[ -n "${AXE_DEVICE_SET_PATH:-}" ]]; then simctl+=(--set "$AXE_DEVICE_SET_PATH"); fi
app=$("${simctl[@]}" get_app_container "$id" "$bundle" app)
test -f "$app/AEQPocket.debug.dylib"
root=$("${simctl[@]}" get_app_container "$id" "$bundle" data)
proof="$root/tmp/aeq-switch"
rm -f "$proof"
"${simctl[@]}" launch --terminate-running-process "$id" "$bundle" --qa-owned playing --qa-switch
for ((i=0;i<60;i++)); do
    if [[ -s "$proof" ]]; then grep '^PASS Library and Stream' "$proof"; exit 0; fi
    sleep 0.25
done
echo "No handoff proof from the simulator" >&2
exit 1
