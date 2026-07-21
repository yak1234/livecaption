#!/usr/bin/env python3
"""Validate or acquire pinned LiveCaption model assets."""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

PROJECT_ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(PROJECT_ROOT))

from asr.assets import acquire_asset, load_manifests, verify_asset  # noqa: E402


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("command", choices=("status", "verify", "acquire"))
    parser.add_argument("asset", nargs="?")
    parser.add_argument("--project-dir", default=str(PROJECT_ROOT))
    args = parser.parse_args()
    project = Path(args.project_dir).resolve()
    manifests = load_manifests(project / "models/manifests")
    selected = manifests if args.asset is None else {args.asset: manifests[args.asset]}
    report: dict[str, object] = {}
    failed = False
    for asset_id, manifest in selected.items():
        if args.command == "acquire":
            acquire_asset(manifest, project)
        failures = verify_asset(manifest, project)
        available = not failures
        report[asset_id] = {
            "available": available,
            "localPath": manifest.local_path,
            "requiredBytes": manifest.total_bytes,
            "failures": failures,
        }
        if args.command == "verify" and not available:
            failed = True
    print(json.dumps(report, indent=2, sort_keys=True))
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
