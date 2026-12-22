#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT_PATH="${SCRIPT_DIR}/$(basename -- "${BASH_SOURCE[0]}")"
PROJECT_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"

MODE="once"
SINCE="24 hours ago"
REFRESH_SECS=30
MAX_LOG_BYTES=$((20 * 1024 * 1024))
ENV_FILE=""
OUT_DIR=""

SERVICE_NAME="punktfunk-debug-sync.service"
UNIT_DIR="${XDG_CONFIG_HOME:-${HOME}/.config}/systemd/user"
UNIT_FILE="${UNIT_DIR}/${SERVICE_NAME}"

usage() {
    cat <<'EOF'
Usage: ./scripts/punktfunk-debug-sync.sh [OPTIONS]

Mirror host punktfunk systemd logs (including seat host processes running in
session-<N>.scope), service status, installed package info, strictly
world-readable punktfunk config files, and allowlisted non-secret display state
JSON files into ~/.cache/punktfunk-debug/host/ (mounted read-only into agy-dev
at ~/.cache/punktfunk-debug).

No private keys, certs, tokens, sockets, or non-punktfunk host logs are exported.

Modes (pick one, default: --once):
  --once               Take a one-shot snapshot of logs, status, units, packages,
                       and world-readable configs, then exit.
  --watch              Continuously stream `journalctl -f -u 'punktfunk*'` into
                       host/journal.log (rotating at 20 MiB) and refresh status
                       and world-readable configs every 30s.
  --install-service    Install and start a systemd user service running --watch
                       automatically on login/boot.
  --uninstall-service  Stop, disable, and remove the systemd user service.

Options:
  --since SPEC         journalctl --since window for --once (default: "24 hours ago").
  --interval SECS      Snapshot refresh interval for --watch (default: 30).
  --out-dir PATH       Override destination base directory
                       (default: HOST_PUNKTFUNK_DEBUG_DIR or ~/.cache/punktfunk-debug).
  --env-file PATH      Read HOST_PUNKTFUNK_DEBUG_DIR from a specific .env file.
  -h, --help           Show this help message.

Examples:
  ./scripts/punktfunk-debug-sync.sh
  ./scripts/punktfunk-debug-sync.sh --since "2 hours ago"
  ./scripts/punktfunk-debug-sync.sh --install-service
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --once)
            MODE="once"
            shift
            ;;
        --watch)
            MODE="watch"
            shift
            ;;
        --install-service)
            MODE="install-service"
            shift
            ;;
        --uninstall-service)
            MODE="uninstall-service"
            shift
            ;;
        --since)
            SINCE="${2:?--since requires a value}"
            shift 2
            ;;
        --interval)
            REFRESH_SECS="${2:?--interval requires a number of seconds}"
            shift 2
            ;;
        --out-dir)
            OUT_DIR="${2:?--out-dir requires a path}"
            shift 2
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

ACTIVE_ENV_FILE="${ENV_FILE:-${PROJECT_ROOT}/.env}"
if [[ -z "${OUT_DIR}" ]]; then
    OUT_DIR="${HOST_PUNKTFUNK_DEBUG_DIR:-}"
    if [[ -z "${OUT_DIR}" && -f "${ACTIVE_ENV_FILE}" ]]; then
        OUT_DIR="$(sed -n 's/^HOST_PUNKTFUNK_DEBUG_DIR=//p' "${ACTIVE_ENV_FILE}" | tail -n 1 | sed -e 's/^["'\'']//' -e 's/["'\'']$//')"
    fi
    OUT_DIR="${OUT_DIR:-${HOME}/.cache/punktfunk-debug}"
fi
OUT_DIR="${OUT_DIR/#\~/${HOME}}"
HOST_DIR="${OUT_DIR}/host"

write_atomic() {
    local dest="$1"
    local tmp="${dest}.tmp.$$"
    cat > "${tmp}"
    mv -f "${tmp}" "${dest}"
}

# Build positional journalctl '+' OR match terms covering all punktfunk units
# AND seat host processes moved by pam_systemd into session-<N>.scope.
# (journalctl rejects '+' adjacent to '-u', so unit matches use _SYSTEMD_UNIT=/UNIT=.)
build_journal_matches() {
    local -a terms=(
        "SYSLOG_IDENTIFIER=punktfunk-host"
        "_COMM=punktfunk-host"
        "SYSLOG_IDENTIFIER=seat-session"
        "SYSLOG_IDENTIFIER=punktfunk-seats"
        "SYSLOG_IDENTIFIER=punktfunk-web-server"
    )

    local -A seen_units=()
    local u
    for u in \
        punktfunk-door.service \
        punktfunk-seats.service \
        punktfunk-web-door.service \
        punktfunk-update.service \
        punktfunk-seat-dedupe.service
    do
        seen_units["${u}"]=1
    done

    while IFS= read -r u; do
        [[ -n "${u}" ]] && seen_units["${u}"]=1
    done < <(systemctl list-units --all --no-legend --plain 'punktfunk*' 2>/dev/null | awk '{print $1}' || true)

    for u in "${!seen_units[@]}"; do
        terms+=("_SYSTEMD_UNIT=${u}" "UNIT=${u}")
    done

    JOURNAL_MATCHES=()
    local i
    for i in "${!terms[@]}"; do
        (( i > 0 )) && JOURNAL_MATCHES+=("+")
        JOURNAL_MATCHES+=("${terms[$i]}")
    done
}

snapshot_metadata() {
    mkdir -p "${HOST_DIR}/configs"

    {
        echo "# Snapshot generated: $(date -Iseconds)"
        echo "# Host: $(hostname)"
        echo ""
        systemctl --no-pager status 'punktfunk*' 2>&1 || true
    } | write_atomic "${HOST_DIR}/status.txt"

    {
        echo "# Effective systemd units & drop-ins (world-readable)"
        echo "# Snapshot generated: $(date -Iseconds)"
        echo ""
        systemctl --no-pager cat 'punktfunk*' 2>&1 || true
    } | write_atomic "${HOST_DIR}/systemd-units.txt"

    {
        echo "# Installed punktfunk packages"
        echo "# Snapshot generated: $(date -Iseconds)"
        echo ""
        mapfile -t pkgs < <(pacman -Qq 2>/dev/null | grep '^punktfunk-' || true)
        if (( ${#pkgs[@]} > 0 )); then
            pacman -Qi "${pkgs[@]}" 2>&1 || true
        else
            echo "(no punktfunk-* packages installed)"
        fi
    } | write_atomic "${HOST_DIR}/packages.txt"

    # Copy strictly world-readable regular files (mode o+r, no sockets, no 0600 keys)
    local tmp_cfg="${HOST_DIR}/configs.tmp.$$"
    rm -rf "${tmp_cfg}"
    mkdir -p "${tmp_cfg}"

    local roots=(
        /etc/punktfunk
        /etc/ufw/applications.d/punktfunk
    )
    shopt -s nullglob
    for d in /etc/systemd/system/punktfunk*.d /etc/punktfunk*.conf; do
        roots+=("$d")
    done
    shopt -u nullglob

    for root in "${roots[@]}"; do
        [[ -e "${root}" ]] || continue
        while IFS= read -r -d '' file; do
            local rel="${file#/}"
            mkdir -p "${tmp_cfg}/$(dirname -- "${rel}")"
            cp -p "${file}" "${tmp_cfg}/${rel}" 2>/dev/null || true
        done < <(find "${root}" -maxdepth 4 -type f -perm -o=r -print0 2>/dev/null)
    done

    # Mirror strictly allowlisted non-secret display state JSON files (never keys, certs, or tokens)
    local display_roots=(
        "${HOME}/.config/punktfunk"
        /var/lib/punktfunk-seats
    )
    for root in "${display_roots[@]}"; do
        [[ -d "${root}" && -r "${root}" && -x "${root}" ]] || continue
        while IFS= read -r -d '' file; do
            local rel="${file#/}"
            mkdir -p "${tmp_cfg}/$(dirname -- "${rel}")"
            cp -p "${file}" "${tmp_cfg}/${rel}" 2>/dev/null || true
        done < <(
            find "${root}" -maxdepth 4 -type f \( \
                -name 'display-identity.json' -o \
                -name 'display-settings.json' -o \
                -name 'display-scale.json' -o \
                -name 'display-arrangement.json' \
            \) -print0 2>/dev/null
        )
    done

    rm -rf "${HOST_DIR}/configs"
    mv "${tmp_cfg}" "${HOST_DIR}/configs"

    # Also capture any user-scope punktfunk journal entries if present
    local user_log
    user_log="$(journalctl --user --no-pager -u 'punktfunk*' --since "${SINCE}" --output=short-iso 2>/dev/null || true)"
    if [[ -n "${user_log}" && "${user_log}" != "-- No entries --" ]]; then
        printf '%s\n' "${user_log}" | write_atomic "${HOST_DIR}/journal-user.log"
    fi
}

case "${MODE}" in
    once)
        mkdir -p "${HOST_DIR}"
        snapshot_metadata
        build_journal_matches
        journalctl --no-pager --since "${SINCE}" --output=short-iso "${JOURNAL_MATCHES[@]}" 2>&1 \
            | write_atomic "${HOST_DIR}/journal.log"
        echo "==> Updated punktfunk debug mirror in: ${HOST_DIR}"
        ls -lh "${HOST_DIR}"
        ;;

    watch)
        mkdir -p "${HOST_DIR}"
        snapshot_metadata
        build_journal_matches

        LOG_FILE="${HOST_DIR}/journal.log"
        : > "${LOG_FILE}"

        # Background metadata refresher
        (
            while true; do
                sleep "${REFRESH_SECS}"
                snapshot_metadata || true
            done
        ) &
        REFRESHER_PID=$!

        cleanup() {
            kill "${REFRESHER_PID}" 2>/dev/null || true
            wait 2>/dev/null || true
        }
        trap cleanup EXIT INT TERM

        echo "==> Streaming punktfunk logs to ${LOG_FILE} (refreshing metadata every ${REFRESH_SECS}s)..."
        journalctl -f -n 2000 --output=short-iso "${JOURNAL_MATCHES[@]}" 2>&1 | while IFS= read -r line; do
            printf '%s\n' "${line}" >> "${LOG_FILE}"
            if [[ -f "${LOG_FILE}" ]]; then
                size="$(stat -c%s "${LOG_FILE}" 2>/dev/null || echo 0)"
                if (( size >= MAX_LOG_BYTES )); then
                    mv -f "${LOG_FILE}" "${LOG_FILE}.1"
                    : > "${LOG_FILE}"
                fi
            fi
        done
        ;;

    install-service)
        mkdir -p "${UNIT_DIR}"
        cat > "${UNIT_FILE}" <<EOF
[Unit]
Description=Mirror host punktfunk logs & world-readable configs into ~/.cache/punktfunk-debug
After=default.target

[Service]
Type=simple
ExecStart=${SCRIPT_PATH} --watch --out-dir ${OUT_DIR} --interval ${REFRESH_SECS}
Restart=on-failure
RestartSec=5s

[Install]
WantedBy=default.target
EOF
        systemctl --user daemon-reload
        systemctl --user enable --now "${SERVICE_NAME}"
        echo "==> Installed and started ${SERVICE_NAME}"
        systemctl --user --no-pager status "${SERVICE_NAME}" | head -n 15
        ;;

    uninstall-service)
        systemctl --user disable --now "${SERVICE_NAME}" 2>/dev/null || true
        rm -f "${UNIT_FILE}"
        systemctl --user daemon-reload
        echo "==> Removed ${SERVICE_NAME}"
        ;;
esac
