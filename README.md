# copilot-pi

Single-container macOS setup (works with **Docker** and **Podman**) bundling **Node.js 24**, **Playwright**, **Docker CLI + Compose plugin**, **`jq`**, **`curl`**, [**m365-copilot-proxy**](https://github.com/cramt/m365-copilot-proxy), and [**pi**](https://www.npmjs.com/package/@earendil-works/pi-coding-agent) (`@earendil-works/pi-coding-agent`). Designed for locked-down macOS laptops (no local admin privileges required for agent tooling) so `pi` can both **edit code** and **build, run, and validate Docker Compose apps** using your Microsoft 365 Copilot seat.

## What's included

- `setup.sh` — Interactive all-in-one macOS setup wizard (preflight checks, image build, tool verification, Chrome SSO sign-in, and Compose + Playwright smoke test).
- `update.sh` — One-command updater for existing installations (`git pull`, fast `pi` upgrade without redoing slow layers, socket re-probe; preserves `~/.m365-proxy-cache`).
- `uninstall.sh` — Cleanly removes `copilot-pi` containers, image, `~/.m365-proxy-cache`, temp files, and the cloned repo directory (`--keep-auth` / `--keep-repo` supported).
- `Dockerfile` — Based on `mcr.microsoft.com/playwright:v1.58.2-noble` (Node 24 + pre-installed Chromium/Firefox/WebKit in `/ms-playwright`), adds Linux `docker-ce-cli` + `docker-compose-plugin` (client only, no nested daemon), `jq`, `curl`, globally resolvable `playwright@1.58.2`, `m365-copilot-proxy`, and `@earendil-works/pi-coding-agent` (v1.9+).
- `pi-config/models.json` & `pi-config/settings.json` — Pre-configures `pi` to talk to the local proxy at `http://127.0.0.1:4141/v1` with `gpt-5.5-think-deeper` as the default model.
- `pi-config/AGENTS.md` — Baked into `/root/.pi/agent/AGENTS.md` (concatenated with every target repo's own `AGENTS.md`). Instructs `pi` on sibling-container networking (`host.docker.internal:<port>`) and socket safety guardrails.
- `auth-via-chrome.sh` — One-time macOS Chrome interactive SSO/MFA helper that populates `~/.m365-proxy-cache/msal-cache.json` (no stored password or TOTP seed required).
- `run.sh` — Launches `copilot-pi` on Docker or Podman with:
  - Your project mounted at its **exact macOS host path** (`-v "$PROJECT_DIR:$PROJECT_DIR" -w "$PROJECT_DIR"`), so relative bind mounts in target `docker-compose.yml` files resolve cleanly on the host engine.
  - Automatic Docker/Podman API socket detection & probing (handles Docker Desktop with or without admin, Podman Machine rootless/rootful with `--security-opt label=disable`, OrbStack, Colima, and Rancher Desktop; opt out with `--no-docker`).
  - Optional extra mirrored mounts (`-m/--mount` or `COPILOT_PI_EXTRA_MOUNTS`) for shared `.env` files, certs, or sibling directories.
  - `~/.m365-proxy-cache` mounted at `/root/.config/opencode-m365`, `M365_AVOID_THROTTLING=1`, `M365_DEBUG=1`, and `m365-proxy` started automatically on `127.0.0.1:4141`.

---

## Prerequisites (macOS, no local admin required)

- **Container engine** installed and running (`docker info` or `podman info` succeeds) — **Podman Desktop / Podman Machine**, **Docker Desktop**, **OrbStack**, **Colima**, or **Rancher Desktop**.
- **Google Chrome** installed at `/Applications/Google Chrome.app` or `~/Applications/Google Chrome.app` (or point `CHROMIUM_PATH` to your Chrome executable).
- **Node.js 22+** on the host (only needed for the one-time Chrome sign-in helper; no admin rights required — e.g. via `nvm`, `fnm`, user-space Homebrew, or extracting the official macOS Node tarball so `node` is in `PATH` or `~/.local/bin/node`).
- A **work or school (Entra ID) account** with Microsoft 365 Copilot Chat.

---

## Quick start (interactive setup)

Clone the repository and run the guided setup script—it checks prerequisites, builds the image, verifies all bundled tools, launches the one-time Chrome SSO sign-in, and runs the Compose + Playwright smoke test:

```bash
git clone https://github.com/slowickip/copilot-pi.git ~/copilot-pi
cd ~/copilot-pi
./setup.sh
```

> Tip: Pass `./setup.sh --yes` to accept default answers non-interactively (reuses an existing image and MSAL cache if present).

---

## Updating an existing installation

Already installed on your Mac? Run one command to pull the latest repo changes, upgrade `pi` to the latest `@earendil-works/pi-coding-agent` release (~5–10s cached rebuild), and re-verify your Docker/Podman socket—**without losing your `~/.m365-proxy-cache/msal-cache.json` login**:

```bash
cd ~/copilot-pi
./update.sh
```

Useful update flags:

```bash
./update.sh --proxy          # also pull the latest m365-copilot-proxy upstream
./update.sh --pi 1.9.0       # pin a specific pi version
./update.sh --full           # full --no-cache rebuild
```

> If you are upgrading from an older checkout that doesn't have `update.sh` yet, run `git pull && ./update.sh` once; after that, `./update.sh` handles `git pull` automatically.

---

## Uninstalling

To remove all `copilot-pi` containers, the `copilot-pi` image, `~/.m365-proxy-cache`, temp directories, and the cloned repository itself:

```bash
cd ~/copilot-pi
./uninstall.sh
```

Optional flags:

```bash
./uninstall.sh --keep-auth   # keep ~/.m365-proxy-cache (preserve Chrome SSO login)
./uninstall.sh --keep-repo   # keep ~/copilot-pi (removes image, containers, cache, .host-proxy)
./uninstall.sh --yes         # skip confirmation prompt
```

---

## Step-by-step manual setup

If you prefer to run or troubleshoot individual steps manually:

### 1. Clone this repository

```bash
git clone https://github.com/slowickip/copilot-pi.git ~/copilot-pi
cd ~/copilot-pi
```

### 2. Build the container image

Make sure Docker or Podman Machine is running (`open -a Docker` or `podman machine start`), then build (replace `docker` with `podman` if using Podman directly):

```bash
docker build -t copilot-pi .
```

**Verify the image, bundled CLIs, proxy endpoint, and `pi` config:**

```bash
docker run --rm copilot-pi bash -c '
  docker --version
  docker compose version
  jq --version
  curl --version | head -n 1
  playwright --version
  node -e "const { chromium } = require(\"playwright\"); console.log(\"Playwright Chromium:\", chromium.executablePath())"
  pi --version
  m365-proxy 4141 >/tmp/proxy.log 2>&1 &
  for i in $(seq 1 20); do curl -sf http://127.0.0.1:4141/health && break; sleep 0.25; done
  echo ""
  curl -sf http://127.0.0.1:4141/v1/models | jq -r ".data[].id"
  PI_OFFLINE=1 pi --list-models
'
```

### 3. Complete one-time Chrome SSO sign-in

```bash
./auth-via-chrome.sh
```

Complete SSO/MFA in the Chrome window that opens. On first run (and automatically after any image rebuild), the script extracts the built proxy core into `.host-proxy/` (gitignored), so no host `pnpm` install is needed.

**Verify the token cache was created:**

```bash
ls -la ~/.m365-proxy-cache/msal-cache.json
```

> **Corporate Conditional Access note:** If your organization requires a compliant device during sign-in, Chrome on macOS must be allowed by IT's Enterprise SSO policy, or you can provide a PKCS#12 device certificate in `~/.m365-proxy-cache/secrets.json` (`clientCertPath` / `clientCertPassword`). See the upstream [m365-copilot-proxy README](https://github.com/cramt/m365-copilot-proxy#if-sign-in-asks-for-a-client-certificate) for details.

### 4. Launch the container on your project

Pass any local repository path under `$HOME` (or omit it to mount your current directory):

```bash
~/copilot-pi/run.sh ~/Projects/your-repo
```

Optional flags:

```bash
# Mirror extra host files/directories (e.g. shared .env or certs) at identical paths
~/copilot-pi/run.sh -m ~/.shared/.env:ro -m ~/certs:ro ~/Projects/your-repo

# Same via environment variable (separate entries with ';' or newlines)
COPILOT_PI_EXTRA_MOUNTS="$HOME/.shared/.env:ro;$HOME/certs:ro" ~/copilot-pi/run.sh ~/Projects/your-repo

# Strictly isolated edit-only session without host Docker/Podman socket access
~/copilot-pi/run.sh --no-docker ~/Projects/your-repo

# Run a one-shot command inside the container and exit
~/copilot-pi/run.sh ~/Projects/your-repo -- docker compose ps
```

### 5. Smoke-test Docker Compose validation (sibling containers)

```bash
SMOKE_DIR="$(mktemp -d "$HOME/.copilot-pi-smoke.XXXXXX")"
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

./run.sh "$SMOKE_DIR" -- bash -euo pipefail -c '
  trap "docker compose down" EXIT
  docker compose up -d
  for i in $(seq 1 20); do
    curl -sf http://host.docker.internal:18080/ >/dev/null && break
    sleep 0.5
  done
  curl -sf http://host.docker.internal:18080/ | jq -e ".source == \"relative-bind-mount\""
  node -e "
    const { chromium } = require(\"playwright\");
    (async () => {
      const browser = await chromium.launch();
      const page = await browser.newPage();
      await page.goto(\"http://host.docker.internal:18080/\");
      const text = await page.textContent(\"body\");
      if (!text.includes(\"relative-bind-mount\")) throw new Error(\"Unexpected body: \" + text);
      console.log(\"Playwright verified:\", text.trim());
      await browser.close();
    })().catch((e) => { console.error(e); process.exit(1); });
  "
  docker compose down
  docker ps --filter "label=managed-by=copilot-pi" --format "copilot-pi still running: {{.Names}}"
'

rm -rf "$SMOKE_DIR"
```

### 6. Verify `pi` end-to-end

Inside an interactive `copilot-pi` shell (`~/copilot-pi/run.sh ~/Projects/your-repo`):

```bash
pi -p --tools bash,read,write "List the files in the current directory and create a test file ./pi-test.txt with the current date."
```

For normal interactive sessions inside the container:

```bash
pi
```

---

## Sibling Container Networking (Important)

Because `copilot-pi` uses the **Docker-out-of-Docker** pattern, target app containers run as **siblings** on your macOS Docker/Podman engine—not inside `copilot-pi`'s network namespace:

| Where you are | URL to reach a Compose service publishing port `3000` |
| :--- | :--- |
| **Inside `copilot-pi`** (`pi`, `curl`, Playwright) | `http://host.docker.internal:3000` (or `http://host.containers.internal:3000` on Podman) |
| **On your macOS host** (your browser) | `http://localhost:3000` |
| **Inside `copilot-pi`** (`m365-proxy`) | `http://127.0.0.1:4141` |

`pi-config/AGENTS.md` is baked into `/root/.pi/agent/AGENTS.md` so `pi` automatically knows this rule.

---

## Security & Lifecycle Guardrails

- **Host engine privilege:** Mounting the Docker/Podman API socket gives processes inside `copilot-pi` full control over your host container engine. Only run `copilot-pi` with the socket attached on trusted repositories, or pass `--no-docker` when you only need code editing.
- **Podman SELinux note:** When Podman is detected, `run.sh` passes `--security-opt label=disable` so the container can communicate over Podman Machine's Fedora CoreOS API socket without SELinux `permission denied` errors.
- **Scoped Compose operations:** `/root/.pi/agent/AGENTS.md` instructs `pi` to restrict Docker commands strictly to the active repo's `docker compose` stack, never run global destructive commands (`docker system prune`, `docker rm -f $(docker ps -aq)`), and tear down stacks cleanly (`docker compose down`) after validation.
- **Container isolation:** `run.sh` launches each session with `--name "copilot-pi-$$"` and `--label managed-by=copilot-pi` on the default network (outside any Compose project), so running `docker compose down` inside a repo cannot stop `copilot-pi`.

---

## Tips & troubleshooting

- **Podman vs Docker auto-detection:** Scripts auto-detect `docker` or `podman` (override with `COPILOT_PI_CLI=podman` or `COPILOT_PI_CLI=docker`). On first run (and after `./update.sh`), `run.sh` probes candidate socket paths (`Host.RemoteSocket.Path`, `/run/podman/podman.sock`, `/run/user/501/podman/podman.sock`, `~/.docker/run/docker.sock`, `/var/run/docker.sock`) and caches the verified working socket in `~/.m365-proxy-cache/docker-socket.cache`. Force a fresh probe anytime with `COPILOT_PI_REPROBE_DOCKER=1 ./run.sh` or set `COPILOT_PI_DOCKER_SOCKET=/path/to/socket`.
- **Model selection**: Press `Ctrl+P` or run `/model` inside `pi`.
  - Standard M365 Copilot Chat seats: `gpt-5.5-think-deeper` (default), `gpt-5.6-think-deeper`, `claude-sonnet-4.6`.
  - Paid/premium M365 Copilot seats: also unlocks `gpt-6.1-sol`, `claude-sonnet-5`, and `claude-opus-4.8`.
- **Lean toolsets**: In non-interactive runs (`pi -p`), keeping tools lean (`--tools bash,read,edit,write`) avoids M365's large-payload "Disengaged" filter.
- **Throttling protection**: `run.sh` sets `M365_AVOID_THROTTLING=1` and `M365_DEBUG=1` so the proxy paces long sessions automatically using `~/.m365-proxy-cache/debug.log`.
- **Re-authenticating**: If your refresh token expires (password change, session revocation, etc.), re-run `./auth-via-chrome.sh` on macOS once.
- **Mounts denied error**: Make sure your project and any `-m` paths live under `$HOME` (or another directory shared into your Docker/Podman VM).
- **Logs**: Inside the container check `/tmp/m365-proxy.log`; on the host check `~/.m365-proxy-cache/debug.log`.
