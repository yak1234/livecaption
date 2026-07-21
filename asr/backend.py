"""Versioned protocol implemented by all ASR adapters."""

from __future__ import annotations

from typing import Protocol, runtime_checkable

import numpy as np

from .catalog import BackendSpec
from .types import TranscriptResult

@runtime_checkable
class ASRBackend(Protocol):
    """Narrow model lifecycle isolated from live-caption orchestration."""

    spec: BackendSpec

    def load(self, model_path: str | None, language: str | None) -> None:
        """Load model resources but do not perform inference."""

    def warm_up(self) -> None:
        """Run any one-time compilation or allocation needed before readiness."""

    def transcribe(self, audio: np.ndarray) -> TranscriptResult:
        """Transcribe 16 kHz mono float32 audio into normalized domain types."""

    def close(self) -> None:
        """Release backend-owned resources. Must be safe to call more than once."""
