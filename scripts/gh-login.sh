#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"

ENV_FILE=""
GIT_NAME=""
GIT_EMAIL=""
WITH_TOKEN=false

usage() {
    cat <<'EOF'
Usage: ./scripts/gh-login.sh [OPTIONS]

Sign into GitHub (gh CLI) inside the container, configure git/jj HTTPS auth via
`gh auth setup-git`, and optionally configure git/jj author identity.
Credentials and configs are persisted in the `dev_config` Docker volume
(~/.config/{gh,jj,git}) across container rebuilds and reboots.

Options:
  --name "Full Name"   Set persisted git & jj user.name inside the container.
  --email "a@b.com"    Set persisted git & jj user.email inside the container.
  --with-token         Read a GitHub personal access token from stdin instead
                       of using the interactive browser device-code flow.
  --env-file PATH      Use a custom .env file (for multi-project setups).
  -h, --help           Show this help message.

Examples:
  # Interactive GitHub device-code login (works cleanly over SSH / nested tmux)
  ./scripts/gh-login.sh

  # Also configure git & jj author identity at the same time
  ./scripts/gh-login.sh --name "Your Name" --email "you@example.com"

  # Non-interactive login using a personal access token
  echo "$GH_TOKEN" | ./scripts/gh-login.sh --with-token
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --name)
            GIT_NAME="${2:?--name requires a value}"
            shift 2
            ;;
        --email)
            GIT_EMAIL="${2:?--email requires a value}"
            shift 2
            ;;
        --with-token)
            WITH_TOKEN=true
            shift
            ;;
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

# Run inside the running container if up, otherwise spin up a one-off container
# sharing the same persisted dev_config volume.
run_in_container() {
    if "${COMPOSE_CMD[@]}" ps --status running --services 2>/dev/null | grep -qx 'agy-dev'; then
        if [[ "${WITH_TOKEN}" == true ]]; then
            "${COMPOSE_CMD[@]}" exec -T agy-dev "$@"
        else
            "${COMPOSE_CMD[@]}" exec agy-dev "$@"
        fi
    else
        if [[ "${WITH_TOKEN}" == true ]]; then
            "${COMPOSE_CMD[@]}" run --rm -T agy-dev "$@"
        else
            "${COMPOSE_CMD[@]}" run --rm agy-dev "$@"
        fi
    fi
}

if [[ "${WITH_TOKEN}" == true ]]; then
    echo "==> Signing into GitHub via stdin token..."
    run_in_container gh auth login --hostname github.com --git-protocol https --with-token
else
    echo "==> Starting GitHub CLI device-code login (open the printed URL on any device)..."
    run_in_container gh auth login --hostname github.com --git-protocol https --web
fi

echo "==> Configuring git HTTPS credentials via gh..."
run_in_container gh auth setup-git

if [[ -n "${GIT_NAME}" ]]; then
    run_in_container git config --global user.name "${GIT_NAME}"
    run_in_container jj config set --user user.name "${GIT_NAME}"
fi
if [[ -n "${GIT_EMAIL}" ]]; then
    run_in_container git config --global user.email "${GIT_EMAIL}"
    run_in_container jj config set --user user.email "${GIT_EMAIL}"
fi

echo "==> GitHub auth status:"
run_in_container gh auth status
