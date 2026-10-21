# Door detector (`door-yolo`)

Blinder's bonus feature: a door close and centred for 4 frames in a row makes the phone vibrate
and say "Door ahead". This folder trains that detector and exports it for the iPhone (Core ML,
Neural Engine) and the server's object worker (PyTorch / ONNX / TensorRT).

**It is a proactive hint, never a safety guarantee.** It misses doors (recall ≈ 0.38 at the app's
confidence, below), and Blinder never says that a way is clear.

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

## Training — two rounds

| | Round 1 | Round 2 (shipped) |
|---|---|---|
| Start from | Ultralytics **YOLO26n** (nano: fits the phone's Neural Engine) | round-1 best weights |
| Training data | 662 Open Images images | the same + **300 hard negatives** (`add_hard_negatives.py`) |
| Epochs | 49 of 63, early stopping (best epoch 34) | 15, no warm-up |
| Time on an Apple M5 GPU | 75.7 min (interrupted once, `--resume`d) | 21.5 min |

Why a second round: a test on the bundled model showed round 1 reporting "doors" in **blank walls**
(every flat frame, and about a third of blurred or textured walls) at the app's confidence. A blind
user walking along a corridor would hear "Door ahead" constantly. Round 2 adds door-like images
that contain no door — flat colours and gradients, out-of-focus crops of real photos, wood, brick
and tile textures — and fine-tunes on them (*hard-negative mining*).

## Results (`export/metrics.json`; held-out Open Images validation photos, never trained on)

| Metric | Round 1 | Round 2 (shipped) |
|---|---|---|
| mAP@50 | 0.50 | 0.47 |
| mAP@50–95 | 0.34 | 0.33 |
| Precision / recall at the app's confidence 0.5 | 0.65 / 0.43 | 0.64 / 0.38 |
| **False alarms** on 49 real door-free validation photos | 14 % (7) | **10 % (5)** |
| False alarms on synthetic flat walls\* | **100 %** | **0 %** |
| False alarms on synthetic blurred views\* | 35 % | 0 % |
| False alarms on synthetic textured walls (wood, brick, tile)\* | 38 % | 0 % |
| Speed on the Mac GPU (PyTorch, 1 image) | ≈ 22 ms | ≈ 22 ms |

\* 40 images each, made by the same generators as the training negatives but with a different seed —
so these numbers are optimistic; the real-photo row is the fair one.

What this means: round 2 trades a little recall (it finds 38 % of doors instead of 43 %) for far
fewer false alarms. For a warning feature that is the right trade — a missed door costs little
(the user has a cane), a constant false alarm makes people turn the feature off. When the model
fires it is right about two times in three. The phone adds two guards of its own (it ignores flat
frames and boxes that fill the whole view) and only warns after **4 frames in a row, close and
centred**. More real, walk-like data is the obvious next step: the team's recorded walks could be
labelled and added.

## Core ML export (`export/DoorYOLO.mlpackage`, 4.8 MB)

`export_coreml.py` exports with non-maximum suppression inside the model, so Vision's
`VNCoreMLRequest` returns ready-made `VNRecognizedObjectObservation`s (label `door`, confidence,
box). Inputs: `image` 640×640, plus optional `iouThreshold` / `confidenceThreshold`.
Smoke test on a held-out photo (`export/coreml_smoke_test.json`): door found at confidence 0.74,
IoU 0.85 with the ground-truth box.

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
uv run python add_hard_negatives.py   # round 2: door-like images without doors
uv run python train.py --model export/door-yolo.pt --epochs 15 --patience 10 --warmup 0 --name door-hardneg
uv run python evaluate.py             # -> export/metrics.json
uv run python export_coreml.py        # -> export/DoorYOLO.mlpackage (+ smoke test)
uv run python export_tensorrt.py      # ONNX here; TensorRT on a CUDA machine
uv run pytest                         # box-conversion tests
```

Model licence: Ultralytics YOLO is AGPL-3.0.
