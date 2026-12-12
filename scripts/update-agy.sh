#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"

ENV_FILE=""

usage() {
    cat <<'EOF'
Usage: ./scripts/update-agy.sh [--env-file PATH]

Fast in-place update of the agy CLI inside the running agy-dev container,
followed by a container restart so `agy remote-control serve` runs the new binary.

Note: This updates the running container layer immediately (and survives reboots),
without rebuilding the whole image. Use ./scripts/update-image.sh --agy-only to
bake the new agy binary into the Docker image itself.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --env-file)
            ENV_FILE="${2:?--env-file requires a path}"
            shift 2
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

COMPOSE_CMD=(docker compose)
if [[ -n "${ENV_FILE}" ]]; then
    COMPOSE_CMD+=(--env-file "${ENV_FILE}")
fi

echo "==> Current agy version: $("${COMPOSE_CMD[@]}" exec -T agy-dev agy --version)"
echo "==> Running agy update inside agy-dev..."
"${COMPOSE_CMD[@]}" exec -T agy-dev agy update

echo "==> Restarting agy-dev to load updated agy remote-control daemon..."
"${COMPOSE_CMD[@]}" restart agy-dev

echo "==> Updated agy version: $("${COMPOSE_CMD[@]}" exec -T agy-dev agy --version)"
