# copilot-pi

Single-container Docker setup bundling **Node.js 24**, **Playwright**, [**m365-copilot-proxy**](https://github.com/cramt/m365-copilot-proxy), and [**pi**](https://www.npmjs.com/package/@mariozechner/pi-coding-agent) so you can use your Microsoft 365 Copilot seat as an LLM backend for `pi` inside a clean container—with host repo mounting and a persistent MSAL token cache.

## What's included

- `Dockerfile` — Builds the `copilot-pi` image from `mcr.microsoft.com/playwright:v1.58.2-noble` (Node 24 + matching Chromium), builds `m365-copilot-proxy` via `pnpm`, installs `@mariozechner/pi-coding-agent`, and bakes in `pi`'s M365 provider configuration.
- `pi-config/models.json` & `pi-config/settings.json` — Pre-configures `pi` to talk to the local proxy at `http://127.0.0.1:4141/v1` with `gpt-5.5-think-deeper` as the default model.
- `auth-via-chrome.sh` — One-time macOS Chrome interactive SSO/MFA helper that populates `~/.m365-proxy-cache/msal-cache.json` (no stored password or TOTP seed required).
- `run.sh` — Launches `copilot-pi` with your project directory mounted at `/workspace`, `~/.m365-proxy-cache` mounted at `/root/.config/opencode-m365`, and `m365-proxy` started automatically on `127.0.0.1:4141`.

---

## Prerequisites (macOS)

- **Docker Desktop** installed and running (`docker info` succeeds)
- **Google Chrome** installed at `/Applications/Google Chrome.app`
- **Node.js 22+** on the host (only needed for the one-time Chrome sign-in helper; no admin rights required—e.g. via `nvm`, `fnm`, Homebrew, or `~/.local/bin/node`)
- A **work or school (Entra ID) account** with Microsoft 365 Copilot Chat

---

## Step-by-step setup

### 1. Clone this repository

```bash
git clone <repo-url> ~/copilot-pi
cd ~/copilot-pi
```

### 2. Build the Docker image

Make sure Docker Desktop is running (`open -a Docker`), then build:

```bash
docker build -t copilot-pi .
```

**Verify the image, proxy endpoint, and `pi` model configuration:**

```bash
docker run --rm copilot-pi bash -c '
  m365-proxy 4141 >/tmp/proxy.log 2>&1 &
  for i in $(seq 1 20); do curl -sf http://127.0.0.1:4141/health && break; sleep 0.25; done
  echo ""
  curl -s http://127.0.0.1:4141/v1/models | head -c 300
  echo ""
  PI_OFFLINE=1 pi --list-models
'
```

You should see `{"status":"ok"}`, a JSON model list, and the configured `m365` models.

### 3. Complete one-time Chrome SSO sign-in

A Linux container on macOS cannot access your existing macOS Chrome session or display a GUI window. Run the host helper once to sign in through Google Chrome and cache the MSAL refresh token in `~/.m365-proxy-cache/msal-cache.json`:

```bash
./auth-via-chrome.sh
```

Complete SSO/MFA in the Chrome window that opens. On first run, the script automatically extracts the built proxy core from the `copilot-pi` Docker image into `.host-proxy/` (gitignored), so you do not need to install `pnpm` or dependencies on the host.

**Verify the token cache was created:**

```bash
ls -la ~/.m365-proxy-cache/msal-cache.json
```

From this point on, the Docker container mounts `~/.m365-proxy-cache` at `/root/.config/opencode-m365` and refreshes tokens silently—no browser window or stored password is needed inside Docker.

> **Corporate Conditional Access note:** If your organization requires a compliant device during sign-in, Chrome on macOS must be allowed by IT's Enterprise SSO policy, or you can provide a PKCS#12 device certificate in `~/.m365-proxy-cache/secrets.json` (`clientCertPath` / `clientCertPassword`). See the upstream [m365-copilot-proxy README](https://github.com/cramt/m365-copilot-proxy#if-sign-in-asks-for-a-client-certificate) for details.

### 4. Launch the container on your project

Pass any local repository path under `$HOME` (or omit the argument to mount your current directory):

```bash
~/copilot-pi/run.sh ~/Projects/your-repo
```

The container automatically starts `m365-proxy` in the background on `http://127.0.0.1:4141` and drops you into an interactive shell at `/workspace`.

### 5. Verify `pi` end-to-end

Inside the container shell, run a quick one-shot prompt that executes a tool call in `/workspace`:

```bash
pi -p --tools bash,read,write "List the files in /workspace and create a test file /workspace/pi-test.txt with the current date."
```

On the first live request, the proxy silently authenticates from `msal-cache.json`, creates a Copilot Studio tool agent, and caches its ID in `~/.m365-proxy-cache/agent-id.json`. Confirm `pi-test.txt` appears immediately in your host repo, then remove it.

For normal interactive sessions inside the container:

```bash
pi
```

---

## Tips & troubleshooting

- **Model selection**: Press `Ctrl+P` or run `/model` inside `pi`.
  - Standard M365 Copilot Chat seats: `gpt-5.5-think-deeper` (default), `gpt-5.6-think-deeper`, `claude-sonnet-4.6`.
  - Paid/premium M365 Copilot seats: also unlocks `gpt-6.1-sol`, `claude-sonnet-5`, and `claude-opus-4.8`.
- **Lean toolsets**: In non-interactive runs (`pi -p`), keeping tools lean (`--tools bash,read,edit,write`) avoids M365's large-payload "Disengaged" filter.
- **Throttling protection**: `run.sh` sets `M365_AVOID_THROTTLING=1` and `M365_DEBUG=1` so the proxy paces long sessions automatically using `~/.m365-proxy-cache/debug.log`.
- **Re-authenticating**: If your refresh token expires (password change, session revocation, etc.), re-run `./auth-via-chrome.sh` on macOS once.
- **Docker "mounts denied" error**: Make sure you pass an existing directory under `$HOME` (e.g., `~/Projects/...`, not `/Projects`).
- **Updating `m365-copilot-proxy` or `pi`**:
  ```bash
  cd ~/copilot-pi
  docker build --no-cache -t copilot-pi .
  rm -rf .host-proxy   # forces auth-via-chrome.sh to re-extract the updated proxy if needed
  ```
- **Logs**: Inside the container check `/tmp/m365-proxy.log`; on the host check `~/.m365-proxy-cache/debug.log`.
