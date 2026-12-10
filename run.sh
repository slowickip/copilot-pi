#!/usr/bin/env bash
# Launch the copilot-pi dev container on macOS (Docker or Podman) with:
#   - Project repo mounted at its exact macOS host path (-v "$PROJECT_DIR:$PROJECT_DIR" -w "$PROJECT_DIR")
#   - Host Docker/Podman socket auto-detected and attached (unless --no-docker)
#   - Optional extra mirrored host mounts (-m/--mount or COPILOT_PI_EXTRA_MOUNTS)
#   - Persistent M365 auth cache mounted at /root/.config/opencode-m365
#   - m365-proxy started automatically in the background on http://127.0.0.1:4141
#
# Usage:
#   ./run.sh [options] [PROJECT_DIR] [-- <command...>]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd -P)"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"

usage() {
  cat <<'EOF'
Usage: ./run.sh [options] [PROJECT_DIR] [-- <command...>]

Options:
  -m, --mount <path[:ro]>  Mount an extra host file or directory at its identical
                           macOS path (repeatable; append :ro for read-only)
      --no-docker          Start without mounting the host Docker/Podman socket
  -h, --help               Show this help message

Environment overrides:
  COPILOT_PI_CLI           Container CLI to use ("docker" or "podman", auto-detected)
  M365_CACHE_DIR           Host MSAL cache directory (default: ~/.m365-proxy-cache)
  COPILOT_PI_IMAGE         Container image name (default: copilot-pi)
  COPILOT_PI_DOCKER_SOCKET Override socket mount source path (auto-probed by default)
  COPILOT_PI_EXTRA_MOUNTS  Extra mirrored mounts separated by ';' or newlines

Examples:
  ./run.sh
  ./run.sh ~/Projects/my-app
  ./run.sh -m ~/.shared/.env:ro -m ~/certs:ro ~/Projects/my-app
  ./run.sh --no-docker ~/Projects/my-app
  ./run.sh ~/Projects/my-app -- docker compose ps
EOF
}

resolve_canonical_path() {
  local target="$1"
  if [[ -d "$target" ]]; then
    (cd "$target" && pwd -P)
  elif [[ -e "$target" ]]; then
    local dir base
    dir="$(cd "$(dirname "$target")" && pwd -P)"
    base="$(basename "$target")"
    printf '%s/%s\n' "$dir" "$base"
  else
    return 1
  fi
}

EXTRA_MOUNT_ARGS=()
add_extra_mount() {
  local spec="$1"
  local mode=""
  local raw_path="$spec"
  case "$spec" in
    *:ro)
      raw_path="${spec%:ro}"
      mode=":ro"
      ;;
    *:rw)
      raw_path="${spec%:rw}"
      mode=":rw"
      ;;
  esac
  if [[ ! -e "$raw_path" ]]; then
    echo "Error: extra mount path does not exist: $raw_path" >&2
    exit 1
  fi
  local abs_path
  abs_path="$(resolve_canonical_path "$raw_path")"
  EXTRA_MOUNT_ARGS+=(-v "${abs_path}:${abs_path}${mode}")
}

if [[ -n "${COPILOT_PI_EXTRA_MOUNTS:-}" ]]; then
  while IFS= read -r entry; do
    [[ -z "$entry" ]] && continue
    add_extra_mount "$entry"
  done < <(printf '%s\n' "$COPILOT_PI_EXTRA_MOUNTS" | tr ';' '\n')
fi

MOUNT_DOCKER=1
PROJECT_ARG=""
CMD_ARGS=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    --no-docker)
      MOUNT_DOCKER=0
      shift
      ;;
    -m|--mount)
      if [[ $# -lt 2 ]]; then
        echo "Error: $1 requires a path argument" >&2
        exit 1
      fi
      add_extra_mount "$2"
      shift 2
      ;;
    --mount=*)
      add_extra_mount "${1#--mount=}"
      shift
      ;;
    --)
      shift
      CMD_ARGS=("$@")
      break
      ;;
    -*)
      echo "Error: unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
    *)
      if [[ -n "$PROJECT_ARG" ]]; then
        echo "Error: unexpected extra argument: $1 (use '--' before container commands)" >&2
        usage >&2
        exit 1
      fi
      PROJECT_ARG="$1"
      shift
      ;;
  esac
done

PROJECT_DIR="${PROJECT_ARG:-$(pwd)}"
if [[ ! -d "$PROJECT_DIR" ]]; then
  echo "Error: directory does not exist: $PROJECT_DIR" >&2
  if [[ -d "$HOME$PROJECT_DIR" ]]; then
    echo "Did you mean: $HOME$PROJECT_DIR ?" >&2
  fi
  exit 1
fi
PROJECT_DIR="$(resolve_canonical_path "$PROJECT_DIR")"
if [[ "$PROJECT_DIR" == "/" ]]; then
  echo "Error: refusing to mount root directory '/'" >&2
  exit 1
fi

if ! CONTAINER_CLI="$(copilot_pi_detect_cli)"; then
  echo "Error: neither 'docker' nor 'podman' found in PATH." >&2
  exit 1
fi
if ! "$CONTAINER_CLI" info >/dev/null 2>&1; then
  echo "Error: container engine ($CONTAINER_CLI) is not running or not reachable." >&2
  echo "Start Docker Desktop, Podman Machine, OrbStack, or Colima and retry." >&2
  exit 1
fi

IMAGE_NAME="${COPILOT_PI_IMAGE:-copilot-pi}"
if ! "$CONTAINER_CLI" image inspect "$IMAGE_NAME" >/dev/null 2>&1; then
  echo "Error: image '$IMAGE_NAME' is not built yet. Run ./setup.sh or ./update.sh first." >&2
  exit 1
fi

# Warn if Dockerfile or pi-config/* changed since this image was built
LOCAL_HASH="$(copilot_pi_config_hash "$SCRIPT_DIR")"
IMAGE_HASH="$("$CONTAINER_CLI" image inspect --format '{{index .Config.Labels "copilot-pi.config-hash"}}' "$IMAGE_NAME" 2>/dev/null || true)"
if [[ -n "$LOCAL_HASH" && "$LOCAL_HASH" != "unknown" && "$IMAGE_HASH" != "$LOCAL_HASH" ]]; then
  echo "Note: repo config/Dockerfile changed since '$IMAGE_NAME' was built. Run $SCRIPT_DIR/update.sh to apply updates." >&2
fi

CACHE_DIR="${M365_CACHE_DIR:-$HOME/.m365-proxy-cache}"
mkdir -p -m 700 "$CACHE_DIR"
if [[ ! -f "$CACHE_DIR/msal-cache.json" ]]; then
  echo "Note: $CACHE_DIR/msal-cache.json not found yet. Run $SCRIPT_DIR/auth-via-chrome.sh on macOS before using pi." >&2
fi

DOCKER_MOUNT_ARGS=()
SECURITY_ARGS=()
if copilot_pi_is_podman "$CONTAINER_CLI"; then
  # Podman Machine runs Fedora CoreOS with SELinux enforcing; disable label
  # confinement so the container can access the mounted host socket/files.
  SECURITY_ARGS=(--security-opt label=disable)
fi

if [[ "$MOUNT_DOCKER" -eq 1 ]]; then
  DOCKER_SOCK="$(copilot_pi_resolve_docker_socket "$CONTAINER_CLI" "$IMAGE_NAME" "$CACHE_DIR" "${COPILOT_PI_REPROBE_DOCKER:-0}")"
  # Mount to /run/docker.sock (real dir in Ubuntu; /var/run -> /run symlink exposes /var/run/docker.sock)
  DOCKER_MOUNT_ARGS=(-v "${DOCKER_SOCK}:/run/docker.sock")
fi

CHROME_BIN=""
if CHROME_BIN="$(copilot_pi_find_chrome)"; then
  CHROME_MAJOR="$("$CHROME_BIN" --version | sed -E 's/[^0-9]*([0-9]+).*/\1/')"
else
  CHROME_MAJOR="131"
fi

CONTAINER_NAME="copilot-pi-$$"

TTY_ARGS=(-i)
if [[ -t 0 && -t 1 ]]; then
  TTY_ARGS=(-it)
fi

CONTAINER_ENTRYPOINT='
  m365-proxy 4141 >/tmp/m365-proxy.log 2>&1 &
  PROXY_READY=0
  for _ in $(seq 1 20); do
    if curl -sf http://127.0.0.1:4141/health >/dev/null 2>&1; then
      PROXY_READY=1
      break
    fi
    sleep 0.25
  done
  if [ "$PROXY_READY" -ne 1 ]; then
    echo "Warning: m365-proxy did not pass /health within 5s (check /tmp/m365-proxy.log)" >&2
  fi
  if [ "$#" -gt 0 ]; then
    exec "$@"
  fi
  echo "Workspace:  $PWD"
  echo "m365-proxy: http://127.0.0.1:4141 (logs: /tmp/m365-proxy.log)"
  if [ -S /var/run/docker.sock ]; then
    if docker info >/dev/null 2>&1; then
      echo "Docker CLI: connected (reach Compose services via http://host.docker.internal:<port>)"
    else
      echo "Docker CLI: socket mounted but unreachable (re-run with COPILOT_PI_REPROBE_DOCKER=1)"
    fi
  else
    echo "Docker CLI: disabled (--no-docker)"
  fi
  echo "pi version: $(pi --version 2>/dev/null || echo unknown)"
  echo "Try:        pi -p \"List the files in this repo\""
  exec bash
'

exec "$CONTAINER_CLI" run "${TTY_ARGS[@]}" --rm \
  --name "$CONTAINER_NAME" \
  --label "managed-by=copilot-pi" \
  ${SECURITY_ARGS[@]+"${SECURITY_ARGS[@]}"} \
  -v "$PROJECT_DIR:$PROJECT_DIR" \
  -w "$PROJECT_DIR" \
  ${DOCKER_MOUNT_ARGS[@]+"${DOCKER_MOUNT_ARGS[@]}"} \
  ${EXTRA_MOUNT_ARGS[@]+"${EXTRA_MOUNT_ARGS[@]}"} \
  -v "$CACHE_DIR:/root/.config/opencode-m365" \
  -e M365_AVOID_THROTTLING=1 \
  -e M365_DEBUG=1 \
  -e M365_LOGIN_UA="Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/${CHROME_MAJOR}.0.0.0 Safari/537.36" \
  "$IMAGE_NAME" bash -c "$CONTAINER_ENTRYPOINT" -- ${CMD_ARGS[@]+"${CMD_ARGS[@]}"}
