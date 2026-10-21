"""Export ONNX everywhere and TensorRT engines on an NVIDIA GPU host.

    uv run python export_tensorrt.py                    # door model + general COCO model
    uv run python export_tensorrt.py --coco yolo11n.pt  # pick another COCO checkpoint

Exports, for the door detector (export/door-yolo.pt) and the general COCO detector used by the
server's object worker:
  * ONNX (any machine), written next to the .pt file;
  * a TensorRT engine (FP16) only when CUDA is available. Engines are tied to the GPU model and the
    TensorRT version they were built with, so build them on the machine that will run them
    (`pip install tensorrt` there first).

On a Mac (no NVIDIA GPU) the script exports ONNX, explains why TensorRT was skipped and exits 0.
The TensorRT path has not been run on this project's development machine.
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

import torch
from ultralytics import YOLO
from ultralytics.utils.downloads import attempt_download_asset

HERE = Path(__file__).resolve().parent
EXPORT = HERE / "export"
WEIGHTS = HERE / "weights"


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--coco", default="yolo26n.pt", help="general COCO checkpoint for the object worker")
    ap.add_argument("--imgsz", type=int, default=640)
    ap.add_argument("--skip-onnx", action="store_true")
    args = ap.parse_args()

    door = EXPORT / "door-yolo.pt"
    if not door.exists():
        print("export/door-yolo.pt is missing: run train.py first", file=sys.stderr)
        return 1
    WEIGHTS.mkdir(exist_ok=True)
    coco = WEIGHTS / args.coco
    attempt_download_asset(coco)
    checkpoints = [door, coco]

    if not args.skip_onnx:
        for ckpt in checkpoints:
            out = YOLO(str(ckpt)).export(format="onnx", imgsz=args.imgsz, simplify=True)
            print(f"ONNX: {out}")

    if not torch.cuda.is_available():
        print(
            "\nTensorRT skipped: it needs an NVIDIA GPU with CUDA, and this machine has none "
            f"(torch {torch.__version__}, MPS available: {torch.backends.mps.is_available()}).\n"
            "On the GPU server run:  pip install tensorrt && uv run python export_tensorrt.py --skip-onnx\n"
            "The server's object worker falls back to the .pt checkpoint on CPU when no engine exists."
        )
        return 0

    for ckpt in checkpoints:
        out = YOLO(str(ckpt)).export(format="engine", half=True, imgsz=args.imgsz, device=0, workspace=4)
        print(f"TensorRT: {out}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
