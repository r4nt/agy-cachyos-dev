# CachyOS Rust & Python Dev Container for Antigravity Remote Control

Docker + Docker Compose environment based on **CachyOS (`cachyos/cachyos-v3`)** pre-equipped for **Rust** and **Python** development, running `agy remote-control serve` as an always-on service that automatically restarts after machine reboots.

## What's Included

- **Base OS**: `cachyos/cachyos-v3:latest` (configurable via `BASE_IMAGE` in `.env`)
- **Rust**: `rustup` (`stable` + `1.96.0`, `clippy`, `rustfmt`, `rust-analyzer`, `rust-src`), `clang` + `mold` linker, `sccache`, `cargo-nextest`, `pkgconf`, `openssl`, `cmake`, `ninja`, `nasm`
- **Native Linux GUI / Audio / Input**: `pipewire`, `libei`, `gtk4`, `libadwaita`, `sdl3`, `opus`, `wayland`, `libxkbcommon`, `libglvnd`
- **Python**: `python`, `pip`, `uv`, `ruff`, `pytest`
- **Web / Three.js / Vite**: `nodejs`, `npm`, `pnpm`, pinned `bun` (`1.5.0` baseline), headless `chromium` + `mesa` + `ttf-liberation` (with `shm_size: 1gb` for software WebGL testing/screenshots), `libwebp`, `oxipng`, `woff2`, plus Vite ports `5173` & `4173` bound to host `127.0.0.1`
- **Dev CLI tools**: `git`, `gh` (GitHub CLI), `jj` (Jujutsu), `ripgrep`, `fd`, `jq`, `just`, `tmux`, `neovim`, `openssh`, `bubblewrap`
- **Antigravity CLI**: `agy` installed via the official installer, running `agy remote-control serve` in the foreground with `restart: unless-stopped`
- **Persistence**:
  - Host `~/src` is bind-mounted to `/home/<user>/src` (same path + matching UID/GID)
  - `~/.gemini` is persisted in a named Docker volume (`agy_gemini`), preserving OAuth sign-in, `settings.json`, Remote Control instance name, conversations, and brain state across container rebuilds and host reboots
  - `~/.config` is persisted in a named Docker volume (`dev_config`), preserving `gh` auth, `jj` config, and `git` config (`GIT_CONFIG_GLOBAL=~/.config/git/config`) across rebuilds
  - Cargo registry/git caches and `~/.cache` (`uv`, `ruff`, `sccache`, `npm`, `pnpm`, `bun`) are persisted in named volumes
  - Host `${HOST_PKG_BUILD_DIR:-~/.cache/punktfunk-build}` is bind-mounted to `~/.cache/punktfunk-build` so built Arch/CachyOS `.pkg.tar.zst` packages are directly visible to host install/deploy scripts
  - Host `${HOST_PUNKTFUNK_DEBUG_DIR:-~/.cache/punktfunk-debug}` is bind-mounted **read-only** to `~/.cache/punktfunk-debug:ro` for host logs & world-readable config snapshots
  - Host `${HOST_PUNKTFUNK_E2E_DIR:-~/.cache/punktfunk-e2e}` is bind-mounted to `~/.cache/punktfunk-e2e` for the narrow host-side E2E runner Unix socket (`runner.sock`)

## Quick Start

### 1. Configure your working directory

Copy `.env.example` to `.env` and customize it:

```bash
cp .env.example .env
```

```dotenv
CONTAINER_USER=dev              # set to your host username (`id -un`) for identical paths
HOST_SRC_DIR=~/src              # host source folder to mount into /home/<user>/src
PROJECT_DIR=my-project          # subdirectory inside ~/src (or leave empty for ~/src)
AGY_INSTANCE_NAME=cachyos-dev   # name shown at antigravity.google
```

> **Why `PROJECT_DIR` matters**: `agy` associates conversations with their absolute working directory path. Keeping `HOST_SRC_DIR` mounted at `/home/<user>/src` and setting `PROJECT_DIR` pins the container to a stable directory path so conversations stick across restarts.

### 2. Build the image

```bash
docker compose build
```

### 3. Sign in to Antigravity (one-time)

Run the login helper script (uses `agy-login` with host networking so your host browser can complete the local OAuth callback):

```bash
# Standard interactive login
./scripts/login.sh

# Or filesystem mode (writes the login URL to .login-io/url.txt and watches
# .login-io/confirm.txt for a pasted callback URL or auth code — ideal for
# nested tmux or SSH sessions)
./scripts/login.sh --file
```

Follow the Google sign-in prompt, then exit with `/exit`. Credentials are saved to the persistent `agy_gemini` volume.

### 4. Start the always-on Remote Control daemon

```bash
./scripts/start-daemon.sh --enable-boot
```

This starts `agy-dev` detached (`restart: unless-stopped`), enables `docker.service` on boot, and prints container status + recent logs. Pass `--project <subdir>` / `--name <instance>` to override `.env`, or `-f` to follow logs.

Your container will now appear as **`cachyos-dev`** (or your configured `AGY_INSTANCE_NAME`) in [antigravity.google](https://antigravity.google).

## Switching Directories or Running Multiple Projects

- **Switch directory for this container**: update `PROJECT_DIR` in `.env` and run `docker compose up -d`.
- **Run multiple isolated project containers in parallel**: create a second env file (e.g. `.env.rust-app`) with a distinct `COMPOSE_PROJECT_NAME`, `PROJECT_DIR`, and `AGY_INSTANCE_NAME`, then run:

  ```bash
  docker compose --env-file .env.rust-app up -d
  ```

## Everyday Commands

```bash
# Open an interactive shell in the configured working directory
docker compose exec agy-dev bash

# Run an interactive agy TUI inside the running container
docker compose exec agy-dev agy

# View Remote Control daemon logs
docker compose logs -f agy-dev

# Stop the service (will stay stopped across reboots until started again)
docker compose stop

# Dynamically forward any TCP port from the running container (no restart needed)
./scripts/forward-port.sh 8000              # 127.0.0.1:8000 -> container:8000
./scripts/forward-port.sh --lan 5173        # <host-lan-ip>:5173 -> container:5173
./scripts/forward-port.sh 3000 9000:8080    # multiple / remapped ports
./scripts/forward-port.sh --loopback 8000   # for servers bound only to 127.0.0.1
./scripts/forward-port.sh --list            # show listening TCP ports + container IP

# Mirror host punktfunk logs & world-readable configs into ~/.cache/punktfunk-debug (read-only in container)
./scripts/punktfunk-debug-sync.sh                   # one-shot snapshot
./scripts/punktfunk-debug-sync.sh --install-service # always-on systemd user service

# Set up the host-side air-gapped rootless-Podman E2E runner broker (see punktfunk/README.md)
./punktfunk/e2e-setup.sh                            # build pf-e2e-rig, install broker & socket
./punktfunk/e2e-setup.sh --status                   # inspect broker image & socket status
```

## Updating the Image (and State Persistence)

Your Antigravity sign-in, `settings.json`, conversations, brain state, and Remote Control instance name live in the Docker named volume `agy_gemini` (`/home/<user>/.gemini`). **Rebuilding the image or recreating the container preserves all login and conversation data** (only `docker compose down -v` would delete volumes).

Use the scripts in `scripts/`:

```bash
# Full update: pull latest CachyOS base image, update pacman + Python + Rust + agy, restart & prune
./scripts/update-image.sh

# Keep CachyOS system packages cached; rebuild Rust + agy layers into the image
./scripts/update-image.sh --toolchains

# Keep CachyOS + Rust cached; rebuild only the agy CLI layer into the image
./scripts/update-image.sh --agy-only

# Fast in-place agy CLI update inside the running container + restart (no image rebuild)
./scripts/update-agy.sh
```

Both scripts accept `--env-file <path>` if you run multiple project stacks.

## Optional: GitHub CLI (`gh`) & Jujutsu (`jj`) Setup

Sign into GitHub from inside the container (uses GitHub's device-code flow, works cleanly over SSH / nested `tmux`, and persists in the `dev_config` volume):

```bash
./scripts/gh-login.sh --name "Your Name" --email "you@example.com"
```

This authenticates `gh`, runs `gh auth setup-git` for HTTPS push/pull, and saves your `git` + `jj` author identity to `~/.config` (`dev_config` volume).

Alternatively, uncomment the read-only `~/.gitconfig` and `~/.ssh` mounts in `docker-compose.yml` if you prefer to reuse your host Git identity and SSH keys.

## Developing Three.js + TypeScript + Vite 3D Games (GitHub Pages)

- **Playtesting in your host browser**: Start Vite with `--host 0.0.0.0` (e.g. `pnpm dev -- --host 0.0.0.0`). Ports `5173` (dev) and `4173` (preview) are forwarded to `127.0.0.1` on the host.
- **Headless WebGL testing/screenshots**: System `chromium` + `mesa` are pre-installed (`CHROME_BIN=/usr/bin/chromium`, `shm_size: 1gb`), so Playwright/Puppeteer or Chromium (`--headless=new --no-sandbox --use-gl=angle --use-angle=swiftshader --enable-webgl`) can render and verify Three.js scenes inside the container.
- **Asset optimization**: `unzip` (Kenney `.zip` CC0 3D kits), `oxipng`, `cwebp` (`libwebp`), and `woff2_compress` (`woff2`) are pre-installed for compact GitHub Pages bundles.
- **GitHub Pages tip**: Set `base: '/<repo-name>/'` in `vite.config.ts` and deploy `dist/` via GitHub Actions (`actions/deploy-pages`) with self-hosted public fonts (e.g. `@fontsource/*` or local `.woff2` files in `public/fonts/`).
