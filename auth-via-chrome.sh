#!/usr/bin/env bash
# One-time interactive sign-in using your macOS Google Chrome browser.
# Saves the MSAL refresh token cache to $HOME/.m365-proxy-cache/msal-cache.json,
# which the Docker container mounts at /root/.config/opencode-m365 so tokens
# refresh silently inside Docker without needing a GUI or stored password.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
CACHE_DIR="${M365_CACHE_DIR:-$HOME/.m365-proxy-cache}"
mkdir -p -m 700 "$CACHE_DIR"

# Extract built proxy core from the Docker image once (no host pnpm install needed)
if [[ ! -d "$SCRIPT_DIR/.host-proxy/packages/core/dist" ]]; then
  echo "Extracting proxy core from copilot-pi Docker image..."
  CID="$(docker create copilot-pi)"
  rm -rf "$SCRIPT_DIR/.host-proxy"
  docker cp "$CID:/opt/proxy" "$SCRIPT_DIR/.host-proxy"
  docker rm "$CID" >/dev/null
fi

CHROME_BIN="${CHROMIUM_PATH:-}"
if [[ -z "$CHROME_BIN" ]]; then
  if [[ -x "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" ]]; then
    CHROME_BIN="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
  elif [[ -x "$HOME/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" ]]; then
    CHROME_BIN="$HOME/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
  else
    CHROME_BIN="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
  fi
fi
if [[ ! -x "$CHROME_BIN" ]]; then
  echo "Google Chrome not found at: $CHROME_BIN" >&2
  echo "Set CHROMIUM_PATH to your Chrome/Chromium executable and retry." >&2
  exit 1
fi

CHROME_MAJOR="$("$CHROME_BIN" --version | sed -E 's/[^0-9]*([0-9]+).*/\1/')"
NODE_BIN="$(command -v node || echo "$HOME/.local/bin/node")"
if [[ ! -x "$NODE_BIN" ]]; then
  echo "Node.js (v22+) not found in PATH or $HOME/.local/bin/node." >&2
  echo "Install Node.js 22+ on the host (e.g. via nvm/fnm/homebrew) and retry." >&2
  exit 1
fi

export M365_ENABLE_INTERACTIVE_APPROVAL=1
export M365_CACHE_FILE="$CACHE_DIR/msal-cache.json"
export M365_BROWSER_PROFILE="$CACHE_DIR/browser-profile"
export CHROMIUM_PATH="$CHROME_BIN"
export M365_LOGIN_UA="Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/${CHROME_MAJOR}.0.0.0 Safari/537.36"
export M365_DEBUG=1
export M365_LOG_STDOUT=1

echo "Opening Chrome for one-time M365 Copilot sign-in..."
echo "Cache target: $M365_CACHE_FILE"
echo "Complete SSO/MFA in the Chrome window that opens."

PROXY_CORE_PATH="$SCRIPT_DIR/.host-proxy/packages/core/dist/index.mjs" "$NODE_BIN" --input-type=module -e '
  import { pathToFileURL } from "node:url";
  const { getToken } = await import(pathToFileURL(process.env.PROXY_CORE_PATH).href);
  const token = await getToken();
  if (!token) {
    console.error("Sign-in did not return a token.");
    process.exit(1);
  }
  console.log("Success! MSAL token acquired and cached at:", process.env.M365_CACHE_FILE);
'
