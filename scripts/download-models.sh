#!/usr/bin/env bash
# Compatibility wrapper. New automation should call scripts/model-assets.py directly.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

echo "Installing pinned, verified ASR model assets..."
uv run scripts/model-assets.py acquire nemotron-mlx-8bit
uv run scripts/model-assets.py acquire parakeet-tdt-0.6b-v3-mlx-8bit
