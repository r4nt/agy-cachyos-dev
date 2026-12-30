#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"

MODE="full"
ENV_FILE=""
PRUNE_IMAGES=true

usage() {
    cat <<'EOF'
Usage: ./scripts/update-image.sh [OPTIONS]

Rebuild the CachyOS dev Docker image and recreate the agy-dev container.
Your login, conversations, settings (~/.gemini), and Cargo/uv caches live in
Docker named volumes and are preserved across rebuilds.

Modes (pick one, default: --full):
  --full         Pull latest CachyOS base image and rebuild everything from scratch
                 (CachyOS packages, Python, uv, ruff, Rust, and agy).
  --toolchains   Keep CachyOS system packages cached; rebuild Rust + agy layers.
  --agy-only     Keep CachyOS + Rust layers cached; rebuild only the agy CLI layer.
  --cached       Standard cached rebuild (useful after editing entrypoint.sh).

Options:
  --env-file PATH  Use a custom .env file (for multi-project setups).
  --no-prune       Skip pruning dangling (untagged) old images after rebuild.
  -h, --help       Show this help message.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --full)
            MODE="full"
            shift
            ;;
        --toolchains)
            MODE="toolchains"
            shift
            ;;
        --agy-only)
            MODE="agy-only"
            shift
            ;;
        --cached)
            MODE="cached"
            shift
            ;;
        --env-file)
            ENV_FILE="${2:?--env-file requires a path}"
            shift 2
            ;;
        --no-prune)
            PRUNE_IMAGES=false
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

COMPOSE_CMD=(docker compose)
if [[ -n "${ENV_FILE}" ]]; then
    COMPOSE_CMD+=(--env-file "${ENV_FILE}")
fi

STAMP="$(date +%s)"

echo "==> Updating cachyos-agy-dev image (mode: ${MODE})..."
case "${MODE}" in
    full)
        "${COMPOSE_CMD[@]}" build --pull --no-cache agy-dev
        ;;
    toolchains)
        TOOLCHAIN_CACHE_BUST="${STAMP}" "${COMPOSE_CMD[@]}" build agy-dev
        ;;
    agy-only)
        AGY_CACHE_BUST="${STAMP}" "${COMPOSE_CMD[@]}" build agy-dev
        ;;
    cached)
        "${COMPOSE_CMD[@]}" build agy-dev
        ;;
esac

# Ensure host bind-mount cache dirs exist with user ownership before Docker mounts them
ACTIVE_ENV_FILE="${ENV_FILE:-${PROJECT_ROOT}/.env}"
resolve_host_dir() {
    local var_name="$1"
    local default_val="$2"
    local val="${!var_name:-}"
    if [[ -z "${val}" && -f "${ACTIVE_ENV_FILE}" ]]; then
        val="$(sed -n "s/^${var_name}=//p" "${ACTIVE_ENV_FILE}" | tail -n 1 | sed -e 's/^["'\'']//' -e 's/["'\'']$//')"
    fi
    val="${val:-${default_val}}"
    printf '%s\n' "${val/#\~/${HOME}}"
}
mkdir -p "$(resolve_host_dir HOST_PKG_BUILD_DIR "${HOME}/.cache/punktfunk-build")"
mkdir -p "$(resolve_host_dir HOST_PUNKTFUNK_DEBUG_DIR "${HOME}/.cache/punktfunk-debug")"
mkdir -p "$(resolve_host_dir HOST_PUNKTFUNK_E2E_DIR "${HOME}/.cache/punktfunk-e2e")"

echo "==> Recreating agy-dev container (persisted ~/.gemini and cache volumes remain intact)..."
"${COMPOSE_CMD[@]}" up -d --force-recreate agy-dev

if [[ "${PRUNE_IMAGES}" == true ]]; then
    echo "==> Cleaning up dangling old images..."
    docker image prune -f >/dev/null
fi

echo "==> Installed versions in updated container:"
"${COMPOSE_CMD[@]}" exec -T agy-dev bash -lc '
    printf "  agy:      %s\n" "$(agy --version)"
    printf "  rustc:    %s\n" "$(rustc --version)"
    printf "  cargo:    %s\n" "$(cargo --version)"
    printf "  python:   %s\n" "$(python --version)"
    printf "  uv:       %s\n" "$(uv --version)"
    printf "  ruff:     %s\n" "$(ruff --version)"
    printf "  node:     %s\n" "$(node --version)"
    printf "  npm:      %s\n" "$(npm --version)"
    printf "  pnpm:     %s\n" "$(pnpm --version)"
    printf "  bun:      %s\n" "$(bun --version)"
    printf "  chromium: %s\n" "$(chromium --version)"
    printf "  gh:       %s\n" "$(gh --version | head -n 1)"
    printf "  jj:       %s\n" "$(jj --version)"
'

echo "==> Done. Check connection with: docker compose logs --tail=20 agy-dev"
