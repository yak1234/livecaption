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

    def create_stream(self, lookahead):
        """Cache-aware session: each audio frame is encoded once, so emitted text
        is final. `lookahead` is the encoder's right context in 80 ms frames."""
        session = self.model.create_streaming_session(language=self.language)
        session.att_context_size = [session.att_context_size[0], lookahead]
        session.reset()
        return session

    @staticmethod
    def drain_stream(session):
        """Decode everything fed so far. step() can return nothing while work
        remains (its budget also counts blanks), so check the queues directly."""
        pieces = []
        while True:
            new = session.step()
            pieces += new
            if not new and not session._encoded and not session._audio:
                return pieces


def make_backend(name, model_path, language):
    if name == "qwen":
        return QwenBackend(model_path, language)
    return NemotronMLXBackend(model_path, language)


_SENT_END = ".?!؟。！？…"
_CLAUSE = ",،;؛:"


def has_words(text):
    return any(c.isalnum() for c in text)


def clean_chunk(text):
    """Trim a chunk, dropping leading punctuation that belongs to the previous one
    (the model can add it after that chunk was already cut)."""
    return text.strip().lstrip(_CLAUSE + _SENT_END + " ")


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
            text = clean_chunk("".join(x[0] for x in seg))
            if text:
                chunks.append((text, seg[0][1], seg[-1][2]))
            start_i = i + 1

    tail = tokens[start_i:]
    pending = clean_chunk("".join(x[0] for x in tail))
    if finalize and pending:
        chunks.append((pending, tail[0][1], tail[-1][2]))
        pending = ""
    return chunks, pending


class StreamChunker:
    """Group streamed text pieces into bounded chunks using the audio clock, since
    streaming has no token timestamps. Preference matches split_chunks: sentence end,
    then a clause or pause past `soft`, then the `hard` cap. Times are in seconds."""

    def __init__(self, soft, hard, pause, hang):
        self.soft, self.hard, self.pause, self.hang = soft, hard, pause, hang
        self._text = ""
        self._start = 0.0
        self.last = 0.0         # audio time of the most recent piece
        self._cut = False       # a cut is wanted at the next word start

    @property
    def pending(self):
        return clean_chunk(self._text)

    def _commit(self):
        text = self.pending
        self._text = ""
        self._cut = False
        return [text] if has_words(text) else []

    def add(self, piece, now):
        out = []
        if self._text and piece:
            first = piece[0]
            space = first == " "
            age = now - self._start
            if ((self._cut and (space or not first.isascii()))
                    or (space and age >= self.hard)
                    or age >= self.hard * 1.5):   # unspaced scripts have no word starts
                out = self._commit()
            elif first.isascii() and first.isalnum():
                self._cut = False               # mid-token, e.g. the 5 in "3.5"
        if not self._text:
            self._start = now
        self._text += piece
        self.last = now
        if any(c in piece for c in _SENT_END):
            self._cut = True
        elif now - self._start >= self.soft and any(c in piece for c in _CLAUSE):
            self._cut = True
        return out

    def tick(self, now):
        """Commit on quiet: a wanted cut or a chunk past `soft` after a pause, or
        anything once the speaker has been silent for `hang`."""
        if not self._text:
            return []
        quiet = now - self.last
        past_soft = now - self._start >= self.soft
        if quiet >= self.hang or (quiet >= self.pause and (self._cut or past_soft)):
            return self._commit()
        return []


def handle_client_streaming(conn: socket.socket, transcriber, args):
    """Serve one client with cache-aware streaming: only new audio is processed."""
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

    threading.Thread(target=reader, daemon=True).start()

    def send(obj):
        try:
            conn.sendall((json.dumps(obj, ensure_ascii=False) + "\n").encode("utf-8"))
        except OSError:
            stop.set()

    send({"type": "ready"})

    session = transcriber.create_stream(args.lookahead)
    # Text arrives in bursts, one per encoder chunk, so a gap that long isn't a pause.
    burst = (args.lookahead + 1) * 0.08
    chunker = StreamChunker(args.chunk_soft, args.chunk_hard,
                            args.pause + burst, args.silence_hang + burst)
    lang = transcriber.language
    seq = 0
    heard = 0
    last_pending = ""

    def send_finals(texts):
        nonlocal seq, last_pending
        for text in texts:
            send({"type": "final", "seq": seq, "text": text, "lang": lang})
            seq += 1
            last_pending = ""

    while not stop.is_set():
        time.sleep(args.hop)
        new = buf.drain()
        if len(new):
            heard += len(new)
        now = heard / SAMPLE_RATE
        try:
            if len(new):
                session.feed(new)
            pieces = transcriber.drain_stream(session)
        except Exception as exc:  # keep the session alive on a transient error
            print(f"[sidecar] stream error: {exc}", flush=True)
            session.reset()
            continue

        for piece in pieces:
            send_finals(chunker.add(piece, now))
        send_finals(chunker.tick(now))

        pending = chunker.pending
        if has_words(pending) and pending != last_pending:
            send({"type": "caption", "seq": seq, "pending": pending, "lang": lang})
            last_pending = pending

        # After a long quiet stretch, start fresh so auto-detect can re-decide the
        # language. Only while it's quiet now, so the start of a word isn't lost.
        if (not pending and now - chunker.last >= args.stream_reset and len(new)
                and not trailing_silence(new, args.silence_rms)[1]):
            session.reset()
            chunker.last = now

    stop.set()
    try:
        conn.close()
    except OSError:
        pass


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
            committed_end = cend
            # Late punctuation after a cut can form a chunk with no words in it.
            if has_words(ctext):
                send({"type": "final", "seq": seq, "text": ctext, "lang": lang})
                seq += 1

        if finalize:
            win = np.zeros(0, dtype=np.float32)
            committed_end = 0.0
            last_pending = ""
            last_interim_at = 0.0
            continue

        if has_words(pending_text) and pending_text != last_pending:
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
    ap.add_argument("--streaming", action="store_true",
                    help="Nemotron only: cache-aware streaming instead of re-transcribing")
    ap.add_argument("--lookahead", type=int, default=3, choices=[0, 3, 6, 13],
                    help="Streaming look-ahead in 80 ms frames (more is slower, more accurate)")
    ap.add_argument("--stream-reset", type=float, default=5.0,
                    help="Quiet seconds after which a streaming session starts fresh")
    ap.add_argument("--silence-rms", type=float, default=0.012,
                    help="RMS below this counts as silence")
    ap.add_argument("--silence-hang", type=float, default=0.5,
                    help="Trailing silence (s) that finalizes a segment")
    args = ap.parse_args()

    transcriber = make_backend(args.backend, args.model, args.language)
    if args.streaming and args.backend != "nemotron-mlx":
        ap.error("--streaming requires --backend nemotron-mlx")
    handler = handle_client_streaming if args.streaming else handle_client

    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind((args.host, args.port))
    srv.listen(1)
    print(f"[sidecar] listening on {args.host}:{args.port}", flush=True)

    while True:
        conn, addr = srv.accept()
        print(f"[sidecar] client connected: {addr}", flush=True)
        conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        handler(conn, transcriber, args)
        print("[sidecar] client disconnected", flush=True)


if __name__ == "__main__":
    main()
