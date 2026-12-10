# Shared Bash 3.2-compatible helpers for copilot-pi macOS scripts.
# Supports Docker Desktop (with or without admin), OrbStack, Colima,
# Rancher Desktop, and Podman (Podman Desktop / Podman Machine).

# Detect container CLI on macOS host ("docker" or "podman").
# Override with COPILOT_PI_CLI=podman or COPILOT_PI_CLI=docker.
copilot_pi_detect_cli() {
  if [[ -n "${COPILOT_PI_CLI:-}" ]]; then
    if command -v "$COPILOT_PI_CLI" >/dev/null 2>&1; then
      printf '%s\n' "$COPILOT_PI_CLI"
      return 0
    fi
    echo "Error: COPILOT_PI_CLI='$COPILOT_PI_CLI' not found in PATH." >&2
    return 1
  fi

  # Prefer whichever engine is currently reachable, checking docker then podman
  if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
    printf 'docker\n'
    return 0
  fi
  if command -v podman >/dev/null 2>&1 && podman info >/dev/null 2>&1; then
    printf 'podman\n'
    return 0
  fi
  # Neither daemon is running yet; report whichever binary is installed
  if command -v docker >/dev/null 2>&1; then
    printf 'docker\n'
    return 0
  fi
  if command -v podman >/dev/null 2>&1; then
    printf 'podman\n'
    return 0
  fi
  return 1
}

# Returns 0 if the active container engine is Podman (either direct `podman` CLI
# or a `docker` shim backed by Podman Desktop / podman-docker).
copilot_pi_is_podman() {
  local cli="$1"
  if [[ "$cli" == "podman" ]]; then
    return 0
  fi
  if "$cli" --version 2>&1 | grep -qi "podman"; then
    return 0
  fi
  if "$cli" info 2>&1 | grep -qiE "podman|apiversion:.*podman|ociRuntime:.*crun"; then
    return 0
  fi
  return 1
}

# Compute a deterministic hash of files baked into the Docker image so run.sh
# can warn if the repo was updated via git pull without rebuilding the image.
copilot_pi_config_hash() {
  local repo_dir="$1"
  local files=(
    "$repo_dir/Dockerfile"
    "$repo_dir/pi-config/models.json"
    "$repo_dir/pi-config/settings.json"
    "$repo_dir/pi-config/AGENTS.md"
  )
  local existing=()
  local f
  for f in "${files[@]}"; do
    if [[ -f "$f" ]]; then
      existing+=("$f")
    fi
  done
  if [[ "${#existing[@]}" -eq 0 ]]; then
    echo "unknown"
    return 0
  fi
  if command -v shasum >/dev/null 2>&1; then
    cat "${existing[@]}" | shasum -a 256 | awk '{print substr($1, 1, 16)}'
  elif command -v sha256sum >/dev/null 2>&1; then
    cat "${existing[@]}" | sha256sum | awk '{print substr($1, 1, 16)}'
  else
    echo "unknown"
  fi
}

# Find Google Chrome in /Applications or ~/Applications (no-admin Mac friendly).
copilot_pi_find_chrome() {
  if [[ -n "${CHROMIUM_PATH:-}" && -x "$CHROMIUM_PATH" ]]; then
    printf '%s\n' "$CHROMIUM_PATH"
    return 0
  fi
  local candidate
  for candidate in \
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" \
    "$HOME/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
  do
    if [[ -x "$candidate" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

# Resolve the Docker/Podman API socket mount source that actually works inside
# the container for the active macOS runtime.
#
# Args:
#   $1: container CLI ("docker" or "podman")
#   $2: image name (e.g. copilot-pi)
#   $3: cache dir  (e.g. ~/.m365-proxy-cache)
#   $4: force reprobe ("1" to ignore cache, default "0")
#
# Prints the verified mount source path to stdout. Returns non-zero if none works.
copilot_pi_resolve_docker_socket() {
  local cli="$1"
  local image_name="$2"
  local cache_dir="$3"
  local force_reprobe="${4:-0}"

  if [[ -n "${COPILOT_PI_DOCKER_SOCKET:-}" ]]; then
    printf '%s\n' "$COPILOT_PI_DOCKER_SOCKET"
    return 0
  fi

  local is_podman=0
  local sec_args=()
  if copilot_pi_is_podman "$cli"; then
    is_podman=1
    sec_args=(--security-opt label=disable)
  fi

  local active_ctx="" active_host="" podman_remote_sock="" podman_machine_sock=""
  if [[ "$is_podman" -eq 1 ]]; then
    active_ctx="podman"
    active_host="${DOCKER_HOST:-${CONTAINER_HOST:-}}"
    podman_remote_sock="$(podman info --format '{{.Host.RemoteSocket.Path}}' 2>/dev/null || "$cli" info --format '{{.Host.RemoteSocket.Path}}' 2>/dev/null || true)"
    podman_machine_sock="$(podman machine inspect --format '{{.ConnectionInfo.PodmanSocket.Path}}' 2>/dev/null || true)"
  else
    active_ctx="$("$cli" context inspect --format '{{.Name}}' 2>/dev/null || echo default)"
    active_host="${DOCKER_HOST:-$("$cli" context inspect --format '{{.Endpoints.docker.Host}}' 2>/dev/null || true)}"
  fi

  local cache_key="${cli}|${is_podman}|${active_ctx}|${active_host}|${podman_remote_sock}|${podman_machine_sock}"
  local cache_file="${cache_dir}/docker-socket.cache"

  if [[ "$force_reprobe" != "1" && -f "$cache_file" ]]; then
    local cached_key cached_sock
    cached_key="$(sed -n '1p' "$cache_file" 2>/dev/null || true)"
    cached_sock="$(sed -n '2p' "$cache_file" 2>/dev/null || true)"
    if [[ "$cached_key" == "$cache_key" && -n "$cached_sock" ]]; then
      printf '%s\n' "$cached_sock"
      return 0
    fi
  fi

  local candidates=()
  add_candidate() {
    local cand="$1"
    [[ -z "$cand" ]] && return 0
    cand="${cand#unix://}"
    local existing
    for existing in ${candidates[@]+"${candidates[@]}"}; do
      if [[ "$existing" == "$cand" ]]; then
        return 0
      fi
    done
    candidates+=("$cand")
  }

  if [[ "$is_podman" -eq 1 ]]; then
    # Podman Machine on macOS: try in-VM RemoteSocket.Path first (e.g.
    # /run/user/501/podman/podman.sock or /run/podman/podman.sock), then
    # common VM paths, then macOS forwarded socket and Docker compat path.
    add_candidate "$podman_remote_sock"
    add_candidate "/run/podman/podman.sock"
    add_candidate "/run/user/501/podman/podman.sock"
    add_candidate "/run/user/1000/podman/podman.sock"
    add_candidate "$podman_machine_sock"
    add_candidate "$active_host"
    add_candidate "/var/run/docker.sock"
  else
    local host_sock=""
    if [[ "$active_host" == unix://* ]]; then
      host_sock="${active_host#unix://}"
    fi
    case "$host_sock" in
      */.docker/run/docker.sock)
        # Docker Desktop: prefer user socket first (works even when "Allow the
        # default Docker socket to be used" is OFF on no-admin Macs).
        add_candidate "$host_sock"
        add_candidate "/var/run/docker.sock"
        ;;
      */.colima/*|*/.rd/*|*/.orbstack/*)
        # Lima/VM-based runtimes usually expose /var/run/docker.sock inside the VM.
        add_candidate "/var/run/docker.sock"
        add_candidate "$host_sock"
        ;;
      *)
        add_candidate "$host_sock"
        add_candidate "/var/run/docker.sock"
        if [[ -S "$HOME/.docker/run/docker.sock" ]]; then
          add_candidate "$HOME/.docker/run/docker.sock"
        fi
        ;;
    esac
  fi

  local cand last_cand=""
  for cand in ${candidates[@]+"${candidates[@]}"}; do
    last_cand="$cand"
    if "$cli" run --rm --entrypoint "" \
      ${sec_args[@]+"${sec_args[@]}"} \
      -v "${cand}:/var/run/docker.sock" \
      "$image_name" \
      bash -c 'test -S /var/run/docker.sock && docker info >/dev/null 2>&1' >/dev/null 2>&1
    then
      mkdir -p -m 700 "$cache_dir"
      printf '%s\n%s\n' "$cache_key" "$cand" > "$cache_file"
      printf '%s\n' "$cand"
      return 0
    fi
  done

  echo "Error: could not reach the host container daemon from inside '$image_name'." >&2
  echo "  CLI / engine:    $cli (podman=$is_podman)" >&2
  echo "  Active context:  $active_ctx" >&2
  echo "  Active host:     ${active_host:-<unset>}" >&2
  if [[ "$is_podman" -eq 1 ]]; then
    echo "  Podman VM sock:  ${podman_remote_sock:-<unknown>}" >&2
    echo "  Podman host sock:${podman_machine_sock:-<unknown>}" >&2
  fi
  echo "  Socket candidates tried:" >&2
  for cand in ${candidates[@]+"${candidates[@]}"}; do
    echo "    - $cand" >&2
  done
  if [[ -n "$last_cand" ]]; then
    echo "Diagnostic from last candidate ($last_cand):" >&2
    "$cli" run --rm --entrypoint "" \
      ${sec_args[@]+"${sec_args[@]}"} \
      -v "${last_cand}:/var/run/docker.sock" \
      "$image_name" \
      bash -c 'ls -la /var/run/docker.sock 2>&1; docker version 2>&1' >&2 || true
  fi
  echo "Tip: set COPILOT_PI_DOCKER_SOCKET=/path/to/socket or pass --no-docker." >&2
  return 1
}
