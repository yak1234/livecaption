"""
Live-translation sidecar.

The ASR sidecar now emits sentence-segmented source text (each tagged with a
running `seq`), so this process is a simple per-sentence translator: it
translates each source sentence and emits the translation under the SAME seq, so
the app can pair source sentence N with translation N. The in-progress sentence
arrives repeatedly as a provisional (final=false) and is re-translated (throttled)
until it completes (final=true) and is translated once more.

Runs under the MLX venv (experiments/mlx), which also has torch for the aligner.

Protocol (client -> server), one JSON object per line:
  {"type": "source", "seq": 3, "text": "<sentence>", "final": true|false,
   "tgt": "English", "session": 2}
  {"type": "reset"}                      # clear state (seq numbering restarted)

Protocol (server -> client), one JSON object per line:
  {"type": "ready"}
  {"type": "translation", "seq": 3, "text": "...", "final": true|false, "session": 2}

`session` is echoed unchanged so the client can drop translations that were still
in flight when it reset.
"""

import argparse
import json
import os
import socket
import threading
import time

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
DEFAULT_MODEL = "mlx-community/Hy-MT2-1.8B-4bit"
DEFAULT_TGT = "English"


class HyMT2Translator:
    """Tencent Hy-MT2 1.8B (4-bit) via mlx-lm. It infers the source language from
    the text, so only the target language name is needed."""

    def __init__(self, model_path=None):
        from mlx_lm import generate, load

        self._generate = generate
        path = model_path or self._default_model()
        print(f"[translate] [hy-mt2] loading {path} ...", flush=True)
        t0 = time.time()
        self.model, self.tok = load(path)
        print(f"[translate] [hy-mt2] loaded in {time.time() - t0:.1f}s, warming up ...", flush=True)
        self.translate("warm up.", "French")
        print("[translate] warm and ready", flush=True)

    @staticmethod
    def _default_model():
        env = os.environ.get("HY_MT_MODEL")
        if env:
            return env
        local = os.path.join(SCRIPT_DIR, "models", "Hy-MT2-1.8B-4bit")
        return local if os.path.isdir(local) else DEFAULT_MODEL

    def translate(self, text: str, tgt: str) -> str:
        text = text.strip()
        if not text:
            return ""
        request = (f"Translate the following text into {tgt}. Note that you should only "
                   f"output the translated result without any additional explanation:\n\n{text}")
        prompt = self.tok.apply_chat_template([{"role": "user", "content": request}],
                                              add_generation_prompt=True, tokenize=False)
        return self._generate(self.model, self.tok, prompt=prompt, max_tokens=256).strip()


class StreamState:
    """Per-connection state. The reader thread queues completed sentences and
    tracks the latest in-progress one; the loop drains and translates them."""

    def __init__(self):
        self.lock = threading.Lock()
        self.finals = []     # queued completed sentences: (seq, text, tgt, session)
        self.prov = None     # latest in-progress sentence: (seq, text, tgt, session)
        self.epoch = 0       # bumped on reset so the loop can drop stale per-seq state

    def on_source(self, seq, text, final, tgt, session):
        with self.lock:
            if final:
                self.finals.append((seq, text, tgt, session))
            else:
                self.prov = (seq, text, tgt, session)

    def reset(self):
        with self.lock:
            self.finals = []
            self.prov = None
            self.epoch += 1


def handle_client(conn: socket.socket, translator, args, aligner=None):
    st = StreamState()
    stop = threading.Event()

    def send(obj):
        try:
            conn.sendall((json.dumps(obj, ensure_ascii=False) + "\n").encode("utf-8"))
        except OSError:
            stop.set()

    def reader():
        conn.settimeout(1.0)
        buf = b""
        while not stop.is_set():
            try:
                data = conn.recv(65536)
            except socket.timeout:
                continue
            except OSError:
                break
            if not data:
                break
            buf += data
            while b"\n" in buf:
                line, buf = buf.split(b"\n", 1)
                if not line.strip():
                    continue
                try:
                    msg = json.loads(line)
                except ValueError:
                    continue
                if msg.get("type") == "reset":
                    st.reset()
                elif msg.get("type") == "source":
                    st.on_source(msg.get("seq", 0), msg.get("text", ""),
                                 bool(msg.get("final")), msg.get("tgt") or DEFAULT_TGT,
                                 msg.get("session"))
        stop.set()

    rt = threading.Thread(target=reader, daemon=True)
    rt.start()
    send({"type": "ready"})

    done = set()             # seqs already committed (translated as final)
    last_prov_key = None     # (seq, text) of the last provisional we translated
    last_prov_at = 0.0
    epoch = st.epoch

    def translate(text, tgt):
        try:
            return translator.translate(text, tgt)
        except Exception as exc:
            print(f"[translate] error: {exc}", flush=True)
            return ""

    while not stop.is_set():
        time.sleep(args.hop)

        with st.lock:
            if st.epoch != epoch:        # a reset happened; drop per-seq history
                epoch = st.epoch
                done.clear()
                last_prov_key = None
            finals = st.finals
            st.finals = []
            prov = st.prov

        # Commit completed sentences (translate once each, with word links).
        for seq, text, tgt, session in finals:
            if seq in done:
                continue
            out = translate(text, tgt)
            if out:
                msg = {"type": "translation", "seq": seq, "text": out, "final": True,
                       "session": session}
                if aligner is not None:
                    try:
                        msg["src"] = text
                        msg["align"] = aligner.align(text, out)
                    except Exception as exc:
                        print(f"[translate] align error: {exc}", flush=True)
                send(msg)
            done.add(seq)
            if prov and prov[0] == seq:
                prov = None              # superseded by its own final

        # Provisional: live translation of the in-progress sentence, throttled.
        if prov:
            seq, text, tgt, session = prov
            now = time.time()
            if (seq not in done and text and (seq, text) != last_prov_key
                    and (now - last_prov_at) >= args.interim_every):
                out = translate(text, tgt)
                if out:
                    send({"type": "translation", "seq": seq, "text": out, "final": False,
                          "session": session})
                last_prov_key = (seq, text)
                last_prov_at = now

    stop.set()
    try:
        conn.close()
    except OSError:
        pass


def main():
    ap = argparse.ArgumentParser(description="Live-translation sidecar")
    ap.add_argument("--model", default=None, help="MLX model path or HF id; auto-resolved if omitted")
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=8767)
    ap.add_argument("--hop", type=float, default=0.15, help="processing loop tick (s)")
    ap.add_argument("--interim-every", type=float, default=0.4,
                    help="min seconds between provisional re-translations")
    ap.add_argument("--no-align", action="store_true",
                    help="disable word alignment (skips loading XLM-R)")
    args = ap.parse_args()

    translator = HyMT2Translator(args.model)
    aligner = None
    if not args.no_align:
        from aligner import WordAligner
        aligner = WordAligner()
        print("[translate] warm and ready (with alignment)", flush=True)

    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind((args.host, args.port))
    srv.listen(1)
    print(f"[translate] listening on {args.host}:{args.port}", flush=True)

    while True:
        conn, addr = srv.accept()
        print(f"[translate] client connected: {addr}", flush=True)
        conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        handle_client(conn, translator, args, aligner)
        print("[translate] client disconnected", flush=True)


if __name__ == "__main__":
    main()
