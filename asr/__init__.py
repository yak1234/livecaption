"""Backend-independent automatic speech recognition infrastructure."""

from .backend import ASRBackend
from .catalog import BackendCatalog, BackendSpec, load_catalog
from .types import Sentence, Token, TranscriptResult
from .version import CONTRACT_VERSION

__all__ = [
    "ASRBackend",
    "BackendCatalog",
    "BackendSpec",
    "CONTRACT_VERSION",
    "Sentence",
    "Token",
    "TranscriptResult",
    "load_catalog",
]
