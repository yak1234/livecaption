"""
Word alignment between a source sentence and its translation.

SimAlign-style, unsupervised: a multilingual model (XLM-R) is run over each
sentence, the middle-layer contextual embeddings are averaged per word, and words
are linked by mutual-nearest-neighbour cosine similarity. No training, no
dictionary -- it rides on XLM-R's shared cross-lingual embedding space.

Runs in the MLX venv alongside the translator, using torch. ~25 ms per pair on MPS.

    WordAligner().align(src_text, tgt_text) -> [[i, j], ...]
        i indexes src_text.split(), j indexes tgt_text.split().
"""

import os
import time


class WordAligner:
    def __init__(self, model_name=None, layer=8):
        import torch
        from transformers import AutoModel, AutoTokenizer

        self._torch = torch
        self.layer = layer
        self.dev = "mps" if torch.backends.mps.is_available() else "cpu"
        name = model_name or os.environ.get("ALIGN_MODEL", "xlm-roberta-base")
        print(f"[translate] [align] loading {name} on {self.dev} ...", flush=True)
        t0 = time.time()
        self.tok = AutoTokenizer.from_pretrained(name)
        self.model = AutoModel.from_pretrained(name, output_hidden_states=True).eval().to(self.dev)
        print(f"[translate] [align] loaded in {time.time() - t0:.1f}s", flush=True)

    def _embed(self, words):
        import collections

        enc = self.tok(words, is_split_into_words=True, return_tensors="pt",
                       add_special_tokens=True, truncation=True, max_length=512).to(self.dev)
        with self._torch.no_grad():
            out = self.model(**enc)
        hid = out.hidden_states[self.layer][0]
        groups = collections.defaultdict(list)
        for i, wid in enumerate(enc.word_ids(0)):
            if wid is not None:
                groups[wid].append(hid[i])
        dim = hid.shape[-1]
        vecs = [self._torch.stack(groups[w]).mean(0) if groups[w]
                else self._torch.zeros(dim, device=self.dev) for w in range(len(words))]
        return self._torch.nn.functional.normalize(self._torch.stack(vecs), dim=1)

    def align(self, src_text, tgt_text):
        sw = src_text.split()
        tw = tgt_text.split()
        if not sw or not tw:
            return []
        sim = self._embed(sw) @ self._embed(tw).T
        src_best = sim.argmax(1)
        tgt_best = sim.argmax(0)
        return [[i, int(src_best[i])] for i in range(len(sw))
                if int(tgt_best[int(src_best[i])]) == i]
