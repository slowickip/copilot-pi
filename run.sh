#!/usr/bin/env bash
# Launch pi natively on macOS (zero admin rights, zero host npm install)
# backed by the lightweight m365-proxy container on http://127.0.0.1:4141.
#
# Because pi runs directly in your macOS shell, it automatically uses all of
# your local toolchains (./gradlew, Java/SDKMAN, corporate CA certs, Maven,
# Python, Go, git, podman/docker compose, and http://localhost:<port>).
#
# Usage:
#   ./run.sh                              # interactive pi in current directory
#   ./run.sh /path/to/repo                # interactive pi in specified repo
#   ./run.sh /path/to/repo -- <pi args>   # pass flags/prompt directly to pi
#   ./run.sh -- <pi args>                 # pass flags/prompt in current directory
#   ./run.sh --stop-proxy                 # stop background m365-proxy container
#   ./run.sh --proxy-logs                 # show m365-proxy container logs
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd -P)"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"

usage() {
  cat <<'EOF'
Usage: ./run.sh [options] [PROJECT_DIR] [-- <pi-args...>]

Runs pi natively on macOS (extracted from the copilot-pi image into .host-pi/)
talking to the m365-proxy container on http://127.0.0.1:4141.

Options:
      --stop-proxy   Stop and remove the background copilot-pi-proxy container
      --proxy-logs   Print logs from the background copilot-pi-proxy container
  -h, --help         Show this help message

Environment overrides:
  COPILOT_PI_CLI     Container CLI ("docker" or "podman", auto-detected)
  COPILOT_PI_IMAGE   Container image name (default: copilot-pi)
  COPILOT_PI_NODE    Path to host Node.js >= 22.19.0 (auto-detected)
  M365_CACHE_DIR     Host MSAL & pi session dir (default: ~/.m365-proxy-cache)
  M365_PROXY_PORT    Localhost port for m365-proxy (default: 4141)

Examples:
  ./run.sh
  ./run.sh ~/Projects/my-java-app
  ./run.sh ~/Projects/my-java-app -- -p --tools bash,read "Run ./gradlew test"
  ./run.sh -- --list-models
  ./run.sh --stop-proxy
EOF
}

ACTION="run"
PROJECT_ARG=""
PI_ARGS=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    --stop-proxy)
      ACTION="stop-proxy"
      shift
      ;;
    --proxy-logs)
      ACTION="proxy-logs"
      shift
      ;;
    --)
      shift
      PI_ARGS=("$@")
      break
      ;;
    -*)
      echo "Error: unknown option: $1 (use '--' before pi flags, e.g. ./run.sh -- -p \"...\")" >&2
      usage >&2
      exit 1
      ;;
    *)
      if [[ -n "$PROJECT_ARG" ]]; then
        echo "Error: unexpected extra argument: $1 (use '--' before pi flags/prompt)" >&2
        usage >&2
        exit 1
      fi
      PROJECT_ARG="$1"
      shift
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

PROXY_CONTAINER="${COPILOT_PI_PROXY_NAME:-copilot-pi-proxy}"

if [[ "$ACTION" == "stop-proxy" ]]; then
  copilot_pi_stop_proxy "$CONTAINER_CLI"
  exit 0
fi

if [[ "$ACTION" == "proxy-logs" ]]; then
  exec "$CONTAINER_CLI" logs --tail 100 "$PROXY_CONTAINER"
fi

PROJECT_DIR="${PROJECT_ARG:-$(pwd)}"
if [[ ! -d "$PROJECT_DIR" ]]; then
  echo "Error: directory does not exist: $PROJECT_DIR" >&2
  if [[ -d "$HOME$PROJECT_DIR" ]]; then
    echo "Did you mean: $HOME$PROJECT_DIR ?" >&2
  fi
  exit 1
fi
PROJECT_DIR="$(cd "$PROJECT_DIR" && pwd -P)"

IMAGE_NAME="${COPILOT_PI_IMAGE:-copilot-pi}"
if ! "$CONTAINER_CLI" image inspect "$IMAGE_NAME" >/dev/null 2>&1; then
  echo "Error: image '$IMAGE_NAME' is not built yet. Run $SCRIPT_DIR/setup.sh first." >&2
  exit 1
fi

if ! NODE_BIN="$(copilot_pi_find_node)"; then
  echo "Error: Node.js >= 22.19.0 not found on host." >&2
  echo "Install user-space Node 22+ (e.g. ~/.local/bin/node, nvm, or fnm) and retry." >&2
  exit 1
fi

# Warn if Dockerfile or pi-config/* changed since this image was built
LOCAL_HASH="$(copilot_pi_config_hash "$SCRIPT_DIR")"
IMAGE_HASH="$("$CONTAINER_CLI" image inspect --format '{{index .Config.Labels "copilot-pi.config-hash"}}' "$IMAGE_NAME" 2>/dev/null || true)"
if [[ -n "$LOCAL_HASH" && "$LOCAL_HASH" != "unknown" && "$IMAGE_HASH" != "$LOCAL_HASH" ]]; then
  echo "Note: repo files changed since '$IMAGE_NAME' was built. Run $SCRIPT_DIR/update.sh to apply updates." >&2
fi

CACHE_DIR="${M365_CACHE_DIR:-$HOME/.m365-proxy-cache}"
PROXY_PORT="${M365_PROXY_PORT:-4141}"
mkdir -p -m 700 "$CACHE_DIR"
if [[ ! -f "$CACHE_DIR/msal-cache.json" ]]; then
  echo "Note: $CACHE_DIR/msal-cache.json not found yet. Run $SCRIPT_DIR/auth-via-chrome.sh first." >&2
fi

# 1. Extract pi (@earendil-works/pi-coding-agent) from image into .host-pi/ (auto-synced)
copilot_pi_extract_from_image \
  "$CONTAINER_CLI" \
  "$IMAGE_NAME" \
  "/opt/pi" \
  "$SCRIPT_DIR/.host-pi" \
  "node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js"

# 2. Ensure background m365-proxy container is running on 127.0.0.1:$PROXY_PORT
copilot_pi_ensure_proxy "$CONTAINER_CLI" "$IMAGE_NAME" "$CACHE_DIR" "$PROXY_PORT"

# 3. Sync pi-config into persistent host agent dir (keeps pi session history intact)
AGENT_DIR="$CACHE_DIR/pi-agent"
copilot_pi_sync_agent_config "$SCRIPT_DIR" "$AGENT_DIR" "$PROXY_PORT"

PI_ENTRY="$SCRIPT_DIR/.host-pi/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js"

cd "$PROJECT_DIR"
exec "$NODE_BIN" "$PI_ENTRY" --agent-dir "$AGENT_DIR" ${PI_ARGS[@]+"${PI_ARGS[@]}"}
