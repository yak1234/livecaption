"""Backend-independent live audio buffering, chunking, and socket transport."""

from __future__ import annotations

import json
import socket
import sys
import threading
import time
from dataclasses import dataclass

import numpy as np

from .backend import ASRBackend
from .catalog import BackendSpec
from .version import CONTRACT_VERSION

SAMPLE_RATE = 16_000
FRAME = 480
PROTOCOL_VERSION = 1
RUNTIME_ERROR_PREFIX = "LIVECAPTION_RUNTIME_ERROR "


@dataclass(frozen=True, slots=True)
class OrchestrationSettings:
    hop: float
    interim_every: float
    max_window: float
    chunk_soft: float
    chunk_hard: float
    pause: float
    commit_lag: float
    silence_rms: float = 0.012
    silence_hang: float = 0.5


def trailing_silence(segment: np.ndarray, rms_threshold: float) -> tuple[float, bool]:
    frame_count = len(segment) // FRAME
    if frame_count == 0:
        return 0.0, False
    frames = segment[: frame_count * FRAME].reshape(frame_count, FRAME)
    rms = np.sqrt((frames.astype(np.float32) ** 2).mean(axis=1))
    voiced = rms > rms_threshold
    has_speech = bool(voiced.any())
    silent_frames = 0
    for value in voiced[::-1]:
        if value:
            break
        silent_frames += 1
    return silent_frames * FRAME / SAMPLE_RATE, has_speech


class AudioBuffer:
    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._chunks: list[np.ndarray] = []

    def append_pcm16(self, raw: bytes) -> None:
        if not raw:
            return
        samples = np.frombuffer(raw, dtype=np.int16).astype(np.float32) / 32768.0
        with self._lock:
            self._chunks.append(samples)

    def drain(self) -> np.ndarray:
        with self._lock:
            if not self._chunks:
                return np.zeros(0, dtype=np.float32)
            output = np.concatenate(self._chunks)
            self._chunks = []
            return output


_SENTENCE_END = ".?!؟。！？…"
_CLAUSE_END = ",،;؛:"


def split_chunks(tokens: list[tuple[str, float, float]], finalize: bool,
                 soft: float, hard: float, pause: float,
                 commit_until: float) -> tuple[list[tuple[str, float, float]], str]:
    chunks: list[tuple[str, float, float]] = []
    token_count = len(tokens)
    start_index = 0

    def is_word_end(index: int) -> bool:
        return index == token_count - 1 or tokens[index + 1][0][:1] == " "

    for index, (text, _, token_end) in enumerate(tokens):
        chunk_duration = token_end - tokens[start_index][1]
        is_last = index == token_count - 1
        next_gap = tokens[index + 1][1] - token_end if index + 1 < token_count else 999.0
        strong = any(character in text for character in _SENTENCE_END)
        clause = any(character in text for character in _CLAUSE_END)
        wants_cut = (
            strong
            or chunk_duration >= hard
            or (chunk_duration >= soft and (clause or next_gap >= pause))
        )
        if wants_cut and not is_last and is_word_end(index):
            if not finalize and token_end > commit_until:
                break
            segment = tokens[start_index:index + 1]
            chunk_text = "".join(item[0] for item in segment).strip()
            if chunk_text:
                chunks.append((chunk_text, segment[0][1], segment[-1][2]))
            start_index = index + 1

    tail = tokens[start_index:]
    pending = "".join(item[0] for item in tail).strip()
    if finalize and pending:
        chunks.append((pending, tail[0][1], tail[-1][2]))
        pending = ""
    return chunks, pending


def _runtime_error(backend_id: str, exc: Exception) -> None:
    payload = {
        "type": "runtime_error",
        "backend": backend_id,
        "error": type(exc).__name__,
        "message": str(exc),
    }
    print(RUNTIME_ERROR_PREFIX + json.dumps(payload, ensure_ascii=False),
          file=sys.stderr, flush=True)


def handle_client(connection: socket.socket, backend: ASRBackend,
                  spec: BackendSpec, settings: OrchestrationSettings) -> None:
    """Serve one client using only the normalized ASR backend contract."""
    buffer = AudioBuffer()
    stop = threading.Event()

    def reader() -> None:
        connection.settimeout(1.0)
        while not stop.is_set():
            try:
                data = connection.recv(65_536)
            except socket.timeout:
                continue
            except OSError:
                break
            if not data:
                break
            buffer.append_pcm16(data)
        stop.set()

    threading.Thread(target=reader, daemon=True).start()

    def send(message: dict) -> None:
        try:
            payload = json.dumps(message, ensure_ascii=False) + "\n"
            connection.sendall(payload.encode("utf-8"))
        except OSError:
            stop.set()

    send({
        "type": "ready",
        "protocolVersion": PROTOCOL_VERSION,
        "contractVersion": CONTRACT_VERSION,
        "backend": spec.id,
        "capabilities": spec.capabilities.as_dict(),
    })

    window = np.zeros(0, dtype=np.float32)
    sequence = 0
    committed_end = 0.0
    last_pending = ""
    last_interim_at = 0.0

    while not stop.is_set():
        time.sleep(settings.hop)
        new_audio = buffer.drain()
        if len(new_audio):
            window = np.concatenate((window, new_audio))
        if len(window) < int(0.3 * SAMPLE_RATE):
            continue

        silence, has_speech = trailing_silence(window, settings.silence_rms)
        if not has_speech:
            window = np.zeros(0, dtype=np.float32)
            committed_end = 0.0
            last_pending = ""
            continue

        duration = len(window) / SAMPLE_RATE
        finalize = silence >= settings.silence_hang or duration >= settings.max_window
        interim = (
            not finalize
            and settings.interim_every > 0
            and duration - last_interim_at >= settings.interim_every
        )
        if not (finalize or interim):
            continue

        try:
            result = backend.transcribe(window)
        except Exception as exc:
            _runtime_error(spec.id, exc)
            continue

        language = result.detected_language
        tokens = [(token.text, token.start, token.end) for token in result.tokens]
        if not tokens:
            if finalize:
                if result.text:
                    send({"type": "final", "seq": sequence, "text": result.text,
                          "lang": language})
                    sequence += 1
                window = np.zeros(0, dtype=np.float32)
                committed_end = 0.0
                last_pending = ""
                last_interim_at = 0.0
            else:
                last_interim_at = duration
                if result.text and result.text != last_pending:
                    send({"type": "caption", "seq": sequence, "pending": result.text,
                          "lang": language})
                    last_pending = result.text
            continue

        last_interim_at = duration
        base = 0
        while base < len(tokens) and tokens[base][1] < committed_end - 0.05:
            base += 1
        uncommitted = tokens[base:]
        commit_until = duration - settings.commit_lag
        chunks, pending = split_chunks(
            uncommitted, finalize, settings.chunk_soft, settings.chunk_hard,
            settings.pause, commit_until)
        for text, _, chunk_end in chunks:
            send({"type": "final", "seq": sequence, "text": text, "lang": language})
            sequence += 1
            committed_end = chunk_end

        if finalize:
            window = np.zeros(0, dtype=np.float32)
            committed_end = 0.0
            last_pending = ""
            last_interim_at = 0.0
        elif pending and pending != last_pending:
            send({"type": "caption", "seq": sequence, "pending": pending,
                  "lang": language})
            last_pending = pending

    stop.set()
    try:
        connection.close()
    except OSError:
        pass
