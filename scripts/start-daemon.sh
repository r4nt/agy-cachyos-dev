#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"

ENV_FILE=""
PROJECT_OVERRIDE=""
NAME_OVERRIDE=""
BUILD_FIRST=false
ENABLE_BOOT=false
FOLLOW_LOGS=false

usage() {
    cat <<'EOF'
Usage: ./scripts/start-daemon.sh [OPTIONS]

Start the agy-dev container in the background (detached) with restart policy
`unless-stopped`, so `agy remote-control serve` stays running and restarts
automatically after machine reboots.

Options:
  -p, --project DIR    Override PROJECT_DIR (subdirectory inside ~/src).
  -n, --name NAME      Override AGY_INSTANCE_NAME shown in Remote Control.
  --env-file PATH      Use a custom .env file (for multi-project stacks).
  --build              Build the image before starting the daemon.
  --enable-boot        Run `sudo systemctl enable --now docker` so Docker
                       (and this container) starts automatically on reboot.
  -f, --logs           Follow container logs after starting.
  -h, --help           Show this help message.

Examples:
  ./scripts/start-daemon.sh
  ./scripts/start-daemon.sh --project my-rust-app --name cachyos-rust
  ./scripts/start-daemon.sh --enable-boot --logs
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -p|--project)
            PROJECT_OVERRIDE="${2:?--project requires a directory name}"
            shift 2
            ;;
        -n|--name)
            NAME_OVERRIDE="${2:?--name requires a value}"
            shift 2
            ;;
        --env-file)
            ENV_FILE="${2:?--env-file requires a path}"
            shift 2
            ;;
        --build)
            BUILD_FIRST=true
            shift
            ;;
        --enable-boot)
            ENABLE_BOOT=true
            shift
            ;;
        -f|--logs)
            FOLLOW_LOGS=true
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

cd "${PROJECT_ROOT}"

if [[ "${ENABLE_BOOT}" == true ]]; then
    echo "==> Enabling Docker service to start automatically on boot..."
    sudo systemctl enable --now docker
fi

if [[ -n "${PROJECT_OVERRIDE}" ]]; then
    export PROJECT_DIR="${PROJECT_OVERRIDE}"
fi
if [[ -n "${NAME_OVERRIDE}" ]]; then
    export AGY_INSTANCE_NAME="${NAME_OVERRIDE}"
fi

COMPOSE_CMD=(docker compose)
if [[ -n "${ENV_FILE}" ]]; then
    COMPOSE_CMD+=(--env-file "${ENV_FILE}")
fi

# Ensure host package build dir exists with user ownership before Docker bind-mounts it
ACTIVE_ENV_FILE="${ENV_FILE:-${PROJECT_ROOT}/.env}"
PKG_BUILD_DIR="${HOST_PKG_BUILD_DIR:-}"
if [[ -z "${PKG_BUILD_DIR}" && -f "${ACTIVE_ENV_FILE}" ]]; then
    PKG_BUILD_DIR="$(sed -n 's/^HOST_PKG_BUILD_DIR=//p' "${ACTIVE_ENV_FILE}" | tail -n 1 | sed -e 's/^["'\'']//' -e 's/["'\'']$//')"
fi
PKG_BUILD_DIR="${PKG_BUILD_DIR:-${HOME}/.cache/punktfunk-build}"
PKG_BUILD_DIR="${PKG_BUILD_DIR/#\~/${HOME}}"
mkdir -p "${PKG_BUILD_DIR}"

UP_ARGS=(up -d)
if [[ "${BUILD_FIRST}" == true ]]; then
    UP_ARGS+=(--build)
fi
UP_ARGS+=(agy-dev)

echo "==> Starting agy-dev Remote Control daemon..."
"${COMPOSE_CMD[@]}" "${UP_ARGS[@]}"

sleep 2

echo "==> Container status:"
"${COMPOSE_CMD[@]}" ps agy-dev

echo "==> Recent logs:"
"${COMPOSE_CMD[@]}" logs --tail=15 agy-dev

if command -v systemctl >/dev/null 2>&1; then
    if ! systemctl is-enabled docker >/dev/null 2>&1; then
        echo ""
        echo "Note: docker.service is not currently enabled at boot."
        echo "      Run \`./scripts/start-daemon.sh --enable-boot\` or \`sudo systemctl enable docker\`"
        echo "      so agy-dev restarts automatically when the machine reboots."
    fi
fi

if [[ "${FOLLOW_LOGS}" == true ]]; then
    echo "==> Following logs (Ctrl+C to detach; daemon stays running)..."
    exec "${COMPOSE_CMD[@]}" logs -f agy-dev
fi
