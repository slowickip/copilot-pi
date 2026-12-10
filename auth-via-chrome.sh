#!/usr/bin/env bash
# One-time interactive sign-in using your macOS Google Chrome browser.
# Saves the MSAL refresh token cache to $HOME/.m365-proxy-cache/msal-cache.json,
# which the m365-proxy container mounts at /root/.config/opencode-m365 so tokens
# refresh silently without needing a GUI or stored password.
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

copilot_pi_extract_from_image \
  "$CONTAINER_CLI" \
  "$IMAGE_NAME" \
  "/opt/proxy" \
  "$SCRIPT_DIR/.host-proxy" \
  "packages/core/dist/index.mjs"

CHROME_BIN=""
if ! CHROME_BIN="$(copilot_pi_find_chrome)"; then
  echo "Google Chrome not found in /Applications or ~/Applications." >&2
  echo "Set CHROMIUM_PATH to your Chrome/Chromium executable and retry." >&2
  exit 1
fi

CHROME_MAJOR="$("$CHROME_BIN" --version | sed -E 's/[^0-9]*([0-9]+).*/\1/')"
if ! NODE_BIN="$(copilot_pi_find_node)"; then
  echo "Node.js (>= 22.19.0) not found in PATH, ~/.local/bin/node, nvm, fnm, or Homebrew." >&2
  echo "Install user-space Node.js 22+ on macOS (no admin needed) and retry." >&2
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

# m365-proxy loads msal-cache.json into memory once at startup, so stop any
# running proxy container to ensure the next launch loads the fresh token cache.
if "$CONTAINER_CLI" inspect "${COPILOT_PI_PROXY_NAME:-copilot-pi-proxy}" >/dev/null 2>&1; then
  copilot_pi_stop_proxy "$CONTAINER_CLI"
fi
