"""
Live-caption ASR sidecar.

Listens on a local TCP socket. The Swift app streams raw 16 kHz mono int16 PCM
into the socket; this process maintains a rolling utterance buffer, transcribes
it with Qwen3-ASR-0.6B on Apple MPS, and emits newline-delimited JSON captions
back over the same socket.

Pseudo-streaming strategy (the model itself cannot stream on MPS):
  - Energy-based voice activity detection segments audio into utterances.
  - While speech is ongoing, the current utterance is re-transcribed every `hop`
    seconds and emitted as an "interim" caption (the live line updates in place).
  - After `silence_hang` seconds of trailing silence, the utterance is finalized:
    transcribed once more, emitted as "final", and the buffer resets for the next
    sentence. A long utterance is force-finalized at `max_window`.

Bounded-chunk output (Nemotron): the model returns tokens with timestamps, so we
cut the stream into bounded chunks on the timeline (sentence-end punctuation, else
a comma/pause once past a soft length, else a hard length cap) and tag each with a
running `seq`. This keeps units short and aligned even in fast, unpunctuated
speech (which the model emits as one 15s+ "sentence"). The in-progress chunk is
sent as a "caption" with the next seq; when it commits it becomes a "final" with
that seq, so the app can pair each source chunk with its translation by seq.

Protocol (server -> client), one JSON object per line:
  {"type": "ready"}
  {"type": "caption", "seq": 4, "pending": "...", "lang": "fr-FR"}  # in-progress sentence
  {"type": "final",   "seq": 3, "text": "...",    "lang": "fr-FR"}  # completed sentence
"""

import argparse
import json
import os
import socket
import threading
import time

import numpy as np  # available in both the Qwen (torch) and MLX venvs

SAMPLE_RATE = 16000
FRAME = 480  # 30 ms at 16 kHz, used for energy/VAD framing
SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))


def trailing_silence(seg: np.ndarray, rms_thr: float):
    """Return (trailing_silence_seconds, has_speech) for a float32 segment."""
    n = len(seg) // FRAME
    if n == 0:
        return 0.0, False
    frames = seg[: n * FRAME].reshape(n, FRAME)
    rms = np.sqrt((frames.astype(np.float32) ** 2).mean(axis=1))
    voiced = rms > rms_thr
    has_speech = bool(voiced.any())
    sil_frames = 0
    for v in voiced[::-1]:
        if v:
            break
        sil_frames += 1
    return sil_frames * FRAME / SAMPLE_RATE, has_speech


class AudioBuffer:
    """Thread-safe inbox of float32 samples. The reader thread appends; the
    processing loop drains everything new on each pass and manages its own
    sliding window."""

    def __init__(self):
        self._lock = threading.Lock()
        self._chunks = []

    def append_pcm16(self, raw: bytes):
        if not raw:
            return
        samples = np.frombuffer(raw, dtype=np.int16).astype(np.float32) / 32768.0
        with self._lock:
            self._chunks.append(samples)

    def drain(self) -> np.ndarray:
        with self._lock:
            if not self._chunks:
                return np.zeros(0, dtype=np.float32)
            out = np.concatenate(self._chunks)
            self._chunks = []
            return out


class QwenBackend:
    """Qwen3-ASR-0.6B on Apple MPS via the qwen_asr / transformers stack.
    Multilingual (52 langs); language is a full name like "French" or None=auto."""

    def __init__(self, model_path, language):
        # MPS fallback must be set before torch is imported.
        os.environ.setdefault("PYTORCH_ENABLE_MPS_FALLBACK", "1")
        import torch
        from qwen_asr import Qwen3ASRModel

        self.language = language
        path = model_path or self._default_model()
        print(f"[sidecar] [qwen] loading {path} ...", flush=True)
        t0 = time.time()
        self.model = Qwen3ASRModel.from_pretrained(
            path, dtype=torch.bfloat16, device_map="mps", max_new_tokens=256
        )
        print(f"[sidecar] [qwen] loaded in {time.time() - t0:.1f}s, warming up ...", flush=True)
        self.transcribe(np.zeros(SAMPLE_RATE // 2, dtype=np.float32))
        print("[sidecar] warm and ready", flush=True)

    @staticmethod
    def _default_model():
        env = os.environ.get("QWEN_ASR_MODEL")
        if env:
            return env
        local = os.path.join(SCRIPT_DIR, "models", "Qwen3-ASR-0.6B")
        return local if os.path.isdir(local) else "Qwen/Qwen3-ASR-0.6B"

    def transcribe(self, audio: np.ndarray):
        results = self.model.transcribe(audio=(audio, SAMPLE_RATE), language=self.language)
        r = results[0]
        # Qwen has no sentence/timestamp output; segmentation falls back to the
        # VAD window (sentences=None).
        return r.text.strip(), r.language, None


class NemotronMLXBackend:
    """Nemotron 3.5 ASR streaming (0.6B) on the Apple GPU via mlx-audio.
    Multilingual (40 locales), punctuation + auto language tag. ~50x realtime.
    `language` is a prompt key like "auto", "en-US", "fr-FR" (None -> "auto")."""

    def __init__(self, model_path, language):
        import mlx.core as mx
        from mlx_audio.stt import load

        self._mx = mx
        self.language = language or "auto"
        path = model_path or self._default_model()
        print(f"[sidecar] [nemotron-mlx] loading {path} ...", flush=True)
        t0 = time.time()
        self.model = load(path)
        print(f"[sidecar] [nemotron-mlx] loaded in {time.time() - t0:.1f}s, warming up ...",
              flush=True)
        self.transcribe(np.zeros(SAMPLE_RATE // 2, dtype=np.float32))
        print("[sidecar] warm and ready", flush=True)

    @staticmethod
    def _default_model():
        env = os.environ.get("NEMOTRON_MLX_MODEL")
        if env:
            return env
        local = os.path.join(SCRIPT_DIR, "experiments", "mlx", "nemotron-mlx-8bit")
        return local if os.path.isdir(local) else "mlx-community/nemotron-3.5-asr-streaming-0.6b-8bit"

    def transcribe(self, audio: np.ndarray):
        arr = self._mx.array(audio.astype(np.float32))
        res = self.model.generate(arr, language=self.language)
        # Flat token list with timestamps (seconds) relative to this audio. Token
        # .text keeps its leading space, so "".join(...) reconstructs the text.
        toks = [(tk.text, float(tk.start), float(tk.end))
                for s in res.sentences for tk in s.tokens]
        return res.text.strip(), self.language, toks


def make_backend(name, model_path, language):
    if name == "qwen":
        return QwenBackend(model_path, language)
    return NemotronMLXBackend(model_path, language)


_SENT_END = ".?!؟。！？…"
_CLAUSE = ",،;؛:"


def split_chunks(tokens, finalize, soft, hard, pause, commit_until):
    """Break a token list (each (text, start, end), times in seconds) into bounded
    chunks on the timeline. Cut preference: sentence-end punctuation -> comma/clause
    OR pause once past `soft` -> a hard length cap. Cuts only land on WORD boundaries
    (a new word's token starts with a space), and a chunk is only committed if its
    end is at/before `commit_until` (the stable region, behind the live edge) -- this
    avoids committing a half-spoken word that the next pass re-transcribes.

    Returns (committed_chunks [(text,start,end)], pending_text). On `finalize`
    everything is committed (commit_until is ignored)."""
    chunks = []
    n = len(tokens)
    start_i = 0

    def is_word_end(i):
        # A word ends at token i if the next token begins a new word (leading space).
        return i == n - 1 or tokens[i + 1][0][:1] == " "

    for i in range(n):
        txt, _, t_end = tokens[i]
        chunk_dur = t_end - tokens[start_i][1]
        is_last = i == n - 1
        gap_next = (tokens[i + 1][1] - t_end) if i + 1 < n else 999.0

        strong = any(c in txt for c in _SENT_END)
        clause = any(c in txt for c in _CLAUSE)
        want_cut = (strong
                    or chunk_dur >= hard
                    or (chunk_dur >= soft and (clause or gap_next >= pause)))

        if want_cut and not is_last and is_word_end(i):
            if not finalize and t_end > commit_until:
                break                      # rest is too close to the live edge
            seg = tokens[start_i:i + 1]
            text = "".join(x[0] for x in seg).strip()
            if text:
                chunks.append((text, seg[0][1], seg[-1][2]))
            start_i = i + 1

    tail = tokens[start_i:]
    pending = "".join(x[0] for x in tail).strip()
    if finalize and pending:
        chunks.append((pending, tail[0][1], tail[-1][2]))
        pending = ""
    return chunks, pending


def handle_client(conn: socket.socket, transcriber, args):
    """Serve one connected Swift client until it disconnects."""
    buf = AudioBuffer()
    stop = threading.Event()

    def reader():
        conn.settimeout(1.0)
        while not stop.is_set():
            try:
                data = conn.recv(65536)
            except socket.timeout:
                continue
            except OSError:
                break
            if not data:
                break
            buf.append_pcm16(data)
        stop.set()

    rt = threading.Thread(target=reader, daemon=True)
    rt.start()

    def send(obj):
        try:
            conn.sendall((json.dumps(obj, ensure_ascii=False) + "\n").encode("utf-8"))
        except OSError:
            stop.set()

    send({"type": "ready"})

    # Bounded-chunk streaming state. The full utterance audio is kept (never
    # trimmed mid-stream) so the model always has left-context and never drops a
    # word at a seam; we track how much has been committed by timestamp instead.
    win = np.zeros(0, dtype=np.float32)  # current utterance audio
    seq = 0                  # next chunk id to assign
    committed_end = 0.0      # window-time (s) already committed as chunks
    last_pending = ""        # last in-progress chunk text sent
    last_interim_at = 0.0    # window-seconds at the last interim pass

    while not stop.is_set():
        time.sleep(args.hop)
        new = buf.drain()
        if len(new):
            win = np.concatenate((win, new))
        if len(win) < int(0.3 * SAMPLE_RATE):
            continue

        sil, has_speech = trailing_silence(win, args.silence_rms)
        if not has_speech:
            win = np.zeros(0, dtype=np.float32)
            committed_end = 0.0
            last_pending = ""
            continue

        dur = len(win) / SAMPLE_RATE
        finalize = sil >= args.silence_hang or dur >= args.max_window
        do_interim = (not finalize) and args.interim_every > 0 and \
            (dur - last_interim_at) >= args.interim_every
        if not (finalize or do_interim):
            continue

        try:
            text, lang, tokens = transcriber.transcribe(win)
        except Exception as exc:  # keep the session alive on a transient error
            print(f"[sidecar] transcribe error: {exc}", flush=True)
            continue

        # Fallback for backends without token timestamps (e.g. Qwen): treat the
        # whole window as one unit, committed on a pause/cap.
        if tokens is None:
            if finalize:
                if text:
                    send({"type": "final", "seq": seq, "text": text, "lang": lang})
                    seq += 1
                win = np.zeros(0, dtype=np.float32)
                committed_end = 0.0
                last_pending = ""
                last_interim_at = 0.0
            else:
                last_interim_at = dur
                if text and text != last_pending:
                    send({"type": "caption", "seq": seq, "pending": text, "lang": lang})
                    last_pending = text
            continue

        last_interim_at = dur
        # Consider only audio not yet committed (small back-tolerance so a token
        # whose timestamp drifts slightly across passes isn't skipped/lost).
        base = 0
        while base < len(tokens) and tokens[base][1] < committed_end - 0.05:
            base += 1
        uncommitted = tokens[base:]

        commit_until = dur - args.commit_lag   # only commit text behind the live edge
        chunks, pending_text = split_chunks(
            uncommitted, finalize, args.chunk_soft, args.chunk_hard, args.pause, commit_until)

        for ctext, _, cend in chunks:
            send({"type": "final", "seq": seq, "text": ctext, "lang": lang})
            seq += 1
            committed_end = cend

        if finalize:
            win = np.zeros(0, dtype=np.float32)
            committed_end = 0.0
            last_pending = ""
            last_interim_at = 0.0
            continue

        if pending_text and pending_text != last_pending:
            send({"type": "caption", "seq": seq, "pending": pending_text, "lang": lang})
            last_pending = pending_text

    stop.set()
    try:
        conn.close()
    except OSError:
        pass


def main():
    ap = argparse.ArgumentParser(description="Live-caption ASR sidecar")
    ap.add_argument("--backend", default="nemotron-mlx",
                    choices=["nemotron-mlx", "qwen"],
                    help="ASR backend (default nemotron-mlx)")
    ap.add_argument("--model", default=None,
                    help="Model path or HF repo id; auto-resolved if omitted")
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=8765)
    ap.add_argument("--language", default=None,
                    help='Force a language (e.g. "French"); omit for auto-detect')
    ap.add_argument("--hop", type=float, default=0.5,
                    help="Seconds between loop ticks (silence/cap checks)")
    ap.add_argument("--interim-every", type=float, default=0.0,
                    help="Seconds of segment growth between live interim passes "
                         "(0 disables interims; finals only)")
    ap.add_argument("--max-window", type=float, default=10.0,
                    help="Safety cap (s) on the audio window before a forced flush")
    ap.add_argument("--chunk-soft", type=float, default=2.0,
                    help="Chunk length (s) past which a comma/pause becomes a cut")
    ap.add_argument("--chunk-hard", type=float, default=4.0,
                    help="Chunk length (s) at which to force a cut (run-on speech)")
    ap.add_argument("--pause", type=float, default=0.3,
                    help="Inter-token gap (s) that counts as a pause boundary")
    ap.add_argument("--commit-lag", type=float, default=0.5,
                    help="Only commit text this many seconds behind the live edge "
                         "(so half-spoken words aren't committed then re-transcribed)")
    ap.add_argument("--silence-rms", type=float, default=0.012,
                    help="RMS below this counts as silence")
    ap.add_argument("--silence-hang", type=float, default=0.5,
                    help="Trailing silence (s) that finalizes a segment")
    args = ap.parse_args()

    transcriber = make_backend(args.backend, args.model, args.language)

    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind((args.host, args.port))
    srv.listen(1)
    print(f"[sidecar] listening on {args.host}:{args.port}", flush=True)

    while True:
        conn, addr = srv.accept()
        print(f"[sidecar] client connected: {addr}", flush=True)
        conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        handle_client(conn, transcriber, args)
        print("[sidecar] client disconnected", flush=True)


if __name__ == "__main__":
    main()
