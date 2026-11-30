#!/usr/bin/env python3
"""Convenience launcher for the LiveCaption sidecars.

The Swift app normally spawns these automatically, but this script is useful
for local testing or for running the pipeline without the GUI.

Examples:
    python main.py --asr --backend nemotron-mlx
    python main.py --asr --backend qwen --translate
"""
import argparse
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent


def run(asr: bool, translate: bool, backend: str) -> int:
    procs: list[subprocess.Popen] = []
    try:
        if asr:
            cmd = [sys.executable, str(ROOT / "sidecar.py"), "--backend", backend]
            print("Starting ASR sidecar:", " ".join(cmd))
            procs.append(subprocess.Popen(cmd, cwd=ROOT))
        if translate:
            mlx_python = ROOT / "experiments" / "mlx" / ".venv" / "bin" / "python"
            cmd = [str(mlx_python), str(ROOT / "translate_sidecar.py")]
            print("Starting translation sidecar:", " ".join(cmd))
            procs.append(subprocess.Popen(cmd, cwd=ROOT))
        if not procs:
            print("Nothing to run; use --asr and/or --translate")
            return 1

        # Wait until all children exit.
        while procs:
            for p in list(procs):
                ret = p.poll()
                if ret is not None:
                    print(f"Sidecar exited with code {ret}")
                    procs.remove(p)
                    if ret != 0:
                        return ret
    except KeyboardInterrupt:
        print("\nShutting down sidecars...")
    finally:
        for p in procs:
            p.terminate()
            try:
                p.wait(timeout=5)
            except subprocess.TimeoutExpired:
                p.kill()
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description="Launch LiveCaption sidecars")
    ap.add_argument("--asr", action="store_true", help="start the ASR sidecar")
    ap.add_argument("--translate", action="store_true", help="start the translation sidecar")
    ap.add_argument(
        "--backend",
        default="nemotron-mlx",
        choices=["nemotron-mlx", "qwen"],
        help="ASR backend to use",
    )
    args = ap.parse_args()
    return run(args.asr, args.translate, args.backend)


if __name__ == "__main__":
    raise SystemExit(main())
