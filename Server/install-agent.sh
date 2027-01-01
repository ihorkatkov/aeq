#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")"
label=local.aeq-library
domain="gui/$(id -u)"
folder="$HOME/Library/LaunchAgents"
plist="$folder/$label.plist"
mkdir -p "$folder"
python3 - "$plist" <<'PY'
import os, plistlib, re, sys, tempfile
from pathlib import Path
from library import read_token

token = Path.home() / ".aeq-library/token"
if not re.fullmatch(r"[A-Za-z0-9_-]{32,128}", read_token(token)):
    sys.exit("Invalid token file")
target = Path(sys.argv[1])
log = token.parent / "server.stderr.log"
fd = os.open(log, os.O_CREAT | os.O_WRONLY | os.O_APPEND | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
os.fchmod(fd, 0o600)
os.close(fd)
with tempfile.NamedTemporaryFile(dir=target.parent, delete=False) as out:
    plistlib.dump(dict(Label=target.stem, RunAtLoad=True, KeepAlive=True,
                       ThrottleInterval=5, StandardErrorPath=str(log), ProgramArguments=[
                           sys.executable, str(Path.cwd() / "library.py"),
                           "serve", "--token-file", str(token)]), out)
os.replace(out.name, target)
PY
plutil -lint "$plist"
if [[ ${1:-} == --render-only ]]; then exit 0; fi
if launchctl print "$domain/$label" >/dev/null 2>&1; then
    launchctl bootout "$domain/$label"
fi
launchctl enable "$domain/$label"
for attempt in {1..10}; do
    if launchctl bootstrap "$domain" "$plist"; then break; fi
    if [[ $attempt == 10 ]]; then exit 1; fi
    sleep 0.5
done
# Bootstrap is asynchronous. Require this job, not a pre-existing server, to own the socket.
for attempt in {1..30}; do
    pid=$(launchctl print "$domain/$label" | awk '/^[[:space:]]*pid = / {print $3; exit}')
    if [[ -n "$pid" ]] && /usr/sbin/lsof -nP -a -p "$pid" -iTCP@127.0.0.1:47832 -sTCP:LISTEN >/dev/null &&
       [[ $(curl -q --noproxy '*' -s --max-time 2 -o /dev/null -w '%{http_code}' http://127.0.0.1:47832/tracks) == 401 ]]; then
        echo "Library Server running at 127.0.0.1:47832"
        exit 0
    fi
    sleep 0.25
done
echo "Library Server failed to bind. Check port 47832, Python and token file permissions." >&2
exit 1
