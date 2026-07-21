"""Normalized ASR domain types shared by every model adapter."""

from __future__ import annotations

from dataclasses import dataclass, field
from math import isfinite


@dataclass(frozen=True, slots=True)
class Token:
    text: str
    start: float
    end: float

    def __post_init__(self) -> None:
        if not self.text:
            raise ValueError("token text must not be empty")
        if not isfinite(self.start) or not isfinite(self.end):
            raise ValueError("token timestamps must be finite")
        if self.start < 0:
            raise ValueError("token start must be non-negative")
        if self.end < self.start:
            raise ValueError("token end must not precede token start")


@dataclass(frozen=True, slots=True)
class Sentence:
    text: str
    tokens: tuple[Token, ...] = field(default_factory=tuple)

    def __post_init__(self) -> None:
        object.__setattr__(self, "tokens", tuple(self.tokens))
        for previous, current in zip(self.tokens, self.tokens[1:]):
            if current.start < previous.start:
                raise ValueError("sentence tokens must be ordered by start time")


@dataclass(frozen=True, slots=True)
class TranscriptResult:
    text: str
    detected_language: str | None = None
    sentences: tuple[Sentence, ...] = field(default_factory=tuple)

    def __post_init__(self) -> None:
        object.__setattr__(self, "sentences", tuple(self.sentences))

    @property
    def tokens(self) -> tuple[Token, ...]:
        return tuple(token for sentence in self.sentences for token in sentence.tokens)
