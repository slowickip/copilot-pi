# copilot-pi

Zero-admin macOS setup for using your **Microsoft 365 Copilot** seat as the LLM backend for [**pi**](https://www.npmjs.com/package/@earendil-works/pi-coding-agent) (`@earendil-works/pi-coding-agent` v1.9+), powered by [**m365-copilot-proxy**](https://github.com/cramt/m365-copilot-proxy).

### How it works (no local admin privileges, no duplicated toolchains)

1. A lightweight **`node:24-slim` container** (works with **Podman** or **Docker**) builds `m365-copilot-proxy` and `@earendil-works/pi-coding-agent`, then runs `m365-proxy` in the background bound **only** to macOS loopback (`http://127.0.0.1:4141`).
2. `pi` is extracted from that container image into a local gitignored folder (`.host-pi/`) and runs **natively on macOS** using your user-space Node.js—**zero `sudo`, zero `/usr/local` writes, zero host `npm install`**.
3. Because `pi` runs directly in your macOS shell, it automatically uses **everything already installed on your Mac**: `./gradlew`, your JDK/SDKMAN, `~/.gradle`, corporate CA certs & Keychain, Maven/Nexus, Python/Go/Node, `podman compose` / `docker compose`, `git`/`ssh`, and plain `http://localhost:<port>`.

---

## What's included

- `setup.sh` — Interactive macOS setup wizard (preflight checks, lean image build, `.host-pi/` extraction, `m365-proxy` startup & health check, and Chrome SSO sign-in).
- `run.sh` — Ensures the background `copilot-pi-proxy` container is healthy on `http://127.0.0.1:4141`, keeps `.host-pi/` synced with the image, and launches native macOS `pi` in your project directory.
- `update.sh` — One-command updater (`git pull`, fast `pi` upgrade without redoing slow layers, re-extracts `.host-pi/`, restarts `copilot-pi-proxy`; preserves `~/.m365-proxy-cache/msal-cache.json` and `pi` sessions).
- `uninstall.sh` — Cleanly removes `copilot-pi` containers, image, `~/.m365-proxy-cache`, `.host-proxy/`, `.host-pi/`, and the cloned repo directory (`--keep-auth` / `--keep-repo` supported).
- `auth-via-chrome.sh` — One-time macOS Chrome interactive SSO/MFA helper that populates `~/.m365-proxy-cache/msal-cache.json` (no stored password or TOTP seed required).
- `Dockerfile` — Lightweight `node:24-slim` image building `m365-copilot-proxy` + `@earendil-works/pi-coding-agent` (no browser downloads or Docker CLI bloat).
- `pi-config/models.json` & `pi-config/settings.json` — Configures `pi` for `http://127.0.0.1:4141/v1` with `gpt-5.6-think-deeper` as the default model.

---

## Prerequisites (macOS, no local admin required)

- **Container engine** running (`podman info` or `docker info` succeeds) — **Podman Desktop / Podman Machine**, **Docker Desktop**, **OrbStack**, or **Colima**.
- **Node.js `>= 22.19.0`** on macOS (no admin rights needed — e.g. via `nvm`, `fnm`, user-space Homebrew, or extracting the official macOS Node tarball so `node` is in `PATH` or `~/.local/bin/node`).
- **Google Chrome** at `/Applications/Google Chrome.app` or `~/Applications/Google Chrome.app` (or set `CHROMIUM_PATH`).
- A **work or school (Entra ID) account** with Microsoft 365 Copilot Chat.

---

## Quick start (interactive setup)

```bash
git clone https://github.com/slowickip/copilot-pi.git ~/copilot-pi
cd ~/copilot-pi
./setup.sh
```

> Tip: Pass `./setup.sh --yes` to accept defaults non-interactively (reuses an existing image and MSAL cache if present).

---

## Daily usage

Launch interactive `pi` in any project directory (automatically starts or reuses the background `copilot-pi-proxy` container on `127.0.0.1:4141`):

```bash
~/copilot-pi/run.sh ~/Projects/your-java-app
```

Or add an alias to `~/.zshrc`:

```bash
alias copilot-pi="$HOME/copilot-pi/run.sh"
```

Then from inside any repo:

```bash
copilot-pi                                             # interactive pi in current dir
copilot-pi -- -p --tools bash,read "Run ./gradlew test" # one-shot non-interactive prompt
copilot-pi -- --list-models                            # list configured models
copilot-pi --proxy-logs                                # inspect m365-proxy logs
copilot-pi --stop-proxy                                # stop background m365-proxy container
```

Because `pi` runs directly on macOS:
- `./gradlew`, Java, Python, Go, `podman compose`, `docker compose`, `curl`, and Playwright all use your native Mac environment.
- Services you spin up with Compose are reachable at standard `http://localhost:<port>`.

---

## Updating

Pull the latest repo changes, upgrade `pi` to the latest `@earendil-works/pi-coding-agent` release (~10s cached rebuild), re-extract `.host-pi/`, and restart `copilot-pi-proxy`—**without losing your Chrome SSO login or `pi` session history**:

```bash
cd ~/copilot-pi
./update.sh
```

Useful update options:

```bash
./update.sh --proxy          # also pull latest m365-copilot-proxy upstream
./update.sh --pi 1.9.0       # pin a specific pi version
./update.sh --full           # full --no-cache rebuild
```

---

## Uninstalling

Remove all `copilot-pi` containers, image, `~/.m365-proxy-cache`, `.host-proxy/`, `.host-pi/`, and the cloned repository directory:

```bash
cd ~/copilot-pi
./uninstall.sh
```

Optional flags:

```bash
./uninstall.sh --keep-auth   # preserve ~/.m365-proxy-cache (Chrome SSO login & pi sessions)
./uninstall.sh --keep-repo   # keep ~/copilot-pi (removes image, containers, cache, .host-*)
./uninstall.sh --yes         # skip confirmation prompt
```

---

## Manual step-by-step reference

1. **Build image:**
   ```bash
   cd ~/copilot-pi
   docker build -t copilot-pi .   # or: podman build -t copilot-pi .
   ```
2. **One-time Chrome SSO sign-in:**
   ```bash
   ./auth-via-chrome.sh
   ls -la ~/.m365-proxy-cache/msal-cache.json
   ```
   > **Corporate Conditional Access note:** If your organization requires a compliant device during sign-in, Chrome on macOS must be allowed by IT's Enterprise SSO policy, or you can provide a PKCS#12 device certificate in `~/.m365-proxy-cache/secrets.json` (`clientCertPath` / `clientCertPassword`). See the upstream [m365-copilot-proxy README](https://github.com/cramt/m365-copilot-proxy#if-sign-in-asks-for-a-client-certificate).
3. **Launch `pi` on a repo:**
   ```bash
   ./run.sh ~/Projects/your-repo
   ```

---

## Tips & troubleshooting

- **Podman vs Docker:** Scripts auto-detect `podman` or `docker` (override with `COPILOT_PI_CLI=podman` or `COPILOT_PI_CLI=docker`) and automatically pass `--security-opt label=disable` on Podman so the proxy container can read/write `~/.m365-proxy-cache`.
- **Model selection:** Press `Ctrl+P` or run `/model` inside `pi`.
  - Standard M365 Copilot Chat seats: `gpt-5.6-think-deeper` (default), `claude-sonnet-4.6`, `gpt-5.5-think-deeper`.
  - Paid/premium M365 Copilot seats: also unlocks `gpt-6.1-sol`, `claude-sonnet-5`, and `claude-opus-4.8`.
- **Cloud `/mnt/data` sandbox avoidance:** `copilot-pi-proxy` sets `M365_NO_CODE_INTERPRETER=1` and `M365_FRAMING_VARIANT=relay_batch` by default so models execute via `pi`'s local macOS tools instead of Microsoft's remote `/mnt/data` Code Interpreter sandbox (especially important on tenants where custom Copilot Studio agents are disabled). If a model still mentions `/mnt/data`, start a fresh `pi` session or switch to `claude-sonnet-4.6` via `/model`.
- **Lean toolsets:** In non-interactive runs (`-- -p`), keeping tools lean (`--tools bash,read,edit,write`) avoids M365's large-payload "Disengaged" filter.
- **Throttling protection:** `copilot-pi-proxy` runs with `M365_AVOID_THROTTLING=1` and `M365_DEBUG=1` so it paces long sessions automatically using `~/.m365-proxy-cache/debug.log`.
- **Re-authenticating:** If your refresh token expires, re-run `./auth-via-chrome.sh` on macOS once.
- **Custom proxy port:** Set `M365_PROXY_PORT=4242` if port `4141` is already in use.
- **Logs:** Run `./run.sh --proxy-logs` or inspect `~/.m365-proxy-cache/debug.log`.
