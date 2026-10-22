"""Precompute MobileCLIP-S0 text embeddings for every item of shared/vocabulary.json.

    uv run python embed_vocabulary.py      # -> export/VocabularyEmbeddings.bin (+ .json summary)

The phone never tokenizes text: it only compares its image embeddings with these vectors.
Each item's English name goes through a few prompt templates ("a photo of a door.", ...);
the embeddings are averaged and L2-normalized (prompt ensembling, as in the CLIP paper).
A handful of "background" prompts (a wall, a floor, a street...) are added with ids starting
with "_bg:" — the phone puts them in the softmax so a plain wall does not have to "win" as
some vocabulary item. They are never sent anywhere.

File format (little endian), read by ios-app/Blinder/Detection/TextEmbeddings.swift:
    "BLVE"  uint32 version=1  uint32 dim  uint32 count
    count x ( uint8 id_length, id bytes (UTF-8), dim x float16 )
"""

from __future__ import annotations

import hashlib
import json
import struct
from pathlib import Path

import coremltools as ct
import numpy as np
from tokenizers import Tokenizer

HERE = Path(__file__).resolve().parent
VOCABULARY = HERE.parents[1] / "shared" / "vocabulary.json"
TEXT_MODEL = HERE / "weights" / "mobileclip_s0_text.mlpackage"
EXPORT = HERE / "export"
OUT_BIN = EXPORT / "VocabularyEmbeddings.bin"
OUT_JSON = EXPORT / "vocabulary_embeddings.json"

CONTEXT = 77  # CLIP's text length; padding is 0 and the end token (the highest id) marks the end
TEMPLATES = ["a photo of a {}.", "a photo of the {}.", "a close-up photo of a {}."]
BACKGROUND = {
    "_bg:wall": "a photo of a plain wall.",
    "_bg:floor": "a photo of the floor.",
    "_bg:ceiling": "a photo of a ceiling.",
    "_bg:room": "a photo of a room.",
    "_bg:hallway": "a photo of a hallway.",
    "_bg:street": "a photo of a street.",
    "_bg:sky": "a photo of the sky.",
    "_bg:blurry": "a blurry photo.",
    "_bg:dark": "a dark photo.",
}


class TextEncoder:
    def __init__(self) -> None:
        if not TEXT_MODEL.exists():
            raise SystemExit("weights/ is empty: run fetch_models.py first")
        self.model = ct.models.MLModel(str(TEXT_MODEL), compute_units=ct.ComputeUnit.CPU_AND_NE)
        # MobileCLIP uses OpenAI CLIP's BPE tokenizer (lowercased, <|startoftext|> ... <|endoftext|>)
        self.tokenizer = Tokenizer.from_pretrained("openai/clip-vit-base-patch32")

    def tokens(self, text: str) -> np.ndarray:
        ids = self.tokenizer.encode(text).ids[:CONTEXT]
        ids[-1] = 49407  # keep the end token even if the text was cut
        row = np.zeros((1, CONTEXT), dtype=np.int32)
        row[0, : len(ids)] = ids
        return row

    def embed(self, text: str) -> np.ndarray:
        out = self.model.predict({"text": self.tokens(text)})
        vector = np.asarray(next(iter(out.values())), dtype=np.float32).reshape(-1)
        return vector / np.linalg.norm(vector)

    def ensemble(self, prompts: list[str]) -> np.ndarray:
        mean = np.mean([self.embed(p) for p in prompts], axis=0)
        return mean / np.linalg.norm(mean)


def main() -> None:
    vocabulary = json.loads(VOCABULARY.read_text(encoding="utf-8"))
    encoder = TextEncoder()
    rows: list[tuple[str, np.ndarray]] = []
    for item in vocabulary["items"]:
        name = item["en"]
        rows.append((item["id"], encoder.ensemble([t.format(name) for t in TEMPLATES])))
    for bg_id, prompt in BACKGROUND.items():
        rows.append((bg_id, encoder.embed(prompt)))

    dim = len(rows[0][1])
    EXPORT.mkdir(exist_ok=True)
    with OUT_BIN.open("wb") as f:
        f.write(b"BLVE")
        f.write(struct.pack("<III", 1, dim, len(rows)))
        for item_id, vector in rows:
            encoded = item_id.encode("utf-8")
            f.write(struct.pack("<B", len(encoded)))
            f.write(encoded)
            f.write(vector.astype("<f2").tobytes())

    OUT_JSON.write_text(
        json.dumps(
            {
                "model": "apple/coreml-mobileclip mobileclip_s0_text",
                "templates": TEMPLATES,
                "background": BACKGROUND,
                "dim": dim,
                "count": len(rows),
                "vocabulary_sha256": hashlib.sha256(VOCABULARY.read_bytes()).hexdigest(),
                "bytes": OUT_BIN.stat().st_size,
            },
            indent=2,
        )
        + "\n"
    )
    # sanity: nearest neighbours of a few items should make sense
    matrix = np.stack([v for _, v in rows])
    ids = [i for i, _ in rows]
    for probe in ("door", "stairs", "pharmacy", "chair"):
        if probe in ids:
            sims = matrix @ matrix[ids.index(probe)]
            near = [ids[j] for j in np.argsort(-sims)[1:4]]
            print(f"{probe:10s} nearest: {near}")
    print(f"wrote {OUT_BIN.relative_to(HERE)}: {len(rows)} vectors x {dim} float16, {OUT_BIN.stat().st_size / 1024:.0f} KB")


if __name__ == "__main__":
    main()
