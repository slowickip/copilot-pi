# copilot-pi Container Environment

You are running inside the `copilot-pi` Docker container on macOS. The target project is mounted at its **exact macOS host path** (`$PWD`), and the host Docker socket may be attached (Docker-out-of-Docker).

## Sibling Container Networking
- Containers started with `docker compose` run as **siblings** on the macOS Docker/Podman engine, not inside this container's network namespace.
- Reach published app ports via `http://host.docker.internal:<port>` (or `http://host.containers.internal:<port>` on Podman if needed) — **never** `http://localhost:<port>` or `http://127.0.0.1:<port>`.
- `http://127.0.0.1:4141` is reserved for the local `m365-proxy` running inside this container.
- When giving URLs for the user to open on macOS, give `http://localhost:<port>`; when running checks yourself inside this container, use `http://host.docker.internal:<port>`.

## Validation Tools Available
- `docker` and `docker compose` (host daemon client)
- `curl`, `jq`
- Playwright (`playwright` CLI and `require('playwright')` via `NODE_PATH`, backed by pre-installed browsers in `/ms-playwright`)

## Docker Safety Guardrails
- Mounting `/var/run/docker.sock` grants host-wide Docker daemon control. Restrict **all** Docker operations strictly to the current project's Compose stack (`docker compose ...` run from the project directory).
- **Never** run global or cross-project destructive commands (`docker system prune`, `docker container prune`, `docker volume prune`, `docker rm -f $(docker ps -aq)`).
- **Never** stop, kill, restart, or modify unrelated containers — especially `copilot-pi-*` (this container).
- After validating a stack, tear it down cleanly with `docker compose down` (omit `-v` unless explicitly requested or cleaning up disposable test volumes) unless the user asks to leave it running.
