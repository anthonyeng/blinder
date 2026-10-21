# Door detector (`door-yolo`)

Blinder's bonus feature: a door close and centred for 4 frames in a row makes the phone vibrate
and say "Door ahead". This folder trains that detector and exports it for the iPhone (Core ML,
Neural Engine) and the server's object worker (PyTorch / ONNX / TensorRT).

**It is a proactive hint, never a safety guarantee.** It misses doors (recall ≈ 0.43, below), and
Blinder never says that a way is clear.

## Data

Open Images V7 boxable annotations, class **Door** (`/m/02dgv`). To avoid the 2 GB train CSV we use
the two smaller official splits, and keep them apart:

| Split here | Open Images subset | Images (with doors / without) | Door boxes |
|---|---|---|---|
| train | test | 662 (530 / 132) | 770 |
| val (held out) | validation | 244 (195 / 49) | 275 |

About 20 % of images have no door, so the model also learns when to stay quiet. Images are
resized to ≤ 640 px. Licences: annotations CC BY 4.0, images CC BY 2.0 (authors in
`data/attribution-*.csv`, written by `fetch_dataset.py`).

## Training

| | |
|---|---|
| Base model | Ultralytics **YOLO26n** (nano: small enough for the phone's Neural Engine) |
| Image size / batch | 640 / 16, on the Mac's GPU (MPS) |
| Epochs | 49 of 63 — early stopping (patience 15) after the best epoch, **34** |
| Time | 75.7 min on an Apple M5 (the run was interrupted at epoch 46 and resumed with `--resume`) |

## Results (held-out val split, `export/metrics.json`)

| Metric | Value |
|---|---|
| Precision | 0.63 |
| Recall | 0.43 |
| mAP@50 | 0.50 |
| mAP@50–95 | 0.34 |
| At the app's confidence 0.5 | precision 0.65, recall 0.43 |
| Speed on the Mac GPU (PyTorch, 1 image) | ≈ 22 ms — the iPhone's Neural Engine is not measured here |

What this means: when the model fires, it is right about two times in three; it misses more than
half of the doors in the validation photos. Open Images doors are often far away, partly hidden or
at odd angles — the app only warns for doors that are **close and centred for 4 frames in a row**,
which removes most single-frame false alarms but cannot recover the misses. More (and walk-like)
training data is the obvious next step: the team's recorded walks could be labelled and added.

## Core ML export (`export/DoorYOLO.mlpackage`, 4.8 MB)

`export_coreml.py` exports with non-maximum suppression inside the model, so Vision's
`VNCoreMLRequest` returns ready-made `VNRecognizedObjectObservation`s (label `door`, confidence,
box). Inputs: `image` 640×640, plus optional `iouThreshold` / `confidenceThreshold`.
Smoke test on a held-out photo (`export/coreml_smoke_test.json`): door found at confidence 0.78,
IoU 0.82 with the ground-truth box.

The exported class list has 80 entries (`door`, `1` … `79`): Ultralytics' NMS layer keeps a fixed
80-column layout. The 79 extra columns are always exactly 0 (checked on 52 detections), so `door`
is always the top label — which is what `DoorDetector.swift` reads.

The iOS app bundles this package straight from here (`ios-app/project.yml`), and
`BlinderTests/DoorModelTests.swift` runs it through Vision on a held-out photo.

## Server

The object worker loads `export/door-yolo.pt` next to the general COCO model
(`settings.door_model`). With `YOLO_TENSORRT=true` on an NVIDIA GPU it exports and loads a FP16
TensorRT engine instead; `export_tensorrt.py` prepares ONNX everywhere and the engine only where CUDA
exists (it cannot be tested on this Mac).

## Reproduce

```bash
uv sync
uv run python fetch_dataset.py        # resumable; ~1 GB of images
uv run python train.py --measure      # one epoch -> suggested epoch count for your time budget
uv run python train.py --epochs 63 --patience 15
uv run python train.py --resume       # if a run was interrupted
uv run python evaluate.py             # -> export/metrics.json
uv run python export_coreml.py        # -> export/DoorYOLO.mlpackage (+ smoke test)
uv run python export_tensorrt.py      # ONNX here; TensorRT on a CUDA machine
uv run pytest                         # box-conversion tests
```

Model licence: Ultralytics YOLO is AGPL-3.0.
