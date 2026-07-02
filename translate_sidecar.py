"""
Live-translation sidecar.

The ASR sidecar now emits sentence-segmented source text (each tagged with a
running `seq`), so this process is a simple per-sentence translator: it
translates each source sentence and emits the translation under the SAME seq, so
the app can pair source sentence N with translation N. The in-progress sentence
arrives repeatedly as a provisional (final=false) and is re-translated (throttled)
until it completes (final=true) and is translated once more.

Runs under the torch venv. Backends are pluggable/swappable via make_translator.

Protocol (client -> server), one JSON object per line:
  {"type": "source", "seq": 3, "text": "<sentence>", "final": true|false,
   "lang": "fr-FR", "tgt": "eng_Latn"}
  {"type": "reset"}                      # clear state (captioning stopped)

Protocol (server -> client), one JSON object per line:
  {"type": "ready"}
  {"type": "translation", "seq": 3, "text": "...", "final": true|false}
"""

import argparse
import json
import os
import socket
import threading
import time

from langmap import detect_to_flores, to_flores

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
DEFAULT_TGT = "eng_Latn"
DEFAULT_SRC = "eng_Latn"   # last-resort source when tag is unknown and detection fails


class Translator:
    """Translation backend interface. A new engine implements translate()."""

    def translate(self, text: str, src_flores: str, tgt_flores: str) -> str:
        raise NotImplementedError


class NLLBTranslator(Translator):
    """facebook/nllb-200-distilled-600M via transformers on Apple MPS. Greedy
    decode (num_beams=1) for low live latency."""

    def __init__(self, model_path=None):
        import torch
        from transformers import AutoModelForSeq2SeqLM, AutoTokenizer

        self._torch = torch
        self.device = "mps" if torch.backends.mps.is_available() else "cpu"
        dtype = torch.float16 if self.device == "mps" else torch.float32
        path = model_path or self._default_model()

        print(f"[translate] [nllb] loading {path} on {self.device} ...", flush=True)
        t0 = time.time()
        self.tok = AutoTokenizer.from_pretrained(path)
        self.model = AutoModelForSeq2SeqLM.from_pretrained(path, torch_dtype=dtype).to(self.device)
        self.model.eval()
        print(f"[translate] [nllb] loaded in {time.time() - t0:.1f}s, warming up ...", flush=True)
        self.translate("warm up.", "eng_Latn", "fra_Latn")
        print("[translate] warm and ready", flush=True)

    @staticmethod
    def _default_model():
        env = os.environ.get("NLLB_MODEL")
        if env:
            return env
        local = os.path.join(SCRIPT_DIR, "models", "nllb-200-distilled-600M")
        return local if os.path.isdir(local) else "facebook/nllb-200-distilled-600M"

    def translate(self, text: str, src_flores: str, tgt_flores: str) -> str:
        text = text.strip()
        if not text:
            return ""
        self.tok.src_lang = src_flores
        inputs = self.tok(text, return_tensors="pt", truncation=True, max_length=512).to(self.device)
        bos = self.tok.convert_tokens_to_ids(tgt_flores)
        with self._torch.no_grad():
            out = self.model.generate(
                **inputs, forced_bos_token_id=bos, num_beams=1, max_new_tokens=256
            )
        return self.tok.batch_decode(out, skip_special_tokens=True)[0].strip()


def make_translator(name, model_path):
    # Single seam for swapping engines (nllb today; argos/api/mlx later).
    return NLLBTranslator(model_path)


class StreamState:
    """Per-connection state. The reader thread queues completed sentences and
    tracks the latest in-progress one; the loop drains and translates them."""

    def __init__(self):
        self.lock = threading.Lock()
        self.finals = []     # queued completed sentences: (seq, text, lang, tgt)
        self.prov = None     # latest in-progress sentence: (seq, text, lang, tgt)
        self.epoch = 0       # bumped on reset so the loop can drop stale per-seq state

    def on_source(self, seq, text, final, lang, tgt):
        with self.lock:
            if final:
                self.finals.append((seq, text, lang, tgt))
            else:
                self.prov = (seq, text, lang, tgt)

    def reset(self):
        with self.lock:
            self.finals = []
            self.prov = None
            self.epoch += 1


def _resolve_src(lang_tag, text):
    """FLORES source code: explicit tag first, then text detection, then default."""
    return to_flores(lang_tag) or detect_to_flores(text) or DEFAULT_SRC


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
                                 bool(msg.get("final")), msg.get("lang"), msg.get("tgt"))
        stop.set()

    rt = threading.Thread(target=reader, daemon=True)
    rt.start()
    send({"type": "ready"})

    done = set()             # seqs already committed (translated as final)
    last_prov_key = None     # (seq, text) of the last provisional we translated
    last_prov_at = 0.0
    epoch = st.epoch

    def translate(text, lang, tgt):
        try:
            return translator.translate(text, _resolve_src(lang, text), tgt)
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
        for seq, text, lang, tgt in finals:
            if seq in done:
                continue
            out = translate(text, lang, tgt)
            if out:
                msg = {"type": "translation", "seq": seq, "text": out, "final": True}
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
            seq, text, lang, tgt = prov
            now = time.time()
            if (seq not in done and text and (seq, text) != last_prov_key
                    and (now - last_prov_at) >= args.interim_every):
                out = translate(text, lang, tgt)
                if out:
                    send({"type": "translation", "seq": seq, "text": out, "final": False})
                last_prov_key = (seq, text)
                last_prov_at = now

    stop.set()
    try:
        conn.close()
    except OSError:
        pass


def main():
    ap = argparse.ArgumentParser(description="Live-translation sidecar")
    ap.add_argument("--backend", default="nllb", choices=["nllb"],
                    help="translation backend (default nllb)")
    ap.add_argument("--model", default=None, help="model path or HF id; auto-resolved if omitted")
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=8767)
    ap.add_argument("--hop", type=float, default=0.15, help="processing loop tick (s)")
    ap.add_argument("--interim-every", type=float, default=0.4,
                    help="min seconds between provisional re-translations")
    ap.add_argument("--no-align", action="store_true",
                    help="disable word alignment (skips loading XLM-R)")
    args = ap.parse_args()

    translator = make_translator(args.backend, args.model)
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
