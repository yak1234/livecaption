#!/usr/bin/env python3
"""Launch every packaged ASR backend with network access disabled and verify ready metadata."""

from __future__ import annotations

import argparse
import json
import os
import socket
import subprocess
import time
from pathlib import Path


def free_port() -> int:
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]


def smoke_backend(runtime: Path, backend: dict[str, object], contract_version: int) -> dict[str, object]:
    port = free_port()
    environment = dict(os.environ)
    environment.update({
        "LIVECAPTION_PACKAGED": "1",
        "HF_HUB_OFFLINE": "1",
        "TRANSFORMERS_OFFLINE": "1",
        "PYTHONNOUSERSITE": "1",
        "PYTHONDONTWRITEBYTECODE": "1",
        "PYTHONPATH": str(runtime / "experiments/mlx/.venv/lib/python3.12/site-packages"),
    })
    process = subprocess.Popen([
        str(runtime / "python/bin/python3.12"), "sidecar.py",
        "--catalog", "config/asr-backends.json", "--backend", str(backend["id"]),
        "--port", str(port),
    ], cwd=runtime, env=environment, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
       text=True)
    output = ""
    started = time.monotonic()
    try:
        while time.monotonic() - started < 90:
            if process.poll() is not None:
                output += process.stdout.read() if process.stdout else ""
                raise RuntimeError(f"{backend['id']} exited before ready:\n{output}")
            try:
                with socket.create_connection(("127.0.0.1", port), timeout=0.5) as client:
                    line = client.makefile("r", encoding="utf-8").readline()
                    message = json.loads(line)
                    if message.get("type") != "ready":
                        raise RuntimeError(f"unexpected first message: {message}")
                    if message.get("backend") != backend["id"]:
                        raise RuntimeError(f"ready backend mismatch: {message}")
                    if message.get("contractVersion") != contract_version:
                        raise RuntimeError(f"ready contract mismatch: {message}")
                    return {
                        "backend": backend["id"],
                        "readySeconds": round(time.monotonic() - started, 3),
                        "protocolVersion": message.get("protocolVersion"),
                        "contractVersion": message.get("contractVersion"),
                    }
            except (ConnectionRefusedError, ConnectionResetError, TimeoutError, OSError):
                time.sleep(0.1)
        raise RuntimeError(f"{backend['id']} did not become ready within 90 seconds")
    finally:
        process.terminate()
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            process.kill()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", type=Path, required=True)
    args = parser.parse_args()
    runtime = args.app.resolve() / "Contents/Resources/livecaption"
    catalog = json.loads((runtime / "config/asr-backends.json").read_text())
    results = [
        smoke_backend(runtime, backend, catalog["contractVersion"])
        for backend in catalog["backends"]
    ]
    print(json.dumps({"offline": True, "results": results}, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
