"""D. WRITE: YOLO-format dataset.

out/
  images/{train,val,test}/<stem>.jpg   the photo as sent to Claude
  labels/{train,val,test}/<stem>.txt   "<class> <cx> <cy> <w> <h>" normalised
  raw/<stem>.json                   Claude's raw answers, YOLOE boxes, verdicts, usage (for the report)
  classes.json                      {"names": [...]}; grows as new names appear, indices never change
  data.yaml                         for `yolo train data=...`
  cost_log.jsonl, refusals.jsonl    one line per call / per skipped image

The split is decided per image from a hash of its stem, so it is deterministic, stable across
reruns, and an image (with all its boxes) lives in exactly one split. `test` is the held-out split
for evaluating the fine-tune afterwards (never used for training or model selection).
"""

from __future__ import annotations

import hashlib
import json
import threading
from pathlib import Path
from typing import Any

from PIL import Image

from .verify import Label


SPLITS = ("train", "val", "test")


def split_for(stem: str, val_frac: float, test_frac: float = 0.0) -> str:
    bucket = int(hashlib.sha1(stem.encode("utf-8")).hexdigest()[:8], 16) / 0xFFFFFFFF
    if bucket < test_frac:
        return "test"
    return "val" if bucket < test_frac + val_frac else "train"


def yolo_line(class_idx: int, xyxy: tuple[float, float, float, float], size: tuple[int, int]) -> str:
    w, h = size
    x1, y1, x2, y2 = xyxy
    cx, cy = (x1 + x2) / 2 / w, (y1 + y2) / 2 / h
    bw, bh = (x2 - x1) / w, (y2 - y1) / h
    clamp = lambda v: min(1.0, max(0.0, v))  # noqa: E731
    return f"{class_idx} {clamp(cx):.6f} {clamp(cy):.6f} {clamp(bw):.6f} {clamp(bh):.6f}"


class DatasetWriter:
    def __init__(self, out: Path, val_frac: float = 0.2, test_frac: float = 0.0) -> None:
        self.out = out.resolve()  # absolute: never depends on the process cwd
        self.val_frac = val_frac
        self.test_frac = test_frac
        self._lock = threading.Lock()
        splits = SPLITS if test_frac > 0 else SPLITS[:2]
        for sub in [f"{k}/{s}" for k in ("images", "labels") for s in splits] + ["raw"]:
            (self.out / sub).mkdir(parents=True, exist_ok=True)
        self.classes_path = out / "classes.json"
        self.names: list[str] = []
        if self.classes_path.is_file():
            self.names = list(json.loads(self.classes_path.read_text()).get("names", []))
        self._index = {n: i for i, n in enumerate(self.names)}

    # -- classes --
    def class_index(self, name: str) -> int:
        with self._lock:
            if name not in self._index:
                self._index[name] = len(self.names)
                self.names.append(name)
                self._save_classes()
            return self._index[name]

    def _save_classes(self) -> None:
        tmp = self.classes_path.with_suffix(".json.tmp")
        tmp.write_text(json.dumps({"names": self.names}, indent=1, ensure_ascii=False))
        tmp.replace(self.classes_path)

    # -- per image --
    def raw_path(self, stem: str) -> Path:
        return self.out / "raw" / f"{stem}.json"

    def done(self, stem: str) -> bool:
        return self.raw_path(stem).is_file()

    def write(self, stem: str, image: Image.Image, labels: list[Label], record: dict[str, Any]) -> str | None:
        """Write image + labels (only if at least one label survived) and always the raw record."""
        split = split_for(stem, self.val_frac, self.test_frac)
        record = {**record, "split": split if labels else None}
        if labels:
            lines = [yolo_line(self.class_index(lb.name), lb.xyxy, image.size) for lb in labels]
            image.save(self.out / "images" / split / f"{stem}.jpg", format="JPEG", quality=92)
            (self.out / "labels" / split / f"{stem}.txt").write_text("\n".join(lines) + "\n")
        self.raw_path(stem).write_text(json.dumps(record, indent=1, ensure_ascii=False))
        return split if labels else None

    def log_skip(self, stem: str, reason: str, detail: str = "") -> None:
        with self._lock, (self.out / "refusals.jsonl").open("a") as fh:
            fh.write(json.dumps({"image": stem, "reason": reason, "detail": detail[:500]}) + "\n")

    # -- dataset file --
    def write_yaml(self) -> Path:
        names = "\n".join(f"  {i}: {json.dumps(n, ensure_ascii=False)}" for i, n in enumerate(self.names))
        text = (
            "# Written by models/claude-teacher (Claude names + YOLOE boxes + Claude verification)\n"
            f"path: {self.out.resolve()}\n"
            "train: images/train\n"
            "val: images/val\n"
            + ("test: images/test   # held out: evaluate the fine-tune here only\n" if self.test_frac > 0 else "")
            + 
            f"nc: {len(self.names)}\n"
            f"names:\n{names}\n"
        )
        path = self.out / "data.yaml"
        path.write_text(text)
        return path

    def counts(self) -> dict[str, int]:
        return {s: len(list((self.out / "images" / s).glob("*.jpg"))) for s in SPLITS if (self.out / "images" / s).is_dir()}
