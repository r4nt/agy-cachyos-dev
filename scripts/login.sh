#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"

USE_FILESYSTEM=false
IO_DIR="${PROJECT_ROOT}/.login-io"
ENV_FILE=""
KEEP_FILES=false

usage() {
    cat <<'EOF'
Usage: ./scripts/login.sh [OPTIONS]

Run an interactive Antigravity CLI (agy) sign-in session inside the container
with host networking so credentials are persisted to the agy_gemini volume.

Options:
  -f, --file, --fs     Use the filesystem for the OAuth login link and
                       confirmation callback/code (ideal for nested tmux or SSH):
                         - Login URL is written to:     <io-dir>/url.txt
                         - Write callback URL/code to:  <io-dir>/confirm.txt
                         - Confirmation status logs to: <io-dir>/status.txt
  --io-dir PATH        Directory for link/confirmation files (default: ./.login-io).
  --keep-files         Do not delete url.txt / confirm.txt on exit.
  --env-file PATH      Use a custom .env file (for multi-project setups).
  -h, --help           Show this help message.

Examples:
  # Standard interactive login (same-machine browser)
  ./scripts/login.sh

  # Filesystem-based login (no copying/pasting in nested tmux or SSH)
  ./scripts/login.sh --file

  # From another terminal while --file is running:
  cat .login-io/url.txt
  # If your browser is on another machine and redirects to a dead localhost URL:
  printf '%s\n' 'http://localhost:PORT/auth/callback?...' > .login-io/confirm.txt
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -f|--file|--fs)
            USE_FILESYSTEM=true
            shift
            ;;
        --io-dir)
            IO_DIR="${2:?--io-dir requires a path}"
            shift 2
            ;;
        --keep-files)
            KEEP_FILES=true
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

if [[ "${USE_FILESYSTEM}" == false ]]; then
    echo "==> Starting interactive agy login (exit with /exit once signed in)..."
    exec "${COMPOSE_CMD[@]}" run --rm agy-login
fi

# Filesystem mode: mount IO_DIR into the container at /tmp/agy-login-io
mkdir -p "${IO_DIR}"
chmod 700 "${IO_DIR}"
IO_DIR="$(cd -- "${IO_DIR}" && pwd)"

URL_FILE="${IO_DIR}/url.txt"
CONFIRM_FILE="${IO_DIR}/confirm.txt"
STATUS_FILE="${IO_DIR}/status.txt"

rm -f "${URL_FILE}" "${CONFIRM_FILE}" "${STATUS_FILE}"

cleanup() {
    if [[ "${KEEP_FILES}" == false ]]; then
        rm -f "${URL_FILE}" "${CONFIRM_FILE}" "${STATUS_FILE}"
    fi
}
trap cleanup EXIT

cat <<EOF
==> Starting agy login in filesystem mode:
    Login URL will be written to:      ${URL_FILE}
    Paste callback URL or code into:   ${CONFIRM_FILE}
    Callback replay status:            ${STATUS_FILE}

    From another terminal:
      1. Wait for the URL file and open it:
           cat "${URL_FILE}"
           # or on the local desktop: xdg-open "\$(cat "${URL_FILE}")"
      2. If signing in from another machine (where localhost redirect fails),
         save the redirected URL (or raw auth code) to the confirmation file:
           printf '%s\n' '<callback-url-or-code>' > "${CONFIRM_FILE}"
      3. Once signed in, type /exit in agy.
EOF

"${COMPOSE_CMD[@]}" run --rm \
    -v "${IO_DIR}:/tmp/agy-login-io" \
    agy-login bash -c '
        set -euo pipefail

        mkdir -p /tmp/bin
        cat <<'\''EOF'\'' > /tmp/bin/xdg-open
#!/bin/sh
umask 077
printf "%s\n" "$1" > /tmp/agy-login-io/url.txt
EOF
        chmod +x /tmp/bin/xdg-open

        # Background watcher: replays callback URL or raw auth code written to confirm.txt
        (
            while true; do
                if [ -s /tmp/agy-login-io/confirm.txt ]; then
                    RAW="$(tr -d "\r\n" < /tmp/agy-login-io/confirm.txt | sed -e "s/^[[:space:]]*//" -e "s/[[:space:]]*$//")"
                    rm -f /tmp/agy-login-io/confirm.txt
                    if [ -n "${RAW}" ]; then
                        TARGET_URL=""
                        case "${RAW}" in
                            http://*|https://*)
                                TARGET_URL="${RAW}"
                                ;;
                            *)
                                if [ -s /tmp/agy-login-io/url.txt ]; then
                                    TARGET_URL="$(python3 -c '\''
import sys, urllib.parse
auth_url = open("/tmp/agy-login-io/url.txt").read().strip()
code = sys.argv[1]
q = urllib.parse.parse_qs(urllib.parse.urlparse(auth_url).query)
redir = q.get("redirect_uri", [""])[0]
state = q.get("state", [""])[0]
if not redir:
    sys.exit(1)
params = {"code": code}
if state:
    params["state"] = state
sep = "&" if "?" in redir else "?"
print(redir + sep + urllib.parse.urlencode(params))
'\'' "${RAW}" 2>/dev/null || true)"
                                fi
                                ;;
                        esac

                        if [ -n "${TARGET_URL}" ]; then
                            if curl -fsS --max-time 15 "${TARGET_URL}" >/dev/null 2>/tmp/agy-login-io/curl.err; then
                                printf "OK: OAuth confirmation delivered at %s\n" "$(date -Iseconds)" > /tmp/agy-login-io/status.txt
                            else
                                {
                                    printf "ERROR: Failed to deliver confirmation at %s\n" "$(date -Iseconds)"
                                    cat /tmp/agy-login-io/curl.err
                                } > /tmp/agy-login-io/status.txt
                            fi
                            rm -f /tmp/agy-login-io/curl.err
                        else
                            printf "ERROR: Could not build callback URL from confirm.txt (missing redirect_uri in url.txt?)\n" > /tmp/agy-login-io/status.txt
                        fi
                    fi
                fi
                sleep 1
            done
        ) &
        WATCHER_PID=$!
        trap '\''kill "${WATCHER_PID}" 2>/dev/null || true'\'' EXIT

        DISPLAY=:0 PATH="/tmp/bin:${PATH}" BROWSER=/tmp/bin/xdg-open agy
    '
