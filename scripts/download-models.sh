#!/usr/bin/env bash
# Download the local models needed by LiveCaption.
# Run from the repository root:
#   chmod +x scripts/download-models.sh
#   ./scripts/download-models.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

# ASR: Qwen3-ASR-0.6B (torch backend)
if [ ! -d "$ROOT/models/Qwen3-ASR-0.6B" ]; then
    echo "Downloading Qwen3-ASR-0.6B ..."
    "$ROOT/.venv/bin/python" - <<'PY'
from transformers import AutoModelForCausalLM, AutoTokenizer
import os
root = os.environ.get("ROOT", ".")
name = "Qwen/Qwen3-ASR-0.6B"
path = os.path.join(root, "models", "Qwen3-ASR-0.6B")
AutoTokenizer.from_pretrained(name).save_pretrained(path)
AutoModelForCausalLM.from_pretrained(name).save_pretrained(path)
PY
else
    echo "Qwen3-ASR-0.6B already present; skipping."
fi

# Translation: NLLB-200 distilled 600M
if [ ! -d "$ROOT/models/nllb-200-distilled-600M" ]; then
    echo "Downloading facebook/nllb-200-distilled-600M ..."
    "$ROOT/.venv/bin/python" - <<'PY'
from transformers import AutoModelForSeq2SeqLM, AutoTokenizer
import os
root = os.environ.get("ROOT", ".")
name = "facebook/nllb-200-distilled-600M"
path = os.path.join(root, "models", "nllb-200-distilled-600M")
AutoTokenizer.from_pretrained(name).save_pretrained(path)
AutoModelForSeq2SeqLM.from_pretrained(name).save_pretrained(path)
PY
else
    echo "nllb-200-distilled-600M already present; skipping."
fi

# ASR: Nemotron 3.5 streaming ASR (MLX backend)
if [ ! -d "$ROOT/experiments/mlx/nemotron-mlx-8bit" ]; then
    echo "Downloading mlx-community/nemotron-3.5-asr-streaming-0.6b-8bit ..."
    "$ROOT/experiments/mlx/.venv/bin/python" - <<'PY'
from mlx_audio.stt import load
import os
root = os.environ.get("ROOT", ".")
name = "mlx-community/nemotron-3.5-asr-streaming-0.6b-8bit"
path = os.path.join(root, "experiments", "mlx", "nemotron-mlx-8bit")
# load() caches in ~/.cache/mlx_audio by default; save_pretrained not guaranteed,
# so we use huggingface-cli to materialize the local copy.
os.environ.setdefault("HF_HUB_ENABLE_HF_TRANSFER", "1")
from huggingface_hub import snapshot_download
snapshot_download(repo_id=name, local_dir=path, local_dir_use_symlinks=False)
PY
else
    echo "nemotron-mlx-8bit already present; skipping."
fi

echo "Done."
