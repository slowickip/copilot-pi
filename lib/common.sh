# Shared Bash 3.2-compatible helpers for copilot-pi macOS scripts.
# Architecture:
#   - m365-proxy runs inside a lightweight node:24-slim container (Docker or Podman)
#     publishing only 127.0.0.1:4141 on macOS loopback.
#   - pi (@earendil-works/pi-coding-agent) is extracted from that image into .host-pi/
#     and runs natively on macOS using user-space Node.js (zero admin privileges).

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

  if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
    printf 'docker\n'
    return 0
  fi
  if command -v podman >/dev/null 2>&1 && podman info >/dev/null 2>&1; then
    printf 'podman\n'
    return 0
  fi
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

# Returns 0 if the active container engine is Podman (direct CLI or docker shim).
copilot_pi_is_podman() {
  local cli="$1"
  if [[ "$cli" == "podman" ]]; then
    return 0
  fi
  if "$cli" --version 2>&1 | grep -qi "podman"; then
    return 0
  fi
  if "$cli" version 2>&1 | grep -qi "podman"; then
    return 0
  fi
  local info_probe
  info_probe="$("$cli" info --format '{{.DockerRootDir}} {{.DefaultRuntime}} {{.Name}} {{.OperatingSystem}}' 2>/dev/null || true)"
  if printf '%s\n' "$info_probe" | grep -qiE "podman|containers/storage|(^| )crun( |$)"; then
    return 0
  fi
  local srv_ver
  srv_ver="$("$cli" info --format '{{.ServerVersion}}' 2>/dev/null || true)"
  case "$srv_ver" in
    4.*|5.*|6.*) return 0 ;;
  esac
  if "$cli" info 2>&1 | grep -qiE "podman|containers/storage|ociRuntime:.*crun|Default Runtime:.*crun"; then
    return 0
  fi
  return 1
}

# Compute a deterministic hash of files baked into the container image.
copilot_pi_config_hash() {
  local repo_dir="$1"
  local files=(
    "$repo_dir/Dockerfile"
    "$repo_dir/pi-config/models.json"
    "$repo_dir/pi-config/settings.json"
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

# Returns 0 if node binary at $1 is >= 22.19.0 (required by pi 1.9+).
copilot_pi_node_ok() {
  local bin="$1"
  [[ -x "$bin" ]] || return 1
  "$bin" -e '
    const [maj, min] = process.versions.node.split(".").map(Number);
    process.exit((maj > 22 || (maj === 22 && min >= 19)) ? 0 : 1);
  ' >/dev/null 2>&1
}

# Find user-space Node.js >= 22.19.0 on macOS (no admin required).
copilot_pi_find_node() {
  local candidate
  if [[ -n "${COPILOT_PI_NODE:-}" ]] && copilot_pi_node_ok "$COPILOT_PI_NODE"; then
    printf '%s\n' "$COPILOT_PI_NODE"
    return 0
  fi
  if command -v node >/dev/null 2>&1; then
    candidate="$(command -v node)"
    if copilot_pi_node_ok "$candidate"; then
      printf '%s\n' "$candidate"
      return 0
    fi
  fi
  for candidate in \
    "$HOME/.local/bin/node" \
    "/opt/homebrew/bin/node" \
    "/usr/local/bin/node"
  do
    if copilot_pi_node_ok "$candidate"; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  if [[ -d "$HOME/.nvm/versions/node" ]]; then
    local nvm_node
    for nvm_node in $(ls -1d "$HOME/.nvm/versions/node"/v*/bin/node 2>/dev/null | sort -Vr); do
      if copilot_pi_node_ok "$nvm_node"; then
        printf '%s\n' "$nvm_node"
        return 0
      fi
    done
  fi
  if [[ -d "$HOME/.local/share/fnm/node-versions" ]]; then
    local fnm_node
    for fnm_node in $(ls -1d "$HOME/.local/share/fnm/node-versions"/v*/installation/bin/node 2>/dev/null | sort -Vr); do
      if copilot_pi_node_ok "$fnm_node"; then
        printf '%s\n' "$fnm_node"
        return 0
      fi
    done
  fi
  return 1
}

# Extract a directory from the container image onto the macOS host, automatically
# refreshing it whenever the built image ID changes.
# Args: $1=cli $2=image $3=src_path_in_image $4=dest_dir_on_host $5=required_rel_file
copilot_pi_extract_from_image() {
  local cli="$1"
  local image_name="$2"
  local src_path="$3"
  local dest_dir="$4"
  local required_rel="$5"

  local current_id extracted_id=""
  current_id="$("$cli" image inspect --format '{{.Id}}' "$image_name" 2>/dev/null || true)"
  if [[ -f "$dest_dir/.image-id" ]]; then
    extracted_id="$(cat "$dest_dir/.image-id" 2>/dev/null || true)"
  fi

  if [[ ! -e "$dest_dir/$required_rel" || ( -n "$current_id" && "$extracted_id" != "$current_id" ) ]]; then
    echo "Extracting $(basename "$dest_dir") from '$image_name' image (via $cli)..." >&2
    local cid
    cid="$("$cli" create "$image_name")"
    rm -rf "$dest_dir"
    "$cli" cp "${cid}:${src_path}" "$dest_dir"
    "$cli" rm "$cid" >/dev/null
    if [[ -n "$current_id" ]]; then
      printf '%s\n' "$current_id" > "$dest_dir/.image-id"
    fi
  fi
}

# Sync pi's models.json and settings.json into the host agent dir (preserving sessions).
copilot_pi_sync_agent_config() {
  local repo_dir="$1"
  local agent_dir="$2"
  local port="${3:-4141}"

  mkdir -p -m 700 "$agent_dir"
  if [[ "$port" == "4141" ]]; then
    cp "$repo_dir/pi-config/models.json" "$agent_dir/models.json"
  else
    sed "s|http://127.0.0.1:4141/v1|http://127.0.0.1:${port}/v1|g" \
      "$repo_dir/pi-config/models.json" > "$agent_dir/models.json"
  fi
  cp "$repo_dir/pi-config/settings.json" "$agent_dir/settings.json"
}

# Ensure the lightweight m365-proxy background container is running and healthy
# on http://127.0.0.1:<port> (restarts automatically if the image was updated).
copilot_pi_ensure_proxy() {
  local cli="$1"
  local image_name="$2"
  local cache_dir="$3"
  local port="${4:-4141}"
  local container_name="${COPILOT_PI_PROXY_NAME:-copilot-pi-proxy}"

  mkdir -p -m 700 "$cache_dir"

  local target_img_id running_img_id running_state
  target_img_id="$("$cli" image inspect --format '{{.Id}}' "$image_name" 2>/dev/null || true)"
  running_state="$("$cli" inspect --format '{{.State.Running}}' "$container_name" 2>/dev/null || echo "missing")"
  running_img_id="$("$cli" inspect --format '{{.Image}}' "$container_name" 2>/dev/null || true)"

  if [[ "$running_state" == "true" && ( -z "$target_img_id" || "$running_img_id" == "$target_img_id" ) ]]; then
    if curl -sf "http://127.0.0.1:${port}/health" >/dev/null 2>&1; then
      return 0
    fi
  fi

  # Remove stale/stopped/outdated proxy container if present
  if [[ "$running_state" != "missing" ]]; then
    "$cli" rm -f "$container_name" >/dev/null 2>&1 || true
  fi

  local sec_args=()
  if copilot_pi_is_podman "$cli"; then
    sec_args=(--security-opt label=disable)
  fi

  local chrome_bin chrome_major="131"
  if chrome_bin="$(copilot_pi_find_chrome)"; then
    chrome_major="$("$chrome_bin" --version | sed -E 's/[^0-9]*([0-9]+).*/\1/')"
  fi

  "$cli" run -d \
    --name "$container_name" \
    --label "managed-by=copilot-pi" \
    --restart unless-stopped \
    ${sec_args[@]+"${sec_args[@]}"} \
    -p "127.0.0.1:${port}:4141" \
    -v "${cache_dir}:/root/.config/opencode-m365" \
    -e HOST=0.0.0.0 \
    -e M365_AVOID_THROTTLING=1 \
    -e M365_DEBUG=1 \
    -e M365_NO_CODE_INTERPRETER="${M365_NO_CODE_INTERPRETER:-1}" \
    -e M365_FRAMING_VARIANT="${M365_FRAMING_VARIANT:-relay_batch}" \
    -e M365_LOGIN_UA="Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/${chrome_major}.0.0.0 Safari/537.36" \
    "$image_name" >/dev/null

  local ready=0
  for _ in $(seq 1 40); do
    if curl -sf "http://127.0.0.1:${port}/health" >/dev/null 2>&1; then
      ready=1
      break
    fi
    sleep 0.25
  done

  if [[ "$ready" -ne 1 ]]; then
    echo "Error: m365-proxy did not pass http://127.0.0.1:${port}/health within 10s." >&2
    echo "Recent container logs:" >&2
    "$cli" logs --tail 30 "$container_name" >&2 || true
    return 1
  fi
}

copilot_pi_stop_proxy() {
  local cli="$1"
  local container_name="${COPILOT_PI_PROXY_NAME:-copilot-pi-proxy}"
  if "$cli" inspect "$container_name" >/dev/null 2>&1; then
    "$cli" rm -f "$container_name" >/dev/null 2>&1 || true
    echo "Stopped proxy container '$container_name'."
  else
    echo "Proxy container '$container_name' is not running."
  fi
}
