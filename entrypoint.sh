#!/usr/bin/env bash
set -euo pipefail

SRC_ROOT="${HOME}/src"

# Resolve target working directory:
# 1. Explicit AGY_WORKDIR if set
# 2. PROJECT_DIR relative to ~/src (or absolute if it starts with /)
# 3. Default to ~/src
if [ -n "${AGY_WORKDIR:-}" ]; then
    TARGET_DIR="${AGY_WORKDIR}"
elif [ -n "${PROJECT_DIR:-}" ]; then
    if [[ "${PROJECT_DIR}" == /* ]]; then
        TARGET_DIR="${PROJECT_DIR}"
    else
        TARGET_DIR="${SRC_ROOT}/${PROJECT_DIR}"
    fi
else
    TARGET_DIR="${SRC_ROOT}"
fi

if [ ! -d "${TARGET_DIR}" ]; then
    echo "[entrypoint] ERROR: Working directory does not exist: ${TARGET_DIR}" >&2
    if [ -d "${SRC_ROOT}" ]; then
        echo "[entrypoint] Available directories under ${SRC_ROOT}:" >&2
        find "${SRC_ROOT}" -mindepth 1 -maxdepth 1 -type d -printf '  - %f\n' | sort >&2
    fi
    exit 1
fi

cd "${TARGET_DIR}"

# Keep managed global container environment rule in ~/.gemini/AGENTS.md up to date
# (only overwrites if absent or still carrying the managed header; ~/.gemini/GEMINI.md stays user-owned)
CONTAINER_RULE_SRC="/usr/local/share/agy/container-AGENTS.md"
CONTAINER_RULE_DST="${HOME}/.gemini/AGENTS.md"
if [ -f "${CONTAINER_RULE_SRC}" ]; then
    mkdir -p "${HOME}/.gemini"
    if [ ! -f "${CONTAINER_RULE_DST}" ] || head -n 1 "${CONTAINER_RULE_DST}" 2>/dev/null | grep -qx '<!-- managed-by: agy-cachyos-dev -->'; then
        cp "${CONTAINER_RULE_SRC}" "${CONTAINER_RULE_DST}"
    fi
fi

# Persist the Remote Control instance name in ~/.gemini/config/config.json if provided
if [ -n "${AGY_INSTANCE_NAME:-}" ]; then
    mkdir -p "${HOME}/.gemini/config"
    CONFIG_FILE="${HOME}/.gemini/config/config.json"
    if [ -f "${CONFIG_FILE}" ] && jq empty "${CONFIG_FILE}" 2>/dev/null; then
        TMP_FILE="$(mktemp)"
        jq --arg name "${AGY_INSTANCE_NAME}" '.cliRemoteControlHostname = $name' "${CONFIG_FILE}" > "${TMP_FILE}"
        mv "${TMP_FILE}" "${CONFIG_FILE}"
    else
        TMP_FILE="$(mktemp)"
        jq -n --arg name "${AGY_INSTANCE_NAME}" '{cliRemoteControlHostname: $name}' > "${TMP_FILE}"
        mv "${TMP_FILE}" "${CONFIG_FILE}"
    fi
    chmod 600 "${CONFIG_FILE}"
fi

# Default mode: run the headless Antigravity Remote Control daemon in the foreground
if [ "${1:-serve}" = "serve" ]; then
    echo "[entrypoint] Starting agy remote-control in: $(pwd)"
    if [ -n "${AGY_INSTANCE_NAME:-}" ]; then
        echo "[entrypoint] Remote Control instance name: ${AGY_INSTANCE_NAME}"
    fi

    CHILD_PID=""
    handle_signal() {
        if [ -n "${CHILD_PID}" ]; then
            kill -TERM "${CHILD_PID}" 2>/dev/null || true
            wait "${CHILD_PID}" 2>/dev/null || true
        fi
        exit 0
    }
    trap handle_signal TERM INT

    while true; do
        agy remote-control serve &
        CHILD_PID=$!

        set +e
        wait "${CHILD_PID}"
        EXIT_CODE=$?
        set -e
        CHILD_PID=""

        # Exit code 3 indicates not signed in yet; pause cleanly instead of tight-looping
        if [ "${EXIT_CODE}" -eq 3 ]; then
            echo "[entrypoint] agy is not signed in yet." >&2
            echo "[entrypoint] Run once in another terminal:" >&2
            echo "[entrypoint]   docker compose run --rm agy-login" >&2
            echo "[entrypoint] Complete sign-in, type /exit, and this container will connect automatically." >&2
            sleep 15 &
            CHILD_PID=$!
            wait "${CHILD_PID}" || true
            CHILD_PID=""
            continue
        fi

        echo "[entrypoint] agy remote-control serve exited with code ${EXIT_CODE}." >&2
        exit "${EXIT_CODE}"
    done
fi

exec "$@"
