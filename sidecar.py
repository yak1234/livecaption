"""LiveCaption's backend-neutral local ASR process.

The Swift app streams raw 16 kHz mono int16 PCM over a loopback TCP socket. This
entry point validates the shared backend catalog, constructs one reviewed model
adapter, and delegates buffering and caption emission to the common orchestrator.
"""

from __future__ import annotations

import argparse
import json
import os
import socket
import sys
import traceback

from asr.catalog import BackendSpec, load_catalog
from asr.assets import resolve_installed_asset
from asr.orchestrator import OrchestrationSettings, handle_client
from asr.registry import BackendRegistry

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
DEFAULT_CATALOG = os.path.join(SCRIPT_DIR, "config", "asr-backends.json")
STARTUP_ERROR_PREFIX = "LIVECAPTION_STARTUP_ERROR "


def report_startup_error(stage: str, backend: str, exc: Exception) -> None:
    """Preserve the traceback and emit a final machine-readable diagnostic."""
    traceback.print_exc()
    payload = {
        "type": "startup_error",
        "stage": stage,
        "backend": backend,
        "error": type(exc).__name__,
        "message": str(exc),
    }
    print(STARTUP_ERROR_PREFIX + json.dumps(payload, ensure_ascii=False),
          file=sys.stderr, flush=True)


def settings_for(spec: BackendSpec, args: argparse.Namespace) -> OrchestrationSettings:
    tuning = spec.tuning
    return OrchestrationSettings(
        hop=args.hop if args.hop is not None else tuning.hop,
        interim_every=(args.interim_every if args.interim_every is not None
                       else tuning.interim_every),
        max_window=args.max_window if args.max_window is not None else tuning.max_window,
        chunk_soft=args.chunk_soft if args.chunk_soft is not None else tuning.chunk_soft,
        chunk_hard=args.chunk_hard if args.chunk_hard is not None else tuning.chunk_hard,
        pause=args.pause if args.pause is not None else tuning.pause,
        commit_lag=args.commit_lag if args.commit_lag is not None else tuning.commit_lag,
        silence_rms=args.silence_rms,
        silence_hang=args.silence_hang,
    )


def parser() -> argparse.ArgumentParser:
    result = argparse.ArgumentParser(description="Live-caption ASR sidecar")
    result.add_argument("--backend", default="nemotron-mlx",
                        help="stable backend ID from the shared catalog")
    result.add_argument("--catalog", default=DEFAULT_CATALOG)
    result.add_argument("--model", default=None,
                        help="explicit local model path or development Hub ID")
    result.add_argument("--host", default="127.0.0.1")
    result.add_argument("--port", type=int, default=8765)
    result.add_argument("--language", default=None)
    result.add_argument("--hop", type=float, default=None)
    result.add_argument("--interim-every", type=float, default=None)
    result.add_argument("--max-window", type=float, default=None)
    result.add_argument("--chunk-soft", type=float, default=None)
    result.add_argument("--chunk-hard", type=float, default=None)
    result.add_argument("--pause", type=float, default=None)
    result.add_argument("--commit-lag", type=float, default=None)
    result.add_argument("--silence-rms", type=float, default=0.012)
    result.add_argument("--silence-hang", type=float, default=0.5)
    return result


def main() -> int:
    args = parser().parse_args()
    backend = None
    try:
        catalog = load_catalog(args.catalog)
        registry = BackendRegistry(catalog)
        spec = catalog.backend(args.backend)
        backend = registry.create(args.backend, SCRIPT_DIR)
        model_path = args.model or str(resolve_installed_asset(spec.model_asset, SCRIPT_DIR))
        backend.load(model_path, args.language)
        backend.warm_up()
    except Exception as exc:
        if backend is not None:
            try:
                backend.close()
            except Exception:
                pass
        report_startup_error("loading the speech model", args.backend, exc)
        return 1

    server = None
    try:
        server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        server.bind((args.host, args.port))
        server.listen(1)
    except Exception as exc:
        backend.close()
        report_startup_error("opening the local caption service", args.backend, exc)
        return 1

    print(f"[sidecar] [{spec.id}] listening on {args.host}:{args.port}", flush=True)
    try:
        while True:
            connection, address = server.accept()
            print(f"[sidecar] client connected: {address}", flush=True)
            connection.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            handle_client(connection, backend, spec, settings_for(spec, args))
            print("[sidecar] client disconnected", flush=True)
    except KeyboardInterrupt:
        return 0
    finally:
        if server is not None:
            server.close()
        backend.close()


if __name__ == "__main__":
    raise SystemExit(main())
