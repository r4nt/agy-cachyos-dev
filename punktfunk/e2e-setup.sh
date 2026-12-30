#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"

MODE="install"
ENGINE=""
IMAGE="pf-e2e-rig"
REPO_DIR=""
CLIENT_WEB_DIR=""
BUILD_CACHE_DIR=""
SOCKET_DIR=""
ENV_FILE=""

LIBEXEC_DIR="${HOME}/.local/libexec/punktfunk-e2e"
UNIT_DIR="${XDG_CONFIG_HOME:-${HOME}/.config}/systemd/user"
SOCKET_UNIT="punktfunk-e2e-broker.socket"
SERVICE_UNIT="punktfunk-e2e-broker@.service"

usage() {
    cat <<'EOF'
Usage: ./punktfunk/e2e-setup.sh [OPTIONS]

Initialize, rebuild, inspect, or remove the host-side Punktfunk air-gapped E2E
runner broker so the inside-container agent (`agy-dev`) can trigger E2E runs via
~/.cache/punktfunk-e2e/runner.sock without Docker/Podman socket access.

All runtime artifacts (`broker.py`, built `Dockerfile` copy, systemd user units)
are installed strictly outside ~/src (under ~/.local/libexec/punktfunk-e2e and
~/.config/systemd/user) so the container cannot tamper with the running broker.

Modes (pick one, default: --install):
  --install         Copy broker + patched Dockerfile into ~/.local/libexec/punktfunk-e2e,
                    build the pf-e2e-rig image, and enable/start the systemd user socket.
  --rebuild-image   Refresh ~/.local/libexec/punktfunk-e2e/Dockerfile from the punktfunk
                    repo and rebuild pf-e2e-rig (keeps systemd units intact).
  --status          Show container engine, pf-e2e-rig image, systemd socket status, and
                    runner.sock permissions.
  --uninstall       Stop/disable the systemd socket and remove installed units and
                    ~/.local/libexec/punktfunk-e2e.

Options:
  --engine ENGINE       Container engine: podman (strongly preferred, rootless) or docker.
  --repo PATH           Path to punktfunk checkout (default: <HOST_SRC_DIR>/punktfunk-agy).
  --client-web PATH     Path to client-web checkout (default: <HOST_SRC_DIR>/client-web-agy).
  --socket-dir PATH     Host dir for runner.sock (default: HOST_PUNKTFUNK_E2E_DIR or
                        ~/.cache/punktfunk-e2e).
  --env-file PATH       Read HOST_SRC_DIR / HOST_PKG_BUILD_DIR / HOST_PUNKTFUNK_E2E_DIR
                        from a specific .env file.
  -h, --help            Show this help message.

Examples:
  ./punktfunk/e2e-setup.sh
  ./punktfunk/e2e-setup.sh --rebuild-image
  ./punktfunk/e2e-setup.sh --status
  ./punktfunk/e2e-setup.sh --uninstall
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --install)
            MODE="install"
            shift
            ;;
        --rebuild-image)
            MODE="rebuild-image"
            shift
            ;;
        --status)
            MODE="status"
            shift
            ;;
        --uninstall)
            MODE="uninstall"
            shift
            ;;
        --engine)
            ENGINE="${2:?--engine requires podman or docker}"
            shift 2
            ;;
        --repo)
            REPO_DIR="${2:?--repo requires a path}"
            shift 2
            ;;
        --client-web)
            CLIENT_WEB_DIR="${2:?--client-web requires a path}"
            shift 2
            ;;
        --socket-dir)
            SOCKET_DIR="${2:?--socket-dir requires a path}"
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
resolve_env_dir() {
    local var_name="$1"
    local default_val="$2"
    local val="${!var_name:-}"
    if [[ -z "${val}" && -f "${ACTIVE_ENV_FILE}" ]]; then
        val="$(sed -n "s/^${var_name}=//p" "${ACTIVE_ENV_FILE}" | tail -n 1 | sed -e 's/^["'\'']//' -e 's/["'\'']$//')"
    fi
    val="${val:-${default_val}}"
    printf '%s\n' "${val/#\~/${HOME}}"
}

SRC_ROOT="$(resolve_env_dir HOST_SRC_DIR "${HOME}/src")"
REPO_DIR="${REPO_DIR:-${SRC_ROOT}/punktfunk-agy}"
CLIENT_WEB_DIR="${CLIENT_WEB_DIR:-${SRC_ROOT}/client-web-agy}"
BUILD_CACHE_DIR="$(resolve_env_dir HOST_PKG_BUILD_DIR "${HOME}/.cache/punktfunk-build")"
SOCKET_DIR="${SOCKET_DIR:-$(resolve_env_dir HOST_PUNKTFUNK_E2E_DIR "${HOME}/.cache/punktfunk-e2e")}"
REPO_DIR="${REPO_DIR/#\~/${HOME}}"
CLIENT_WEB_DIR="${CLIENT_WEB_DIR/#\~/${HOME}}"
SOCKET_DIR="${SOCKET_DIR/#\~/${HOME}}"

detect_engine() {
    if [[ -n "${ENGINE}" ]]; then
        if [[ "${ENGINE}" != "podman" && "${ENGINE}" != "docker" ]]; then
            echo "ERROR: --engine must be 'podman' or 'docker' (got '${ENGINE}')" >&2
            exit 1
        fi
        command -v "${ENGINE}" >/dev/null 2>&1 || { echo "ERROR: ${ENGINE} not found on PATH" >&2; exit 1; }
        return
    fi

    if command -v podman >/dev/null 2>&1; then
        ENGINE="podman"
    elif command -v docker >/dev/null 2>&1; then
        ENGINE="docker"
        echo "WARNING: podman not found; falling back to docker. Rootless podman is strongly preferred (sudo pacman -S --needed podman)." >&2
    else
        echo "ERROR: Neither podman nor docker found on PATH. Install rootless podman: sudo pacman -S --needed podman" >&2
        exit 1
    fi
}

check_podman_rootless() {
    if [[ "${ENGINE}" == "podman" ]]; then
        local rootless
        rootless="$(podman info --format '{{.Host.Security.Rootless}}' 2>/dev/null || true)"
        if [[ "${rootless}" != "true" ]]; then
            echo "WARNING: podman did not report rootless=true (got '${rootless}'). Check /etc/subuid and /etc/subgid." >&2
        fi
        if ! grep -q "^$(whoami):" /etc/subuid 2>/dev/null || ! grep -q "^$(whoami):" /etc/subgid 2>/dev/null; then
            echo "WARNING: Missing subuid/subgid entry for $(whoami) in /etc/subuid or /etc/subgid." >&2
        fi
    fi
}

build_image() {
    local src_dockerfile="${REPO_DIR}/scripts/fork/e2e-rig/Dockerfile"
    if [[ ! -f "${src_dockerfile}" ]]; then
        echo "ERROR: Source E2E Dockerfile not found at: ${src_dockerfile}" >&2
        echo "       Pass --repo <path-to-punktfunk-checkout> if your checkout lives elsewhere." >&2
        exit 1
    fi

    mkdir -p "${LIBEXEC_DIR}"
    chmod 700 "${LIBEXEC_DIR}"

    local dst_dockerfile="${LIBEXEC_DIR}/Dockerfile"
    cp "${src_dockerfile}" "${dst_dockerfile}"

    # Apply rootless-Podman compatibility shims if not already present upstream:
    #  1. Delegate `ip netns exec` / `ip -n` to `nsenter --net=...` (avoids
    #     iproute2's forbidden /sys remount in rootless user namespaces).
    #  2. Strip `cap_sys_nice=ep` from /usr/bin/sway so sway executes cleanly
    #     under `--cap-drop=ALL --security-opt no-new-privileges:true`.
    if ! grep -q '/usr/local/bin/ip' "${dst_dockerfile}"; then
        cat >> "${dst_dockerfile}" <<'EOF'

# Rootless-Podman compatibility (added by agy/punktfunk/e2e-setup.sh):
# Delegate `ip netns exec` and `ip -n <ns>` to `nsenter --net=...` and strip
# sway's file capability so sway runs under no-new-privileges:true.
RUN printf '%s\n' \
      '#!/bin/sh' \
      'if [ "${1:-}" = "netns" ] && [ "${2:-}" = "exec" ] && [ "$#" -ge 4 ]; then' \
      '    ns="$3"' \
      '    shift 3' \
      '    exec /usr/bin/nsenter --net="/run/netns/${ns}" -- "$@"' \
      'fi' \
      'if { [ "${1:-}" = "-n" ] || [ "${1:-}" = "-netns" ]; } && [ "$#" -ge 3 ]; then' \
      '    ns="$2"' \
      '    shift 2' \
      '    exec /usr/bin/nsenter --net="/run/netns/${ns}" -- /usr/bin/ip "$@"' \
      'fi' \
      'exec /usr/bin/ip "$@"' \
      > /usr/local/bin/ip \
 && chmod 0755 /usr/local/bin/ip \
 && setcap -r /usr/bin/sway
EOF
    fi

    echo "==> Building ${IMAGE} with ${ENGINE} from ${dst_dockerfile}..."
    "${ENGINE}" build -t "${IMAGE}" -f "${dst_dockerfile}" "${LIBEXEC_DIR}"
}

install_broker_and_units() {
    mkdir -p "${LIBEXEC_DIR}" "${SOCKET_DIR}" "${UNIT_DIR}"
    chmod 700 "${LIBEXEC_DIR}" "${SOCKET_DIR}"

    install -m 700 "${SCRIPT_DIR}/broker.py" "${LIBEXEC_DIR}/broker.py"
    python3 -B -c 'import ast, sys; ast.parse(open(sys.argv[1]).read())' "${LIBEXEC_DIR}/broker.py"

    cat > "${UNIT_DIR}/${SOCKET_UNIT}" <<EOF
[Unit]
Description=Punktfunk E2E Rig Trigger Socket

[Socket]
ListenStream=${SOCKET_DIR}/runner.sock
SocketMode=0600
Accept=yes
MaxConnections=1

[Install]
WantedBy=sockets.target
EOF

    cat > "${UNIT_DIR}/${SERVICE_UNIT}" <<EOF
[Unit]
Description=Punktfunk E2E Rig Broker Instance

[Service]
Type=simple
ExecStart=/usr/bin/python3 ${LIBEXEC_DIR}/broker.py
StandardInput=socket
StandardOutput=socket
StandardError=socket
TimeoutStartSec=660
Environment=PF_E2E_ENGINE=${ENGINE}
Environment=PF_E2E_IMAGE=${IMAGE}
Environment=PF_E2E_REPO=${REPO_DIR}
Environment=PF_E2E_CLIENT_WEB=${CLIENT_WEB_DIR}
Environment=PF_E2E_BUILD_CACHE=${BUILD_CACHE_DIR}
EOF

    systemctl --user daemon-reload
    systemctl --user enable --now "${SOCKET_UNIT}"
    echo "==> Installed broker (${LIBEXEC_DIR}/broker.py) and enabled ${SOCKET_UNIT}"
    systemctl --user --no-pager status "${SOCKET_UNIT}" | head -n 12
    ls -la "${SOCKET_DIR}/runner.sock"
}

case "${MODE}" in
    install)
        detect_engine
        check_podman_rootless
        build_image
        install_broker_and_units
        echo ""
        echo "==> Done! Next steps:"
        echo "  1. Smoke-test from host:"
        echo "       ${REPO_DIR}/scripts/fork/e2e-rig/trigger.sh --profile=release 01-thin-link"
        echo "  2. Ensure agy-dev has ~/.cache/punktfunk-e2e mounted:"
        echo "       cd ${PROJECT_ROOT} && ./scripts/start-daemon.sh"
        ;;

    rebuild-image)
        detect_engine
        check_podman_rootless
        build_image
        ;;

    status)
        detect_engine
        echo "==> Engine: ${ENGINE}"
        if [[ "${ENGINE}" == "podman" ]]; then
            echo "    rootless: $(podman info --format '{{.Host.Security.Rootless}}' 2>/dev/null || echo unknown)"
        fi
        echo "==> Image:"
        "${ENGINE}" images "${IMAGE}" || true
        echo "==> Broker:"
        ls -la "${LIBEXEC_DIR}/broker.py" 2>&1 || true
        echo "==> Socket:"
        systemctl --user --no-pager status "${SOCKET_UNIT}" 2>&1 | head -n 12 || true
        ls -la "${SOCKET_DIR}/runner.sock" 2>&1 || true
        ;;

    uninstall)
        systemctl --user disable --now "${SOCKET_UNIT}" 2>/dev/null || true
        rm -f "${UNIT_DIR}/${SOCKET_UNIT}" "${UNIT_DIR}/${SERVICE_UNIT}"
        systemctl --user daemon-reload
        rm -rf "${LIBEXEC_DIR}"
        rm -f "${SOCKET_DIR}/runner.sock"
        echo "==> Removed ${SOCKET_UNIT}, ${SERVICE_UNIT}, and ${LIBEXEC_DIR}"
        ;;
esac
