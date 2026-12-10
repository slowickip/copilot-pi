#!/usr/bin/env bash
# Interactive guided setup for copilot-pi on macOS (Podman or Docker; zero admin required).
#
# Architecture:
#   - Lightweight node:24-slim container builds & runs m365-proxy on 127.0.0.1:4141
#   - pi (@earendil-works/pi-coding-agent) is extracted into .host-pi/ and runs natively
#     on macOS using your local toolchains (./gradlew, Java, Podman, certs, localhost)
#
# Usage:
#   ./setup.sh              # interactive walkthrough (recommended)
#   ./setup.sh --yes        # accept defaults non-interactively
#   ./setup.sh --help       # show help
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd -P)"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"

CACHE_DIR="${M365_CACHE_DIR:-$HOME/.m365-proxy-cache}"
IMAGE_NAME="${COPILOT_PI_IMAGE:-copilot-pi}"
PROXY_PORT="${M365_PROXY_PORT:-4141}"
AUTO_YES=0

usage() {
  cat <<'EOF'
Usage: ./setup.sh [options]

Interactive setup wizard for copilot-pi on macOS (Podman or Docker).

Options:
  -y, --yes    Accept default answers without prompting (reuses existing image
               and MSAL token cache if already present; skips live LLM prompt)
  -h, --help   Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -y|--yes)
      AUTO_YES=1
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

if [[ -t 1 ]]; then
  BOLD=$'\033[1m'
  GREEN=$'\033[32m'
  YELLOW=$'\033[33m'
  RED=$'\033[31m'
  CYAN=$'\033[36m'
  RESET=$'\033[0m'
else
  BOLD=""
  GREEN=""
  YELLOW=""
  RED=""
  CYAN=""
  RESET=""
fi

step_header() {
  printf '\n%s=== %s ===%s\n' "$BOLD$CYAN" "$1" "$RESET"
}

ok()   { printf '%s[OK]%s %s\n' "$GREEN" "$RESET" "$1"; }
warn() { printf '%s[WARN]%s %s\n' "$YELLOW" "$RESET" "$1"; }
err()  { printf '%s[ERROR]%s %s\n' "$RED" "$RESET" "$1" >&2; }

ask_yes_no() {
  local prompt="$1"
  local default="${2:-y}"
  local hint="[Y/n]"
  if [[ "$default" == "n" ]]; then
    hint="[y/N]"
  fi

  if [[ "$AUTO_YES" -eq 1 ]]; then
    printf '%s %s -> %s (auto)\n' "$prompt" "$hint" "$default"
    [[ "$default" == "y" ]]
    return $?
  fi

  local reply=""
  while true; do
    printf '%s %s ' "$prompt" "$hint"
    if ! IFS= read -r reply; then
      reply=""
    fi
    if [[ -z "$reply" ]]; then
      [[ "$default" == "y" ]]
      return $?
    fi
    case "$reply" in
      y|Y|yes|YES|Yes) return 0 ;;
      n|N|no|NO|No)    return 1 ;;
      *) echo "Please answer y or n." ;;
    esac
  done
}

printf '%s%s%s\n' "$BOLD" "copilot-pi — Interactive macOS Setup (Native pi + Proxy Container)" "$RESET"
printf 'Repo directory: %s\n' "$SCRIPT_DIR"
printf 'Auth cache dir: %s\n' "$CACHE_DIR"

# ---------------------------------------------------------------------------
# Step 1: Preflight checks
# ---------------------------------------------------------------------------
step_header "1/5 Preflight checks"

if [[ "$(uname -s)" != "Darwin" ]]; then
  warn "Expected macOS (Darwin), detected $(uname -s). Continuing anyway."
else
  ok "macOS detected ($(uname -m))"
fi

if ! CONTAINER_CLI="$(copilot_pi_detect_cli)"; then
  err "Neither 'docker' nor 'podman' found in PATH."
  echo "Install Podman Desktop / Podman Machine, Docker Desktop, OrbStack, or Colima and retry." >&2
  exit 1
fi

if ! "$CONTAINER_CLI" info >/dev/null 2>&1; then
  warn "Container engine ($CONTAINER_CLI) is not running yet."
  if [[ "$CONTAINER_CLI" == "podman" ]] && ask_yes_no "Start Podman Machine now (podman machine start)?" "y"; then
    podman machine start
  elif [[ -d "/Applications/Docker.app" ]] && ask_yes_no "Start Docker Desktop now and wait for it to be ready?" "y"; then
    open -a Docker
    printf 'Waiting for Docker daemon'
    ENGINE_READY=0
    for _ in $(seq 1 60); do
      if "$CONTAINER_CLI" info >/dev/null 2>&1; then
        ENGINE_READY=1
        break
      fi
      printf '.'
      sleep 2
    done
    printf '\n'
    if [[ "$ENGINE_READY" -ne 1 ]]; then
      err "Docker daemon did not become ready within 2 minutes."
      exit 1
    fi
  else
    err "Start Podman Machine, Docker Desktop, OrbStack, or Colima and re-run ./setup.sh."
    exit 1
  fi
fi

if copilot_pi_is_podman "$CONTAINER_CLI"; then
  ok "Container engine reachable: Podman (via $CONTAINER_CLI)"
else
  DOCKER_CTX="$("$CONTAINER_CLI" context inspect --format '{{.Name}}' 2>/dev/null || echo default)"
  DOCKER_VER="$("$CONTAINER_CLI" info --format '{{.ServerVersion}}' 2>/dev/null || echo unknown)"
  ok "Container engine reachable: Docker (context: $DOCKER_CTX, server: $DOCKER_VER)"
fi

if ! NODE_BIN="$(copilot_pi_find_node)"; then
  err "Host Node.js >= 22.19.0 not found (required to run pi natively on macOS)."
  echo "Install user-space Node 22+ without admin rights via nvm/fnm, or extract the" >&2
  echo "official macOS tarball from https://nodejs.org so 'node' is at ~/.local/bin/node." >&2
  exit 1
fi
ok "Host Node.js found: $("$NODE_BIN" --version) ($NODE_BIN)"

CHROME_BIN=""
if CHROME_BIN="$(copilot_pi_find_chrome)"; then
  CHROME_VER="$("$CHROME_BIN" --version 2>/dev/null || echo "unknown")"
  ok "Google Chrome found: $CHROME_VER ($CHROME_BIN)"
  export CHROMIUM_PATH="$CHROME_BIN"
else
  warn "Google Chrome not found in /Applications or ~/Applications."
  echo "  Set CHROMIUM_PATH=/path/to/Chrome before Step 4 if you need interactive SSO sign-in."
fi

# ---------------------------------------------------------------------------
# Step 2: Build lightweight proxy + pi image
# ---------------------------------------------------------------------------
step_header "2/5 Build container image ($IMAGE_NAME)"

LOCAL_HASH="$(copilot_pi_config_hash "$SCRIPT_DIR")"
NEED_BUILD=1
BUILD_NO_CACHE=0
if "$CONTAINER_CLI" image inspect "$IMAGE_NAME" >/dev/null 2>&1; then
  IMG_ID="$("$CONTAINER_CLI" image inspect --format '{{.Id}}' "$IMAGE_NAME" | sed 's/^sha256://' | cut -c1-12)"
  IMG_HASH="$("$CONTAINER_CLI" image inspect --format '{{index .Config.Labels "copilot-pi.config-hash"}}' "$IMAGE_NAME" 2>/dev/null || true)"
  if [[ "$IMG_HASH" != "$LOCAL_HASH" ]]; then
    warn "Image '$IMAGE_NAME' exists (id: $IMG_ID) but repo Dockerfile/pi-config changed."
    if ask_yes_no "Rebuild '$IMAGE_NAME' now to apply updates?" "y"; then
      NEED_BUILD=1
    else
      NEED_BUILD=0
    fi
  else
    ok "Image '$IMAGE_NAME' already exists and matches repo config (id: $IMG_ID)."
    if ask_yes_no "Rebuild '$IMAGE_NAME' now?" "n"; then
      NEED_BUILD=1
      if ask_yes_no "Use --no-cache (fetches latest m365-copilot-proxy and pi)?" "n"; then
        BUILD_NO_CACHE=1
      fi
    else
      NEED_BUILD=0
    fi
  fi
fi

if [[ "$NEED_BUILD" -eq 1 ]]; then
  NOW_TS="$(date +%s)"
  BUILD_ARGS=(
    --build-arg "CONFIG_HASH=${LOCAL_HASH}"
    --build-arg "PI_CACHE_BUST=${NOW_TS}"
  )
  if [[ "$BUILD_NO_CACHE" -eq 1 ]]; then
    BUILD_ARGS+=(--build-arg "PROXY_CACHE_BUST=${NOW_TS}" --no-cache)
  fi
  "$CONTAINER_CLI" build "${BUILD_ARGS[@]}" -t "$IMAGE_NAME" "$SCRIPT_DIR"
  ok "Built lightweight image '$IMAGE_NAME'."
fi

# ---------------------------------------------------------------------------
# Step 3: One-time Chrome SSO/MFA sign-in (before starting m365-proxy so
#         the proxy loads msal-cache.json on first boot)
# ---------------------------------------------------------------------------
step_header "3/5 Microsoft 365 Copilot Chrome SSO sign-in"

mkdir -p -m 700 "$CACHE_DIR"
DO_AUTH=0
if [[ -f "$CACHE_DIR/msal-cache.json" ]]; then
  ok "Existing MSAL token cache found: $CACHE_DIR/msal-cache.json"
  if ask_yes_no "Re-run Chrome SSO sign-in to refresh the cache?" "n"; then
    DO_AUTH=1
  fi
else
  warn "No MSAL token cache found yet at $CACHE_DIR/msal-cache.json"
  if ask_yes_no "Open Google Chrome now for one-time M365 SSO/MFA sign-in?" "y"; then
    DO_AUTH=1
  else
    warn "Skipped sign-in. Run ./auth-via-chrome.sh before using pi."
  fi
fi

if [[ "$DO_AUTH" -eq 1 ]]; then
  if [[ -z "$CHROME_BIN" ]]; then
    err "Cannot run Chrome sign-in because Google Chrome was not found."
    echo "Set CHROMIUM_PATH and run ./auth-via-chrome.sh manually." >&2
    exit 1
  fi
  "$SCRIPT_DIR/auth-via-chrome.sh"
  if [[ -f "$CACHE_DIR/msal-cache.json" ]]; then
    ok "MSAL token cache saved at $CACHE_DIR/msal-cache.json"
  else
    err "Expected $CACHE_DIR/msal-cache.json after sign-in, but it was not created."
    exit 1
  fi
fi

# ---------------------------------------------------------------------------
# Step 4: Extract host pi + start & verify m365-proxy
# ---------------------------------------------------------------------------
step_header "4/5 Extract host pi and verify m365-proxy on 127.0.0.1:${PROXY_PORT}"

copilot_pi_extract_from_image \
  "$CONTAINER_CLI" \
  "$IMAGE_NAME" \
  "/opt/pi" \
  "$SCRIPT_DIR/.host-pi" \
  "node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js"

copilot_pi_ensure_proxy "$CONTAINER_CLI" "$IMAGE_NAME" "$CACHE_DIR" "$PROXY_PORT"

AGENT_DIR="$CACHE_DIR/pi-agent"
copilot_pi_sync_agent_config "$SCRIPT_DIR" "$AGENT_DIR" "$PROXY_PORT"

PI_ENTRY="$SCRIPT_DIR/.host-pi/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js"
PI_VER="$("$NODE_BIN" "$PI_ENTRY" --version 2>/dev/null | awk 'NF {last=$0} END {print last}')"
HEALTH_JSON="$(curl -sf "http://127.0.0.1:${PROXY_PORT}/health")"
MODEL_COUNT="$(curl -sf "http://127.0.0.1:${PROXY_PORT}/v1/models" | "$NODE_BIN" -e 'const d = JSON.parse(require("fs").readFileSync(0,"utf8")); console.log((d.data||[]).length);')"
PI_OFFLINE=1 "$NODE_BIN" "$PI_ENTRY" --agent-dir "$AGENT_DIR" --list-models >/dev/null 2>&1

ok "m365-proxy healthy on http://127.0.0.1:${PROXY_PORT} ($HEALTH_JSON, $MODEL_COUNT models)"
ok "Native macOS pi ready: v${PI_VER} (zero admin, zero host npm install)"

# ---------------------------------------------------------------------------
# Step 5: Optional live pi verification + summary
# ---------------------------------------------------------------------------
step_header "5/5 Optional live pi check & next steps"

if [[ -f "$CACHE_DIR/msal-cache.json" ]]; then
  if ask_yes_no "Run a quick live M365 Copilot prompt via pi to verify end-to-end auth?" "n"; then
    "$SCRIPT_DIR/run.sh" "$SCRIPT_DIR" -- -p --no-session --tools bash 'Run `pwd` and reply with a single line containing the path and READY.'
    ok "Live pi check completed."
  fi
fi

printf '\n%s%sSetup complete!%s\n\n' "$BOLD" "$GREEN" "$RESET"
cat <<EOF
Launch pi natively on any project directory (uses your Mac's Java, ./gradlew, Podman, certs, etc.):
  $SCRIPT_DIR/run.sh ~/Projects/your-repo

Useful commands:
  $SCRIPT_DIR/run.sh                                          # interactive pi in current dir
  $SCRIPT_DIR/run.sh ~/Projects/your-repo -- -p "Run ./gradlew test"
  $SCRIPT_DIR/run.sh --stop-proxy                             # stop background m365-proxy
  $SCRIPT_DIR/update.sh                                       # pull updates & latest pi (keeps SSO login)
  $SCRIPT_DIR/uninstall.sh                                    # clean removal of all files & image

Optional shell alias (add to ~/.zshrc):
  alias copilot-pi="$SCRIPT_DIR/run.sh"
EOF
