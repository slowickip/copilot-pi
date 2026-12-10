#!/usr/bin/env bash
# Update an existing copilot-pi installation on macOS (Podman or Docker)
# without losing ~/.m365-proxy-cache/msal-cache.json or pi session history.
#
# Usage:
#   ./update.sh                  # git pull + update pi to latest + refresh host extraction & proxy
#   ./update.sh --proxy          # also pull latest m365-copilot-proxy upstream
#   ./update.sh --pi 1.9.0       # pin a specific @earendil-works/pi-coding-agent version
#   ./update.sh --full           # full --no-cache rebuild
#   ./update.sh --no-pull        # skip git pull (rebuild from local repo state)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd -P)"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"

IMAGE_NAME="${COPILOT_PI_IMAGE:-copilot-pi}"
CACHE_DIR="${M365_CACHE_DIR:-$HOME/.m365-proxy-cache}"
PROXY_PORT="${M365_PROXY_PORT:-4141}"

DO_PULL=1
UPDATE_PROXY=0
FULL_REBUILD=0
PI_VERSION="latest"

usage() {
  cat <<'EOF'
Usage: ./update.sh [options]

Updates copilot-pi (image, extracted .host-pi/, and m365-proxy container)
while preserving ~/.m365-proxy-cache/msal-cache.json and pi sessions.

Options:
      --pi <version>   Install a specific @earendil-works/pi-coding-agent version (default: latest)
      --proxy          Also refresh m365-copilot-proxy from upstream
      --full           Full --no-cache image rebuild
      --no-pull        Skip 'git pull --ff-only' (rebuild from local checkout)
  -h, --help           Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --pi)
      if [[ $# -lt 2 ]]; then
        echo "Error: --pi requires a version argument" >&2
        exit 1
      fi
      PI_VERSION="$2"
      shift 2
      ;;
    --pi=*)
      PI_VERSION="${1#--pi=}"
      shift
      ;;
    --proxy)
      UPDATE_PROXY=1
      shift
      ;;
    --full)
      FULL_REBUILD=1
      UPDATE_PROXY=1
      shift
      ;;
    --no-pull)
      DO_PULL=0
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Error: unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if ! CONTAINER_CLI="$(copilot_pi_detect_cli)"; then
  echo "Error: neither 'docker' nor 'podman' found in PATH." >&2
  exit 1
fi
if ! "$CONTAINER_CLI" info >/dev/null 2>&1; then
  echo "Error: container engine ($CONTAINER_CLI) is not running or not reachable." >&2
  echo "Start Podman Machine, Docker Desktop, OrbStack, or Colima and retry." >&2
  exit 1
fi
if ! NODE_BIN="$(copilot_pi_find_node)"; then
  echo "Error: host Node.js >= 22.19.0 not found." >&2
  exit 1
fi

OLD_REV="$(git -C "$SCRIPT_DIR" rev-parse --short HEAD 2>/dev/null || echo unknown)"
OLD_PI="<not extracted>"
PI_ENTRY="$SCRIPT_DIR/.host-pi/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js"
if [[ -f "$PI_ENTRY" ]]; then
  OLD_PI="$("$NODE_BIN" "$PI_ENTRY" --version 2>/dev/null | awk 'NF {last=$0} END {print last}' || true)"
  [[ -z "$OLD_PI" ]] && OLD_PI="unknown"
fi

if [[ "$DO_PULL" -eq 1 && -d "$SCRIPT_DIR/.git" ]]; then
  echo "==> Pulling latest repository updates..."
  if [[ -n "$(git -C "$SCRIPT_DIR" status --porcelain 2>/dev/null)" ]]; then
    echo "Warning: local uncommitted changes detected in $SCRIPT_DIR; skipping git pull." >&2
    echo "         Commit/stash them or re-run with --no-pull." >&2
  else
    git -C "$SCRIPT_DIR" pull --ff-only
  fi
fi

# Re-source common.sh in case git pull updated it
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"

NEW_REV="$(git -C "$SCRIPT_DIR" rev-parse --short HEAD 2>/dev/null || echo unknown)"
CONFIG_HASH="$(copilot_pi_config_hash "$SCRIPT_DIR")"
NOW_TS="$(date +%s)"

BUILD_ARGS=(
  --build-arg "CONFIG_HASH=${CONFIG_HASH}"
  --build-arg "PI_VERSION=${PI_VERSION}"
  --build-arg "PI_CACHE_BUST=${NOW_TS}"
)
if [[ "$UPDATE_PROXY" -eq 1 ]]; then
  BUILD_ARGS+=(--build-arg "PROXY_CACHE_BUST=${NOW_TS}")
fi
if [[ "$FULL_REBUILD" -eq 1 ]]; then
  BUILD_ARGS+=(--no-cache)
fi

echo "==> Rebuilding '$IMAGE_NAME' via $CONTAINER_CLI (pi@${PI_VERSION})..."
"$CONTAINER_CLI" build "${BUILD_ARGS[@]}" -t "$IMAGE_NAME" "$SCRIPT_DIR"

echo "==> Syncing extracted host pi (.host-pi/)..."
copilot_pi_extract_from_image \
  "$CONTAINER_CLI" \
  "$IMAGE_NAME" \
  "/opt/pi" \
  "$SCRIPT_DIR/.host-pi" \
  "node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js"

if [[ "$UPDATE_PROXY" -eq 1 && -d "$SCRIPT_DIR/.host-proxy" ]]; then
  rm -rf "$SCRIPT_DIR/.host-proxy"
fi

echo "==> Restarting m365-proxy container on http://127.0.0.1:${PROXY_PORT}..."
copilot_pi_ensure_proxy "$CONTAINER_CLI" "$IMAGE_NAME" "$CACHE_DIR" "$PROXY_PORT"
copilot_pi_sync_agent_config "$SCRIPT_DIR" "$CACHE_DIR/pi-agent" "$PROXY_PORT"

NEW_PI="$("$NODE_BIN" "$PI_ENTRY" --version 2>/dev/null | awk 'NF {last=$0} END {print last}' || true)"
[[ -z "$NEW_PI" ]] && NEW_PI="unknown"

ENGINE_DESC="$CONTAINER_CLI"
if copilot_pi_is_podman "$CONTAINER_CLI" && [[ "$CONTAINER_CLI" != "podman" ]]; then
  ENGINE_DESC="${CONTAINER_CLI} (Podman backend)"
fi

echo ""
echo "Update complete!"
echo "  Engine:     $ENGINE_DESC"
echo "  Repo rev:   $OLD_REV -> $NEW_REV"
echo "  pi version: $OLD_PI -> $NEW_PI"
echo "  m365-proxy: healthy on http://127.0.0.1:${PROXY_PORT}"
if [[ -f "$CACHE_DIR/msal-cache.json" ]]; then
  echo "  Auth cache: preserved ($CACHE_DIR/msal-cache.json)"
else
  echo "  Auth cache: not found yet (run ./auth-via-chrome.sh to sign in)"
fi
