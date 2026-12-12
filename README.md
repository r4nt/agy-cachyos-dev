# CachyOS Rust & Python Dev Container for Antigravity Remote Control

Docker + Docker Compose environment based on **CachyOS (`cachyos/cachyos-v3`)** pre-equipped for **Rust** and **Python** development, running `agy remote-control serve` as an always-on service that automatically restarts after machine reboots.

## What's Included

- **Base OS**: `cachyos/cachyos-v3:latest` (configurable via `BASE_IMAGE` in `.env`)
- **Rust**: `rustup` (`stable`, `clippy`, `rustfmt`, `rust-analyzer`, `rust-src`), `clang` + `mold` linker, `sccache`, `cargo-nextest`, `pkgconf`, `openssl`, `cmake`, `ninja`
- **Python**: `python`, `pip`, `uv`, `ruff`, `pytest`
- **Dev CLI tools**: `git`, `ripgrep`, `fd`, `jq`, `just`, `tmux`, `neovim`, `openssh`, `bubblewrap`
- **Antigravity CLI**: `agy` installed via the official installer, running `agy remote-control serve` in the foreground with `restart: unless-stopped`
- **Persistence**:
  - Host `~/src` is bind-mounted to `/home/<user>/src` (same path + matching UID/GID)
  - `~/.gemini` is persisted in a named Docker volume (`agy_gemini`), preserving OAuth sign-in, `settings.json`, Remote Control instance name, conversations, and brain state across container rebuilds and host reboots
  - Cargo registry/git caches and `~/.cache` (`uv`, `ruff`, `sccache`) are persisted in named volumes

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

## Optional: Git & SSH inside the Container

Uncomment the read-only `~/.gitconfig` and `~/.ssh` mounts in `docker-compose.yml` if you want `git` inside the container to reuse your host Git identity and SSH keys.
