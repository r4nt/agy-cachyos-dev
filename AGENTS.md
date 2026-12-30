# AGENTS.md — `agy-cachyos-dev`

Guidance for coding agents working on this Docker + Docker Compose repository (`~/src/agy`).

## Port-Exposing Strategy

1. **Keep [docker-compose.yml](docker-compose.yml) minimal.**
   - `agy-dev` stays on an isolated Docker bridge network.
   - Only universal dev ports (`5173` / `4173` for Vite) are permanently published, bound strictly to host `127.0.0.1`.
   - Do **not** add project-specific or sensitive dev ports (or `0.0.0.0` bindings) to `docker-compose.yml`.
2. **Expose ad-hoc and per-project ports dynamically with [scripts/forward-port.sh](scripts/forward-port.sh).**
   - Avoids recreating/restarting `agy-dev` (which interrupts `agy remote-control serve` and running dev servers).
   - Binds to host `127.0.0.1` by default; stops cleanly on `Ctrl+C` so no stale ports stay exposed.
   - Use `--loopback` when the server inside the container binds only `127.0.0.1` (tunnels via `docker exec` directly to container `127.0.0.1`).
   - Use `LOCAL:CONTAINER` remapping (e.g. `18080:8080`) if a host port is already taken.
   - Only pass `--lan` when LAN access is explicitly requested and safe (never for `dev_mode` / auth-bypass local servers).
   - Use `--list` to inspect active TCP listeners and the container's bridge IP.

## Persistence & Mounts

- `~/src` -> `/home/<user>/src` (bind mount, matching UID/GID).
- `~/.gemini` (`agy_gemini` volume) -> Antigravity auth, settings, conversations, brain, instance name. Keep the `agy` binary outside `~/.gemini` (`~/.local/bin/agy`) so image rebuilds always ship the new CLI.
- `~/.config` (`dev_config` volume) -> `gh`, `jj`, `git` (`GIT_CONFIG_GLOBAL=~/.config/git/config`).
- `~/.cache` (`dev_cache` volume) + `cargo_registry` / `cargo_git` -> Rust/Python/Node/Bun caches.
- `~/.cache/punktfunk-build` -> host bind mount for built Arch/CachyOS `.pkg.tar.zst` packages.
- `~/.cache/punktfunk-debug` -> **read-only** (`:ro`) host bind mount populated by [scripts/punktfunk-debug-sync.sh](scripts/punktfunk-debug-sync.sh). Never expose private keys, `0600` secrets, or live host UNIX sockets through this mount.
- `~/.cache/punktfunk-e2e` -> narrow host bind mount holding only the `0600` `runner.sock` Unix socket for the host-side air-gapped E2E test broker (never mount `/var/run/docker.sock` or make `agy-dev` privileged). Host setup lives in [punktfunk/e2e-setup.sh](punktfunk/e2e-setup.sh) and [punktfunk/broker.py](punktfunk/broker.py), which install runtime artifacts outside `~/src` under `~/.local/libexec/punktfunk-e2e/`.

## Inner-Agent Environment Rule

- [container-AGENTS.md](container-AGENTS.md) is baked into `/usr/local/share/agy/container-AGENTS.md` and synced by [entrypoint.sh](entrypoint.sh) to `~/.gemini/AGENTS.md` inside the container (only when absent or still bearing its managed header, leaving `~/.gemini/GEMINI.md` free for user-owned rules).
- Keep [container-AGENTS.md](container-AGENTS.md) concise and updated whenever container mounts, pre-forwarded ports, or helper scripts change.

## Public Repository Hygiene

- This repository is pushed to a public GitHub repo.
- Never commit `.env`, `.login-io/`, personal usernames, hostnames, LAN IPs, tokens, or secrets into tracked files. Use generic defaults (`dev`, `${HOME}`) in tracked files and keep machine-local values in gitignored `.env`.
- Maintain classic Docker builder compatibility in [Dockerfile](Dockerfile) (avoid BuildKit-only syntax like `COPY --chmod=...`).
