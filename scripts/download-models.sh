#!/usr/bin/env bash
# Download the local models needed by LiveCaption (about 3.6 GB in total).
# Safe to re-run: complete files are skipped and interrupted downloads resume.
# Run from any directory:
#   ./scripts/download-models.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

download() {
    local python="$1" repo_id="$2" local_dir="$3"
    echo "Downloading $repo_id ..."
    "$python" -I -c '
import sys
from huggingface_hub import snapshot_download
snapshot_download(repo_id=sys.argv[1], local_dir=sys.argv[2])
' "$repo_id" "$local_dir"
}

download "$ROOT/experiments/mlx/.venv/bin/python" \
    "mlx-community/nemotron-3.5-asr-streaming-0.6b-8bit" \
    "$ROOT/experiments/mlx/nemotron-mlx-8bit"
download "$ROOT/.venv/bin/python" \
    "Qwen/Qwen3-ASR-0.6B" \
    "$ROOT/models/Qwen3-ASR-0.6B"
download "$ROOT/experiments/mlx/.venv/bin/python" \
    "mlx-community/Hy-MT2-1.8B-4bit" \
    "$ROOT/models/Hy-MT2-1.8B-4bit"

echo "Done."
