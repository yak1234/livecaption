"""Helpers shared by reviewed model adapters."""

from __future__ import annotations

import os
from pathlib import Path
from typing import Any

from asr.types import Sentence, Token, TranscriptResult


def resolve_model_path(explicit: str | None, env_name: str, local: Path,
                       remote: str) -> str:
    candidate = explicit or os.environ.get(env_name)
    if candidate:
        path = Path(candidate).expanduser()
        if ("/" in candidate or candidate.startswith(".")) and not path.exists():
            raise FileNotFoundError(f"Local path not found: {candidate}")
        return str(path) if path.exists() else candidate
    if local.is_dir():
        return str(local)
    if os.environ.get("LIVECAPTION_PACKAGED") == "1":
        raise FileNotFoundError(f"Bundled model not found: {local}")
    return remote


def normalize_aligned_result(result: Any, detected_language: str | None = None) -> TranscriptResult:
    sentences: list[Sentence] = []
    for source_sentence in getattr(result, "sentences", ()):
        tokens: list[Token] = []
        for source_token in getattr(source_sentence, "tokens", ()):
            text = str(getattr(source_token, "text", ""))
            if not text:
                continue
            tokens.append(Token(
                text=text,
                start=float(source_token.start),
                end=float(source_token.end),
            ))
        sentence_text = str(getattr(source_sentence, "text", ""))
        sentences.append(Sentence(text=sentence_text, tokens=tuple(tokens)))
    return TranscriptResult(
        text=str(getattr(result, "text", "")).strip(),
        detected_language=detected_language,
        sentences=tuple(sentences),
    )
