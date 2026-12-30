#!/usr/bin/env python3
"""Socket-activated host broker for Punktfunk air-gapped E2E runs.

Installed by punktfunk/e2e-setup.sh to ~/.local/libexec/punktfunk-e2e/broker.py
(outside ~/src so the agy-dev container cannot modify the running broker).

Protocol (matching scripts/fork/e2e-rig/trigger.sh):
  - Reads one JSON line on stdin (max 4096 bytes):
      {"profile": "release"|"debug", "scenarios": ["02-webrtc-nat-failover", ...]}
  - Streams container stdout/stderr to stdout.
  - Prints a final line: __PF_E2E_EXIT__:<code>
"""

import datetime
import json
import os
import pathlib
import shutil
import subprocess
import sys

HOME = pathlib.Path.home()
REPO = pathlib.Path(os.environ.get("PF_E2E_REPO", str(HOME / "src" / "punktfunk-agy"))).expanduser()
CLIENT_WEB = pathlib.Path(os.environ.get("PF_E2E_CLIENT_WEB", str(HOME / "src" / "client-web-agy"))).expanduser()
BUILD_CACHE = pathlib.Path(os.environ.get("PF_E2E_BUILD_CACHE", str(HOME / ".cache" / "punktfunk-build"))).expanduser()
IMAGE = os.environ.get("PF_E2E_IMAGE", "pf-e2e-rig")
TIMEOUT_SECS = int(os.environ.get("PF_E2E_TIMEOUT_SECS", "600"))

ALLOWED_PROFILES = {"debug", "release"}
ALL_UNPRIVILEGED = [
    "01-thin-link",
    "02-webrtc-nat-failover",
    "03-clipboard",
    "04-unowned-door-unlock",
    "05-remote-sessions",
]
ALLOWED_SCENARIOS = set(ALL_UNPRIVILEGED) | {"all-unprivileged"}


def fail(msg: str, code: int = 2) -> None:
    print(f"[broker] ERROR: {msg}", flush=True)
    print(f"__PF_E2E_EXIT__:{code}", flush=True)
    sys.exit(0)


def pick_engine() -> str:
    env = os.environ.get("PF_E2E_ENGINE", "").strip()
    if env in {"podman", "docker"}:
        if shutil.which(env):
            return env
        fail(f"PF_E2E_ENGINE={env} not found on PATH")
    if shutil.which("podman"):
        return "podman"
    if shutil.which("docker"):
        return "docker"
    fail("neither podman nor docker found on PATH")
    raise AssertionError("unreachable")


def pick_bin_dir(profile: str) -> pathlib.Path:
    if profile == "release":
        candidates = [
            BUILD_CACHE / "build" / "punktfunk" / "src" / "target" / "release",
            REPO / "target" / "release",
        ]
    else:
        candidates = [
            REPO / "target" / "debug",
            BUILD_CACHE / "build" / "punktfunk" / "src" / "target" / "release",
            REPO / "target" / "release",
        ]
    for cand in candidates:
        if (cand / "punktfunk-host").is_file():
            return cand
    fail(f"no compiled punktfunk-host found for profile={profile} (checked: {[str(c) for c in candidates]})")
    raise AssertionError("unreachable")


def main() -> None:
    raw = sys.stdin.buffer.read(4096)
    if not raw:
        fail("empty request")
    try:
        req = json.loads(raw.decode("utf-8").splitlines()[0])
    except Exception as exc:
        fail(f"invalid JSON request: {exc}")

    if not isinstance(req, dict):
        fail("request must be a JSON object")

    profile = req.get("profile", "release")
    if profile not in ALLOWED_PROFILES:
        fail(f"disallowed profile: {profile!r}")

    scenarios = req.get("scenarios", ["02-webrtc-nat-failover"])
    if not isinstance(scenarios, list) or not scenarios:
        fail("scenarios must be a non-empty list")
    expanded: list[str] = []
    for item in scenarios:
        if not isinstance(item, str) or item not in ALLOWED_SCENARIOS:
            fail(f"disallowed scenario: {item!r}")
        if item == "all-unprivileged":
            for s in ALL_UNPRIVILEGED:
                if s not in expanded:
                    expanded.append(s)
        elif item not in expanded:
            expanded.append(item)

    engine = pick_engine()
    bin_dir = pick_bin_dir(profile)
    cws_bin = CLIENT_WEB / "server" / "target" / "release" / "punktfunk-client-web-server"
    cws_dist = CLIENT_WEB / "apps" / "web" / "dist"
    if not cws_bin.is_file():
        fail(f"missing client-web-server binary: {cws_bin}")
    if not (cws_dist / "index.html").is_file():
        fail(f"missing client-web dist/: {cws_dist}")

    run_id = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%d-%H%M%S")
    out_root = REPO / "target-e2e"
    out_dir = out_root / run_id
    out_dir.mkdir(parents=True, exist_ok=True)
    latest = out_root / "latest"
    tmp_link = out_root / f".latest-{os.getpid()}"
    tmp_link.symlink_to(run_id)
    tmp_link.replace(latest)

    cmd = [
        engine,
        "run",
        "--rm",
        "--cap-drop=ALL",
        "--cap-add=NET_ADMIN",
        "--cap-add=SYS_ADMIN",
        "--cap-add=NET_RAW",
        "--security-opt",
        "no-new-privileges:true",
        "--security-opt",
        "systempaths=unconfined",
        "--network",
        "none",
        "--shm-size=1g",
        "-v",
        f"{REPO}:/repo:ro",
        "-v",
        f"{bin_dir}:/bins:ro",
        "-v",
        f"{cws_bin}:/cws/punktfunk-client-web-server:ro",
        "-v",
        f"{cws_dist}:/cws/dist:ro",
        "-v",
        f"{out_dir}:/out",
        "-e",
        "PF_E2E_REPO=/repo",
        "-e",
        "PF_E2E_BIN=/bins",
        "-e",
        "PF_E2E_OUT=/out",
        "-e",
        "PF_E2E_MODE=netns",
        "-e",
        "PF_CLIENT_WEB_SERVER_BIN=/cws/punktfunk-client-web-server",
        "-e",
        "PF_CLIENT_WEB_DIST=/cws/dist",
        "-e",
        f"RUST_LOG={os.environ.get('RUST_LOG', 'info')}",
        IMAGE,
        "bash",
        "/repo/scripts/fork/e2e-rig/rig.sh",
        *expanded,
    ]

    print(
        f"[broker] engine={engine} profile={profile} bins={bin_dir} scenarios={expanded} out={out_dir}",
        flush=True,
    )
    try:
        proc = subprocess.run(cmd, timeout=TIMEOUT_SECS)
        rc = proc.returncode
    except subprocess.TimeoutExpired:
        print(f"[broker] ERROR: timed out after {TIMEOUT_SECS}s", flush=True)
        rc = 124

    print(f"__PF_E2E_EXIT__:{rc}", flush=True)


if __name__ == "__main__":
    main()
