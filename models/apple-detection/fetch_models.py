"""Download Apple's Core ML models from Hugging Face and copy the two the app ships to export/.

    uv run python fetch_models.py            # YOLOv3Int8LUT + MobileCLIP-S0 image and text
    uv run python fetch_models.py --fp16     # also YOLOv3FP16, for compare_yolo.py

Sources (both published by Apple):
  - huggingface.co/apple/coreml-YOLOv3      YOLOv3Int8LUT.mlmodel        MIT
  - huggingface.co/apple/coreml-mobileclip  mobileclip_s0_{image,text}   Apple ML Research Model licence
                                                                         (research only; see README.md)

Downloads land in weights/ (gitignored). The phone needs only YOLOv3 and the MobileCLIP image
encoder: they are copied to export/ under the names the app loads. The text encoder stays here;
embed_vocabulary.py uses it once to precompute the vocabulary's text embeddings.
"""

from __future__ import annotations

import argparse
import shutil
from pathlib import Path

from huggingface_hub import hf_hub_download, snapshot_download

HERE = Path(__file__).resolve().parent
WEIGHTS = HERE / "weights"
EXPORT = HERE / "export"

YOLO_REPO = "apple/coreml-YOLOv3"
CLIP_REPO = "apple/coreml-mobileclip"


def fetch(fp16: bool) -> dict[str, Path]:
    WEIGHTS.mkdir(exist_ok=True)
    paths = {
        "yolo": Path(hf_hub_download(YOLO_REPO, "YOLOv3Int8LUT.mlmodel", local_dir=WEIGHTS)),
    }
    if fp16:
        paths["yolo_fp16"] = Path(hf_hub_download(YOLO_REPO, "YOLOv3FP16.mlmodel", local_dir=WEIGHTS))
    snapshot_download(
        CLIP_REPO,
        allow_patterns=["mobileclip_s0_image.mlpackage/*", "mobileclip_s0_text.mlpackage/*"],
        local_dir=WEIGHTS,
    )
    paths["clip_image"] = WEIGHTS / "mobileclip_s0_image.mlpackage"
    paths["clip_text"] = WEIGHTS / "mobileclip_s0_text.mlpackage"
    return paths


def size_mb(path: Path) -> float:
    files = [path] if path.is_file() else [p for p in path.rglob("*") if p.is_file()]
    return sum(p.stat().st_size for p in files) / 1e6


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--fp16", action="store_true", help="also download YOLOv3FP16 (for compare_yolo.py)")
    args = ap.parse_args()
    paths = fetch(args.fp16)

    EXPORT.mkdir(exist_ok=True)
    shutil.copy2(paths["yolo"], EXPORT / "YOLOv3.mlmodel")
    target = EXPORT / "MobileCLIPImage.mlpackage"
    if target.exists():
        shutil.rmtree(target)
    shutil.copytree(paths["clip_image"], target)

    for name, path in [*paths.items(), ("export/YOLOv3.mlmodel", EXPORT / "YOLOv3.mlmodel"),
                       ("export/MobileCLIPImage.mlpackage", target)]:
        print(f"{name:32s} {size_mb(path):7.1f} MB  {path.relative_to(HERE)}")


if __name__ == "__main__":
    main()
