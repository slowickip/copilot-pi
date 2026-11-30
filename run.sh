#!/usr/bin/env bash
# Launch the copilot-pi dev container with:
#   - Project repo mounted at /workspace (defaults to current directory)
#   - Persistent M365 auth cache mounted at /root/.config/opencode-m365
#   - Proxy started automatically in the background on http://127.0.0.1:4141
#
# Usage:
#   ./run.sh                       # interactive shell in current directory
#   ./run.sh /path/to/repo         # interactive shell in specified repo
set -euo pipefail

PROJECT_DIR="${1:-$(pwd)}"
if [[ ! -d "$PROJECT_DIR" ]]; then
  echo "Error: directory does not exist: $PROJECT_DIR" >&2
  if [[ -d "$HOME$PROJECT_DIR" ]]; then
    echo "Did you mean: $HOME$PROJECT_DIR ?" >&2
  fi
  exit 1
fi
PROJECT_DIR="$(cd "$PROJECT_DIR" && pwd)"
CACHE_DIR="${M365_CACHE_DIR:-$HOME/.m365-proxy-cache}"
mkdir -p -m 700 "$CACHE_DIR"

CHROME_BIN="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
if [[ -x "$CHROME_BIN" ]]; then
  CHROME_MAJOR="$("$CHROME_BIN" --version | sed -E 's/[^0-9]*([0-9]+).*/\1/')"
else
  CHROME_MAJOR="131"
fi

exec docker run -it --rm \
  -v "$PROJECT_DIR:/workspace" \
  -v "$CACHE_DIR:/root/.config/opencode-m365" \
  -e M365_AVOID_THROTTLING=1 \
  -e M365_DEBUG=1 \
  -e M365_LOGIN_UA="Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/${CHROME_MAJOR}.0.0.0 Safari/537.36" \
  copilot-pi bash -c '
    m365-proxy 4141 >/tmp/m365-proxy.log 2>&1 &
    for i in $(seq 1 20); do
      curl -sf http://127.0.0.1:4141/health >/dev/null 2>&1 && break
      sleep 0.25
    done
    echo "m365-proxy running on http://127.0.0.1:4141 (logs: /tmp/m365-proxy.log)"
    echo "Try: pi -p \"List the files in /workspace\""
    exec bash
  '
