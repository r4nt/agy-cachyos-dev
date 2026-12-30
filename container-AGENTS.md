<!-- managed-by: agy-cachyos-dev -->
# Dev Container Environment (`cachyos-dev`)

You are running inside a persistent CachyOS Linux Docker container (`agy-dev`, bridge network) launched from `~/src/agy` on the host.

## Exposing Local Dev Servers to the Host

- **Pre-forwarded ports (host `127.0.0.1` only):** `5173` (Vite dev) and `4173` (Vite preview). Bind Vite with `--host 0.0.0.0` to use them.
- **All other TCP ports:** Do **not** ask the user to edit `docker-compose.yml`, recreate the container, or paste raw `socat`/`docker exec` commands. Point them to the host helper script in `~/src/agy/scripts/forward-port.sh`:
  - Server bound to `127.0.0.1` inside the container (default for sensitive/local-only dev servers):
    `~/src/agy/scripts/forward-port.sh --loopback <PORT>` (supports multiple ports and `LOCAL:CONTAINER` remapping, e.g. `18080:8080`, if a host port is busy).
  - Server bound to `0.0.0.0` inside the container:
    `~/src/agy/scripts/forward-port.sh <PORT>` (binds host `127.0.0.1` by default).
  - LAN exposure (only when safe and requested — never for auth-bypass/dev-mode services):
    `~/src/agy/scripts/forward-port.sh --lan <PORT>`.
  - Inspect listeners: `~/src/agy/scripts/forward-port.sh --list`.

## Host Bind Mounts & Persistence

- **`~/src`**: Bind-mounted directly from host `~/src` at the same path and UID/GID.
- **`~/.cache/punktfunk-build`**: Bind-mounted to host `~/.cache/punktfunk-build`; Arch/CachyOS `.pkg.tar.zst` builds placed here are immediately visible to host install/deploy scripts.
- **`~/.cache/punktfunk-debug`**: **Read-only** (`:ro`) mirror of host `punktfunk` logs (`host/journal.log`, including `seat-session` / `punktfunk-host` in `session-*.scope`), `host/status.txt`, `host/systemd-units.txt`, `host/packages.txt`, and allowlisted non-secret configs (`host/configs/`), updated continuously on the host.
- **`~/.cache/punktfunk-e2e`**: Bind-mounted socket directory (`runner.sock`) for triggering the host-side air-gapped rootless-Podman E2E test broker via `scripts/fork/e2e-rig/trigger.sh`.
- **`~/.gemini`**, **`~/.config`** (`gh`, `jj`, `git`), and **`~/.cache`** (`uv`, `ruff`, `sccache`, `npm`, `pnpm`, `bun`) persist across container rebuilds and restarts.
- **Headless WebGL / browser testing:** System Chromium (`CHROME_BIN=/usr/bin/chromium`) + Mesa are pre-installed with `shm_size: 1gb`.
