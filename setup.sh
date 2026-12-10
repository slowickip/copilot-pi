#!/usr/bin/env bash
# Interactive guided setup for copilot-pi on macOS (Docker or Podman; no local admin required).
#
# Steps performed:
#   1. Preflight checks (Docker or Podman engine, Google Chrome, Node.js 22+)
#   2. Build (or reuse) the copilot-pi container image
#   3. Verify bundled tools (docker, docker compose, jq, curl, Playwright, m365-proxy, pi)
#   4. One-time Chrome SSO/MFA sign-in (populates ~/.m365-proxy-cache/msal-cache.json)
#   5. End-to-end Docker Compose + relative bind-mount + Playwright smoke test
#   6. Optional live pi check + ready-to-use launch / update / uninstall commands
#
# Usage:
#   ./setup.sh              # interactive walkthrough (recommended)
#   ./setup.sh --yes        # non-interactive defaults (reuses existing image/auth if present)
#   ./setup.sh --help       # show help
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd -P)"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"

CACHE_DIR="${M365_CACHE_DIR:-$HOME/.m365-proxy-cache}"
IMAGE_NAME="${COPILOT_PI_IMAGE:-copilot-pi}"
AUTO_YES=0

usage() {
  cat <<'EOF'
Usage: ./setup.sh [options]

Interactive setup wizard for copilot-pi on macOS (supports Docker and Podman).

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

# Formatting helpers (safe if stdout is not a TTY)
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

# Prompt yes/no with default ("y" or "n"). Returns 0 for yes, 1 for no.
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

node_major_version() {
  local bin="$1"
  "$bin" -p 'process.versions.node.split(".")[0]' 2>/dev/null || echo "0"
}

find_node_22() {
  local candidate major
  if command -v node >/dev/null 2>&1; then
    candidate="$(command -v node)"
    major="$(node_major_version "$candidate")"
    if [[ "$major" -ge 22 ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  fi
  for candidate in \
    "$HOME/.local/bin/node" \
    "/opt/homebrew/bin/node" \
    "/usr/local/bin/node"
  do
    if [[ -x "$candidate" ]]; then
      major="$(node_major_version "$candidate")"
      if [[ "$major" -ge 22 ]]; then
        printf '%s\n' "$candidate"
        return 0
      fi
    fi
  done
  if [[ -d "$HOME/.nvm/versions/node" ]]; then
    local nvm_node
    for nvm_node in $(ls -1d "$HOME/.nvm/versions/node"/v*/bin/node 2>/dev/null | sort -Vr); do
      if [[ -x "$nvm_node" ]]; then
        major="$(node_major_version "$nvm_node")"
        if [[ "$major" -ge 22 ]]; then
          printf '%s\n' "$nvm_node"
          return 0
        fi
      fi
    done
  fi
  return 1
}

printf '%s%s' "$BOLD" "copilot-pi — Interactive macOS Setup"
printf '%s\n' "$RESET"
printf 'Repo directory: %s\n' "$SCRIPT_DIR"
printf 'Auth cache dir: %s\n' "$CACHE_DIR"

# ---------------------------------------------------------------------------
# Step 1: Preflight checks
# ---------------------------------------------------------------------------
step_header "1/6 Preflight checks"

if [[ "$(uname -s)" != "Darwin" ]]; then
  warn "Expected macOS (Darwin), detected $(uname -s). Continuing anyway."
else
  ok "macOS detected ($(uname -m))"
fi

if ! CONTAINER_CLI="$(copilot_pi_detect_cli)"; then
  err "Neither 'docker' nor 'podman' found in PATH."
  echo "Install Docker Desktop, Podman Desktop / Podman Machine, OrbStack, or Colima and re-run ./setup.sh." >&2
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
    err "Start Docker Desktop, Podman Machine, OrbStack, or Colima and re-run ./setup.sh."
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

CHROME_BIN=""
if CHROME_BIN="$(copilot_pi_find_chrome)"; then
  CHROME_VER="$("$CHROME_BIN" --version 2>/dev/null || echo "unknown")"
  ok "Google Chrome found: $CHROME_VER ($CHROME_BIN)"
  export CHROMIUM_PATH="$CHROME_BIN"
else
  warn "Google Chrome not found in /Applications or ~/Applications."
  echo "  Set CHROMIUM_PATH=/path/to/Chrome before Step 4 if you need interactive SSO sign-in."
fi

NODE_BIN=""
if NODE_BIN="$(find_node_22)"; then
  ok "Host Node.js 22+ found: $("$NODE_BIN" --version) ($NODE_BIN)"
  export PATH="$(dirname "$NODE_BIN"):$PATH"
else
  warn "Host Node.js 22+ not found (only needed for one-time Chrome SSO sign-in)."
  echo "  Install user-space Node 22+ without admin rights via nvm/fnm, or extract the"
  echo "  macOS tarball from https://nodejs.org so 'node' is at ~/.local/bin/node."
fi

# ---------------------------------------------------------------------------
# Step 2: Build container image
# ---------------------------------------------------------------------------
step_header "2/6 Build container image ($IMAGE_NAME)"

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
      if ask_yes_no "Use --no-cache (fetches latest apt, proxy, and pi)?" "n"; then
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
  if [[ -d "$SCRIPT_DIR/.host-proxy" ]]; then
    rm -rf "$SCRIPT_DIR/.host-proxy"
  fi
  ok "Built container image '$IMAGE_NAME'."
fi

# ---------------------------------------------------------------------------
# Step 3: Verify image tools, proxy, and pi config
# ---------------------------------------------------------------------------
step_header "3/6 Verify bundled tools, m365-proxy, and pi config"

if ask_yes_no "Run quick verification inside '$IMAGE_NAME'?" "y"; then
  "$CONTAINER_CLI" run --rm "$IMAGE_NAME" bash -euo pipefail -c '
    echo "  docker:     $(docker --version)"
    echo "  compose:    $(docker compose version)"
    echo "  jq:         $(jq --version)"
    echo "  curl:       $(curl --version | head -n 1)"
    echo "  playwright: $(playwright --version)"
    node -e "const { chromium } = require(\"playwright\"); console.log(\"  chromium:  \", chromium.executablePath())"
    echo "  pi:         $(pi --version)"
    test -f /root/.pi/agent/AGENTS.md && echo "  AGENTS.md:  present ($(wc -l < /root/.pi/agent/AGENTS.md) lines)"
    m365-proxy 4141 >/tmp/proxy.log 2>&1 &
    PROXY_OK=0
    for _ in $(seq 1 20); do
      if curl -sf http://127.0.0.1:4141/health >/dev/null 2>&1; then
        PROXY_OK=1
        break
      fi
      sleep 0.25
    done
    test "$PROXY_OK" -eq 1
    MODEL_COUNT="$(curl -sf http://127.0.0.1:4141/v1/models | jq ".data | length")"
    echo "  m365-proxy: healthy ($MODEL_COUNT models available)"
    PI_OFFLINE=1 pi --list-models >/dev/null 2>&1
    echo "  pi config:  OK (default: m365/gpt-5.5-think-deeper)"
  '
  ok "All bundled CLIs, Playwright, m365-proxy, and pi configuration verified."
else
  warn "Skipped image verification."
fi

# ---------------------------------------------------------------------------
# Step 4: One-time Chrome SSO/MFA sign-in
# ---------------------------------------------------------------------------
step_header "4/6 Microsoft 365 Copilot Chrome SSO sign-in"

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
  if [[ -z "$NODE_BIN" ]]; then
    err "Cannot run Chrome sign-in because host Node.js 22+ was not found."
    echo "Install Node.js 22+ (e.g. ~/.local/bin/node or nvm) and run ./auth-via-chrome.sh." >&2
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
# Step 5: Docker Compose + Playwright sibling-container smoke test
# ---------------------------------------------------------------------------
step_header "5/6 Smoke test: Docker Compose + host.docker.internal + Playwright"

if ask_yes_no "Run the end-to-end Docker Compose & Playwright smoke test?" "y"; then
  SMOKE_DIR="$(mktemp -d "$HOME/.copilot-pi-smoke.XXXXXX")"
  cleanup_smoke() {
    rm -rf "$SMOKE_DIR"
  }
  trap cleanup_smoke EXIT

  cat > "$SMOKE_DIR/index.html" <<'EOF'
{"status":"ok","source":"relative-bind-mount"}
EOF
  cat > "$SMOKE_DIR/docker-compose.yml" <<'EOF'
services:
  web:
    image: docker.io/library/nginx:alpine
    ports:
      - "18080:80"
    volumes:
      - ./index.html:/usr/share/nginx/html/index.html:ro
EOF

  COPILOT_PI_REPROBE_DOCKER=1 "$SCRIPT_DIR/run.sh" "$SMOKE_DIR" -- bash -euo pipefail -c '
    trap "docker compose down >/dev/null 2>&1 || true" EXIT
    docker compose up -d
    TARGET_HOST="host.docker.internal"
    for _ in $(seq 1 30); do
      if curl -sf "http://${TARGET_HOST}:18080/" >/dev/null 2>&1; then
        break
      fi
      if curl -sf "http://host.containers.internal:18080/" >/dev/null 2>&1; then
        TARGET_HOST="host.containers.internal"
        break
      fi
      sleep 0.5
    done
    curl -sf "http://${TARGET_HOST}:18080/" | jq -e ".source == \"relative-bind-mount\"" >/dev/null
    echo "  curl + jq:  verified relative bind mount via http://${TARGET_HOST}:18080/"
    TARGET_URL="http://${TARGET_HOST}:18080/" node -e "
      const { chromium } = require(\"playwright\");
      (async () => {
        const browser = await chromium.launch();
        const page = await browser.newPage();
        await page.goto(process.env.TARGET_URL);
        const text = await page.textContent(\"body\");
        if (!text.includes(\"relative-bind-mount\")) throw new Error(\"Unexpected body: \" + text);
        console.log(\"  playwright: verified DOM ->\", text.trim());
        await browser.close();
      })().catch((e) => { console.error(e); process.exit(1); });
    "
    docker compose down
    SELF_NAME="$(docker ps --filter "label=managed-by=copilot-pi" --format "{{.Names}}" | head -n 1)"
    test -n "$SELF_NAME"
    echo "  isolation:  copilot-pi still running after docker compose down ($SELF_NAME)"
  '

  cleanup_smoke
  trap - EXIT
  ok "End-to-end Docker Compose + Playwright smoke test passed!"
else
  warn "Skipped Docker Compose smoke test."
fi

# ---------------------------------------------------------------------------
# Step 6: Optional live pi verification + summary
# ---------------------------------------------------------------------------
step_header "6/6 Optional live pi check & next steps"

if [[ -f "$CACHE_DIR/msal-cache.json" ]]; then
  if ask_yes_no "Run a quick live M365 Copilot prompt via pi to verify end-to-end auth?" "n"; then
    "$SCRIPT_DIR/run.sh" --no-docker "$SCRIPT_DIR" -- \
      pi -p --no-session --tools bash 'Run `pwd` and reply with a single line containing the path and READY.'
    ok "Live pi check completed."
  fi
fi

printf '\n%s%sSetup complete!%s\n\n' "$BOLD" "$GREEN" "$RESET"
cat <<EOF
Launch copilot-pi on any project directory:
  $SCRIPT_DIR/run.sh ~/Projects/your-repo

Useful commands:
  $SCRIPT_DIR/run.sh -m ~/.shared/.env:ro ~/Projects/your-repo   # extra mirrored mount
  $SCRIPT_DIR/run.sh --no-docker ~/Projects/your-repo            # edit-only (no socket)
  $SCRIPT_DIR/update.sh                                          # pull updates & latest pi (keeps SSO login)
  $SCRIPT_DIR/uninstall.sh                                       # clean removal of all files & image

Optional shell alias (add to ~/.zshrc):
  alias copilot-pi="$SCRIPT_DIR/run.sh"
EOF
