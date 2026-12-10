#!/usr/bin/env bash
# Uninstall copilot-pi from macOS and remove all created artifacts:
#   - Running/stopped copilot-pi containers (Docker and/or Podman)
#   - copilot-pi container image(s)
#   - ~/.m365-proxy-cache (MSAL token cache, browser profile, logs, socket cache)
#   - Any leftover ~/.copilot-pi-smoke.* temp directories
#   - The cloned copilot-pi repository directory itself (including .host-proxy/)
#
# Usage:
#   ./uninstall.sh [options]
#
# Options:
#       --keep-auth   Keep ~/.m365-proxy-cache (preserve Chrome SSO login)
#       --keep-repo   Keep this cloned repository directory (still removes .host-proxy/)
#   -y, --yes         Skip confirmation prompts
#   -h, --help        Show this help message
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd -P)"
CACHE_DIR="${M365_CACHE_DIR:-$HOME/.m365-proxy-cache}"
IMAGE_NAME="${COPILOT_PI_IMAGE:-copilot-pi}"

KEEP_AUTH=0
KEEP_REPO=0
AUTO_YES=0

usage() {
  cat <<'EOF'
Usage: ./uninstall.sh [options]

Removes copilot-pi containers, image, auth cache, temp files, and this repo.

Options:
      --keep-auth   Keep ~/.m365-proxy-cache (preserve MSAL login cache)
      --keep-repo   Keep the cloned repository directory (removes .host-proxy/)
  -y, --yes         Do not prompt for confirmation
  -h, --help        Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --keep-auth)
      KEEP_AUTH=1
      shift
      ;;
    --keep-repo)
      KEEP_REPO=1
      shift
      ;;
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

ask_confirm() {
  local prompt="$1"
  if [[ "$AUTO_YES" -eq 1 ]]; then
    return 0
  fi
  local reply=""
  printf '%s [y/N] ' "$prompt"
  if ! IFS= read -r reply; then
    return 1
  fi
  case "$reply" in
    y|Y|yes|YES|Yes) return 0 ;;
    *) return 1 ;;
  esac
}

# Safety check before ever removing $SCRIPT_DIR
SAFE_TO_DELETE_REPO=0
if [[ "$SCRIPT_DIR" != "/" && "$SCRIPT_DIR" != "$HOME" && "$SCRIPT_DIR" != "/Users" && "$SCRIPT_DIR" != "/tmp" && "$SCRIPT_DIR" != "/private/tmp" ]] \
   && [[ -f "$SCRIPT_DIR/Dockerfile" && -f "$SCRIPT_DIR/run.sh" && -f "$SCRIPT_DIR/pi-config/models.json" ]]
then
  SAFE_TO_DELETE_REPO=1
fi

echo "This will remove the following copilot-pi artifacts:"
echo "  - Containers labeled managed-by=copilot-pi (Docker / Podman)"
echo "  - Container image '$IMAGE_NAME' (Docker / Podman)"
if [[ "$KEEP_AUTH" -eq 0 ]]; then
  echo "  - Auth & runtime cache: $CACHE_DIR"
else
  echo "  - Auth cache: KEPT (--keep-auth): $CACHE_DIR"
fi
echo "  - Any leftover temp dirs: $HOME/.copilot-pi-smoke.*"
if [[ "$KEEP_REPO" -eq 0 ]]; then
  if [[ "$SAFE_TO_DELETE_REPO" -eq 1 ]]; then
    echo "  - Cloned repository directory: $SCRIPT_DIR"
  else
    echo "  - Cloned repository directory: SKIPPED (safety check failed for $SCRIPT_DIR)"
    KEEP_REPO=1
  fi
else
  echo "  - Cloned repository directory: KEPT (--keep-repo); removing $SCRIPT_DIR/.host-proxy"
fi

echo ""
if ! ask_confirm "Proceed with uninstall?"; then
  echo "Uninstall cancelled."
  exit 0
fi

# 1. Remove containers and images from any available & reachable engine (docker and/or podman)
cleanup_engine() {
  local cli="$1"
  if ! command -v "$cli" >/dev/null 2>&1; then
    return 0
  fi
  if ! "$cli" info >/dev/null 2>&1; then
    echo "Note: $cli is installed but not running; skipping $cli cleanup." >&2
    return 0
  fi

  local cids
  cids="$("$cli" ps -aq --filter "label=managed-by=copilot-pi" 2>/dev/null || true)"
  if [[ -n "$cids" ]]; then
    echo "Removing copilot-pi containers ($cli)..."
    # shellcheck disable=SC2086
    "$cli" rm -f $cids >/dev/null 2>&1 || true
  fi

  local img
  for img in "$IMAGE_NAME" "localhost/${IMAGE_NAME}"; do
    if "$cli" image inspect "$img" >/dev/null 2>&1; then
      echo "Removing container image '$img' ($cli)..."
      "$cli" rmi -f "$img" >/dev/null 2>&1 || true
    fi
  done
}

cleanup_engine docker
# Avoid running twice if docker is just a symlink/shim to podman
if command -v podman >/dev/null 2>&1; then
  if ! command -v docker >/dev/null 2>&1 || ! docker --version 2>&1 | grep -qi "podman"; then
    cleanup_engine podman
  fi
fi

# 2. Remove host auth & runtime cache
if [[ "$KEEP_AUTH" -eq 0 ]]; then
  if [[ -d "$CACHE_DIR" ]]; then
    echo "Removing cache directory: $CACHE_DIR"
    rm -rf "$CACHE_DIR"
  fi
fi

# 3. Remove any leftover smoke-test temp directories
for smoke_dir in "$HOME"/.copilot-pi-smoke.*; do
  if [[ -d "$smoke_dir" ]]; then
    echo "Removing temp directory: $smoke_dir"
    rm -rf "$smoke_dir"
  fi
done

# 4. Notify if shell rc files reference copilot-pi alias
for rc_file in "$HOME/.zshrc" "$HOME/.bash_profile" "$HOME/.bashrc"; do
  if [[ -f "$rc_file" ]] && grep -q "copilot-pi" "$rc_file" 2>/dev/null; then
    echo "Note: $rc_file contains a reference to 'copilot-pi' (remove manually if added as an alias)."
  fi
done

# 5. Remove .host-proxy or the entire cloned repo directory
if [[ "$KEEP_REPO" -eq 1 ]]; then
  if [[ -d "$SCRIPT_DIR/.host-proxy" ]]; then
    echo "Removing extracted proxy directory: $SCRIPT_DIR/.host-proxy"
    rm -rf "$SCRIPT_DIR/.host-proxy"
  fi
  echo "Uninstall complete! (Repository kept at $SCRIPT_DIR)"
  exit 0
fi

# Grouped block ensures Bash parses all remaining commands before deleting this script on disk.
{
  echo "Removing repository directory: $SCRIPT_DIR"
  cd "$HOME"
  rm -rf "$SCRIPT_DIR"
  echo "Uninstall complete!"
  echo "If your terminal was inside $SCRIPT_DIR, run: cd ~"
  exit 0
}
