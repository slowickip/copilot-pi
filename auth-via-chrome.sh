#!/usr/bin/env bash
# One-time interactive sign-in using your macOS Google Chrome browser.
# Saves the MSAL refresh token cache to $HOME/.m365-proxy-cache/msal-cache.json,
# which the container mounts at /root/.config/opencode-m365 so tokens refresh
# silently inside the container without needing a GUI or stored password.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd -P)"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"

CACHE_DIR="${M365_CACHE_DIR:-$HOME/.m365-proxy-cache}"
IMAGE_NAME="${COPILOT_PI_IMAGE:-copilot-pi}"
mkdir -p -m 700 "$CACHE_DIR"

if ! CONTAINER_CLI="$(copilot_pi_detect_cli)"; then
  echo "Error: neither 'docker' nor 'podman' found in PATH." >&2
  exit 1
fi

# Extract built proxy core from the container image, automatically re-extracting
# whenever the image ID changes after a rebuild/update.
CURRENT_IMAGE_ID="$("$CONTAINER_CLI" image inspect --format '{{.Id}}' "$IMAGE_NAME" 2>/dev/null || true)"
EXTRACTED_IMAGE_ID=""
if [[ -f "$SCRIPT_DIR/.host-proxy/.image-id" ]]; then
  EXTRACTED_IMAGE_ID="$(cat "$SCRIPT_DIR/.host-proxy/.image-id" 2>/dev/null || true)"
fi

if [[ ! -d "$SCRIPT_DIR/.host-proxy/packages/core/dist" || ( -n "$CURRENT_IMAGE_ID" && "$EXTRACTED_IMAGE_ID" != "$CURRENT_IMAGE_ID" ) ]]; then
  echo "Extracting proxy core from '$IMAGE_NAME' image (via $CONTAINER_CLI)..."
  CID="$("$CONTAINER_CLI" create "$IMAGE_NAME")"
  rm -rf "$SCRIPT_DIR/.host-proxy"
  "$CONTAINER_CLI" cp "$CID:/opt/proxy" "$SCRIPT_DIR/.host-proxy"
  "$CONTAINER_CLI" rm "$CID" >/dev/null
  if [[ -n "$CURRENT_IMAGE_ID" ]]; then
    printf '%s\n' "$CURRENT_IMAGE_ID" > "$SCRIPT_DIR/.host-proxy/.image-id"
  fi
fi

CHROME_BIN=""
if ! CHROME_BIN="$(copilot_pi_find_chrome)"; then
  echo "Google Chrome not found in /Applications or ~/Applications." >&2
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
