# Punktfunk Host-Side E2E Broker Setup

This directory contains the host-side installer for the narrow, air-gapped
Punktfunk E2E test broker used by agents running inside `agy-dev`.

## Security Model

- `agy-dev` **never** gets `/var/run/docker.sock`, Podman socket access, or extra capabilities.
- At runtime, [broker.py](broker.py) and the built `pf-e2e-rig` `Dockerfile` live strictly **outside** `~/src` (installed under `~/.local/libexec/punktfunk-e2e/` and `~/.config/systemd/user/`), so the container cannot modify the running broker.
- `agy-dev` only sees the `0600` Unix socket `~/.cache/punktfunk-e2e/runner.sock` (`MaxConnections=1`), which accepts a strict JSON allowlist (`profile` in `debug|release`, known scenario names only).
- Each E2E run executes in an ephemeral, **air-gapped (`--network none`)** rootless Podman container with `--cap-drop=ALL --cap-add=NET_ADMIN --cap-add=SYS_ADMIN --cap-add=NET_RAW --security-opt no-new-privileges:true --security-opt systempaths=unconfined`, read-only repo/binary mounts, and write access limited to a single fresh `target-e2e/<run-id>` directory (owned by host UID 1000 under rootless Podman).

## Prerequisites (Host)

Install rootless Podman (strongly preferred over rootful Docker):

```bash
sudo pacman -S --needed podman
grep "^$(whoami):" /etc/subuid /etc/subgid
```

Ensure you have compiled `punktfunk-host` (in `~/.cache/punktfunk-build/build/punktfunk/src/target/release/` or `~/src/punktfunk-agy/target/debug/`) and `client-web-agy` (`server/target/release/punktfunk-client-web-server` + `apps/web/dist/index.html`).

## Setup & Daily Commands

Run from `~/src/agy` on the **host**:

```bash
# 1. Build pf-e2e-rig, install ~/.local/libexec/punktfunk-e2e/broker.py, and enable the systemd user socket
./punktfunk/e2e-setup.sh

# 2. Smoke-test from the host using the same trigger script agy-dev uses
~/src/punktfunk-agy/scripts/fork/e2e-rig/trigger.sh --profile=release 01-thin-link

# 3. Ensure agy-dev is running with ~/.cache/punktfunk-e2e mounted
./scripts/start-daemon.sh
```

Other modes:

```bash
./punktfunk/e2e-setup.sh --status         # inspect engine, image, socket, and permissions
./punktfunk/e2e-setup.sh --rebuild-image  # refresh Dockerfile from punktfunk repo & rebuild pf-e2e-rig
./punktfunk/e2e-setup.sh --uninstall      # stop/remove systemd units and ~/.local/libexec/punktfunk-e2e
```

## Related Host Helper

- [../scripts/punktfunk-debug-sync.sh](../scripts/punktfunk-debug-sync.sh) mirrors host `punktfunk` journald logs (including `seat-session` / `punktfunk-host` in `session-*.scope`), service status, package info, and strictly non-secret configs into `~/.cache/punktfunk-debug` (mounted `:ro` in `agy-dev`).
