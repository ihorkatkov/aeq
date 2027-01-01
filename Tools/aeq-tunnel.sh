#!/bin/bash
# Keep the server on loopback. Run in foreground for the lifetime of the trip.
set -euo pipefail
case "${1:-tailscale}" in
  tailscale)
    cli=$(command -v tailscale || printf '%s' /Applications/Tailscale.app/Contents/MacOS/Tailscale)
    [[ -x "$cli" ]] || { echo "Install and sign into Tailscale on both devices." >&2; exit 1; }
    export TAILSCALE_BE_CLI=1
    exec "$cli" serve --https=10443 http://127.0.0.1:47831
    ;;
  cloudflared)
    command -v cloudflared >/dev/null || { echo "Install cloudflared first." >&2; exit 1; }
    exec cloudflared tunnel --url http://127.0.0.1:47831
    ;;
  *) echo "Usage: $0 [tailscale|cloudflared]" >&2; exit 2 ;;
esac
