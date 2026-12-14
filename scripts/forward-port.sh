#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"

ENV_FILE=""
BIND_ADDR="127.0.0.1"
LAN_MODE=false
LOOPBACK_MODE=false
LIST_ONLY=false
IP_ONLY=false
PORTS=()

usage() {
    cat <<'EOF'
Usage: ./scripts/forward-port.sh [OPTIONS] <PORT | LOCAL_PORT:CONTAINER_PORT> [...]

Dynamically forward one or more TCP ports from the running agy-dev container
to your host without restarting the container.

By default, forwards to the container's bridge IP (requires the server inside
the container to listen on 0.0.0.0 / ::). Pass --loopback to tunnel directly to
127.0.0.1 inside the container for servers that only bind localhost.

Options:
  -l, --list           List TCP ports currently listening inside agy-dev and exit.
  --ip                 Print the container's bridge IP address and exit.
  --lan                Auto-detect the host's primary LAN IPv4 address and bind
                       to it (avoids colliding with Docker's 127.0.0.1:5173).
  --loopback           Tunnel via `docker exec` to 127.0.0.1 inside the container
                       (use when the server did not bind 0.0.0.0).
  --bind ADDR          Host bind address (default: 127.0.0.1).
  --env-file PATH      Use a custom .env file (for multi-project setups).
  -h, --help           Show this help message.

Examples:
  # Forward container port 8000 to host 127.0.0.1:8000
  ./scripts/forward-port.sh 8000

  # Expose Vite (5173) on your LAN IP so phones/laptops can reach it
  ./scripts/forward-port.sh --lan 5173

  # Forward multiple ports at once (and remap container 8080 -> host 9000)
  ./scripts/forward-port.sh 3000 8000 9000:8080

  # Forward a server listening only on 127.0.0.1 inside the container
  ./scripts/forward-port.sh --loopback 8000

  # See which TCP ports are currently listening inside agy-dev
  ./scripts/forward-port.sh --list
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -l|--list)
            LIST_ONLY=true
            shift
            ;;
        --ip)
            IP_ONLY=true
            shift
            ;;
        --lan)
            LAN_MODE=true
            shift
            ;;
        --loopback)
            LOOPBACK_MODE=true
            shift
            ;;
        --bind)
            BIND_ADDR="${2:?--bind requires an address}"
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
        -*)
            echo "Unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
        *)
            PORTS+=("$1")
            shift
            ;;
    esac
done

if [[ "${LIST_ONLY}" == false && "${IP_ONLY}" == false && ${#PORTS[@]} -eq 0 ]]; then
    usage >&2
    exit 1
fi

cd "${PROJECT_ROOT}"

COMPOSE_CMD=(docker compose)
if [[ -n "${ENV_FILE}" ]]; then
    COMPOSE_CMD+=(--env-file "${ENV_FILE}")
fi

CONTAINER_ID="$("${COMPOSE_CMD[@]}" ps -q --status running agy-dev | head -n 1)"
if [[ -z "${CONTAINER_ID}" ]]; then
    echo "ERROR: agy-dev is not running. Start it first with ./scripts/start-daemon.sh" >&2
    exit 1
fi

CONTAINER_IP="$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "${CONTAINER_ID}")"

if [[ "${IP_ONLY}" == true ]]; then
    echo "${CONTAINER_IP}"
    exit 0
fi

if [[ "${LIST_ONLY}" == true ]]; then
    echo "Container ID: ${CONTAINER_ID:0:12}"
    echo "Container IP: ${CONTAINER_IP}"
    echo ""
    echo "Listening TCP ports inside agy-dev:"
    docker exec "${CONTAINER_ID}" ss -tlnp
    exit 0
fi

if [[ "${LAN_MODE}" == true ]]; then
    LAN_IP="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src") {print $(i+1); exit}}' || true)"
    if [[ -z "${LAN_IP}" ]]; then
        LAN_IP="$(ip -4 -o addr show scope global 2>/dev/null | awk '!/docker|br-|veth/ {split($4,a,"/"); print a[1]; exit}' || true)"
    fi
    if [[ -z "${LAN_IP}" ]]; then
        echo "ERROR: Could not auto-detect LAN IPv4 address. Pass --bind <LAN_IP> explicitly." >&2
        exit 1
    fi
    BIND_ADDR="${LAN_IP}"
fi

if [[ -z "${CONTAINER_IP}" && "${LOOPBACK_MODE}" == false ]]; then
    echo "ERROR: Could not determine container IP (is agy-dev using host networking?)." >&2
    exit 1
fi

# Validate port specs up front
PARSED_LOCAL=()
PARSED_REMOTE=()
for spec in "${PORTS[@]}"; do
    if [[ "${spec}" =~ ^([0-9]+):([0-9]+)$ ]]; then
        local_p="${BASH_REMATCH[1]}"
        remote_p="${BASH_REMATCH[2]}"
    elif [[ "${spec}" =~ ^([0-9]+)$ ]]; then
        local_p="${BASH_REMATCH[1]}"
        remote_p="${BASH_REMATCH[1]}"
    else
        echo "ERROR: Invalid port specification '${spec}'. Use PORT or LOCAL_PORT:CONTAINER_PORT." >&2
        exit 1
    fi

    if (( local_p < 1 || local_p > 65535 || remote_p < 1 || remote_p > 65535 )); then
        echo "ERROR: Port out of range (1-65535): '${spec}'" >&2
        exit 1
    fi
    PARSED_LOCAL+=("${local_p}")
    PARSED_REMOTE+=("${remote_p}")
done

# Helpful hint if a requested port is bound only to 127.0.0.1 in bridge mode
if [[ "${LOOPBACK_MODE}" == false ]]; then
    SS_OUT="$(docker exec "${CONTAINER_ID}" ss -tln 2>/dev/null || true)"
    for remote_p in "${PARSED_REMOTE[@]}"; do
        if grep -qE "(127\.0\.0\.1|\[::1\]):${remote_p}[[:space:]]" <<< "${SS_OUT}" \
           && ! grep -qE "(0\.0\.0\.0|\*|\[::\]):${remote_p}[[:space:]]" <<< "${SS_OUT}"; then
            echo "Note: container port ${remote_p} is currently listening only on 127.0.0.1." >&2
            echo "      Bind the server to 0.0.0.0, or re-run with --loopback." >&2
        fi
    done
fi

PIDS=()
cleanup() {
    if [[ ${#PIDS[@]} -gt 0 ]]; then
        for pid in "${PIDS[@]}"; do
            kill "${pid}" 2>/dev/null || true
        done
    fi
    wait 2>/dev/null || true
}
trap cleanup EXIT INT TERM

start_bridge_forwarder() {
    local local_p="$1"
    local remote_p="$2"

    if command -v socat >/dev/null 2>&1; then
        socat "TCP-LISTEN:${local_p},bind=${BIND_ADDR},reuseaddr,fork" \
              "TCP:${CONTAINER_IP}:${remote_p}" &
        PIDS+=($!)
    elif command -v python3 >/dev/null 2>&1; then
        python3 - "${BIND_ADDR}" "${local_p}" "${CONTAINER_IP}" "${remote_p}" <<'PY' &
import asyncio, sys

bind_addr, local_port, dst_host, dst_port = sys.argv[1], int(sys.argv[2]), sys.argv[3], int(sys.argv[4])

async def pipe(reader: asyncio.StreamReader, writer: asyncio.StreamWriter):
    try:
        while data := await reader.read(65536):
            writer.write(data)
            await writer.drain()
    except (ConnectionError, asyncio.CancelledError):
        pass
    finally:
        try:
            writer.close()
        except Exception:
            pass

async def handle(client_r: asyncio.StreamReader, client_w: asyncio.StreamWriter):
    try:
        remote_r, remote_w = await asyncio.open_connection(dst_host, dst_port)
    except Exception:
        client_w.close()
        return
    await asyncio.gather(pipe(client_r, remote_w), pipe(remote_r, client_w))

async def main():
    server = await asyncio.start_server(handle, bind_addr, local_port, reuse_address=True)
    async with server:
        await server.serve_forever()

asyncio.run(main())
PY
        PIDS+=($!)
    else
        echo "ERROR: Neither socat nor python3 is installed on the host." >&2
        exit 1
    fi
}

start_loopback_forwarder() {
    local local_p="$1"
    local remote_p="$2"

    if ! command -v python3 >/dev/null 2>&1; then
        echo "ERROR: --loopback mode requires python3 on the host." >&2
        exit 1
    fi

    python3 - "${BIND_ADDR}" "${local_p}" "${CONTAINER_ID}" "${remote_p}" <<'PY' &
import asyncio, sys

bind_addr, local_port, container_id, remote_port = sys.argv[1], int(sys.argv[2]), sys.argv[3], int(sys.argv[4])

CONTAINER_PY = f"""
import asyncio, os, sys

async def main():
    loop = asyncio.get_running_loop()
    r, w = await asyncio.open_connection("127.0.0.1", {remote_port})
    stdin_r = asyncio.StreamReader()
    await loop.connect_read_pipe(lambda: asyncio.StreamReaderProtocol(stdin_r), sys.stdin.buffer)

    async def in_to_sock():
        try:
            while data := await stdin_r.read(65536):
                w.write(data)
                await w.drain()
        except Exception:
            pass
        finally:
            try:
                w.write_eof()
            except Exception:
                w.close()

    async def sock_to_out():
        out = sys.stdout.buffer
        try:
            while data := await r.read(65536):
                out.write(data)
                out.flush()
        except Exception:
            pass

    t_in = asyncio.create_task(in_to_sock())
    t_out = asyncio.create_task(sock_to_out())
    await t_out
    t_in.cancel()
    try:
        await t_in
    except asyncio.CancelledError:
        pass

asyncio.run(main())
"""

async def pipe_r_to_w(reader, writer):
    try:
        while data := await reader.read(65536):
            writer.write(data)
            await writer.drain()
    except (ConnectionError, BrokenPipeError, asyncio.CancelledError):
        pass
    finally:
        try:
            writer.close()
        except Exception:
            pass

async def handle(client_r, client_w):
    proc = await asyncio.create_subprocess_exec(
        "docker", "exec", "-i", container_id, "python3", "-c", CONTAINER_PY,
        stdin=asyncio.subprocess.PIPE,
        stdout=asyncio.subprocess.PIPE,
        stderr=asyncio.subprocess.DEVNULL,
    )
    try:
        await asyncio.gather(
            pipe_r_to_w(client_r, proc.stdin),
            pipe_r_to_w(proc.stdout, client_w),
        )
    finally:
        if proc.returncode is None:
            proc.terminate()
            await proc.wait()

async def main():
    server = await asyncio.start_server(handle, bind_addr, local_port, reuse_address=True)
    async with server:
        await server.serve_forever()

asyncio.run(main())
PY
    PIDS+=($!)
}

for i in "${!PARSED_LOCAL[@]}"; do
    lp="${PARSED_LOCAL[$i]}"
    rp="${PARSED_REMOTE[$i]}"
    if [[ "${LOOPBACK_MODE}" == true ]]; then
        echo "==> Forwarding ${BIND_ADDR}:${lp} -> container 127.0.0.1:${rp} (via docker exec)"
        start_loopback_forwarder "${lp}" "${rp}"
    else
        echo "==> Forwarding ${BIND_ADDR}:${lp} -> ${CONTAINER_IP}:${rp}"
        start_bridge_forwarder "${lp}" "${rp}"
    fi
done

echo "==> Press Ctrl+C to stop forwarding."
wait -n "${PIDS[@]}"
