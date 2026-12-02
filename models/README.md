# models/

Machine-learning models used by Blinder and the scripts that produce them.

| Model | Runs on | What it does | Where it comes from |
|---|---|---|---|
| **Door detector** (`door-yolo/`) | iPhone (Core ML, Neural Engine) and server object worker | Spots doors for the proactive "Door ahead" hint | Ultralytics YOLO nano, fine-tuned here on the Open Images "Door" class |
| General object detector (COCO, 80 classes) | Server object worker | Labels people, cars, chairs… in kept frames | Ultralytics release weights, downloaded by the server |
| SigLIP 2 | Server embedding worker | Image and question vectors for search by meaning (Qdrant) | Hugging Face, downloaded by the server |
| PaddleOCR (PP-OCRv5) | Server OCR worker | Reads text in EN / FR / AR | PaddleOCR model zoo, downloaded on first use |
| YuNet | Server face guard | Finds faces so they can be blurred (detection only, never identity) | OpenCV model zoo |
| **YOLO11m, YOLOE-Blinder, MobileCLIP** (`apple-detection/`) | iPhone (Core ML) | Item detection: COCO items, 1,360 open-vocabulary names, focus items | Ultralytics / Apple release weights, exported and evaluated here (YOLO11m vs Apple’s YOLOv3: mAP@.5:.95 50.0 vs 32.8 on held-out COCO photos) |
| **Depth Anything V2 Small** (`apple-detection/`, `depth_anything.py`) | iPhone (Core ML, Neural Engine), only when `feature.depth` is on | Relative depth for "Step down ahead", "Obstacle at head height" and distances in metres | Apple's Core ML conversion (Apache-2.0), 8-bit palettized variant chosen on this Mac: 18.5 ms, 1.2 % from F32 |
| **Everyday** (`everyday/`) | iPhone (Core ML) and server object worker | 80 everyday classes: doors, stairs, windows, cars, chairs… | Ultralytics YOLOv8m pre-trained on Open Images V7, cut here to our 80 classes; per-class routing with YOLO11 and YOLOE in `everyday/results/routing.md` |

The door detector is the only model fine-tuned here and shipped. The Everyday detector was fine-tuned too
(Open Images + LVIS, `everyday/train.py`), but every run was worse than the untrained cut model on held-out photos
(partly labelled datasets: see `everyday/federated.py` and the notes in `train.py`), so the cut model ships.

## Door detector — short version

```bash
cd models/door-yolo
uv sync                                  # own virtualenv (torch pinned for the Core ML export)
uv run python fetch_dataset.py           # Open Images "Door" images + YOLO labels  (~1 GB)
uv run python train.py --measure         # time one epoch, get a suggested epoch count
uv run python train.py --epochs <N>      # fine-tune on the Mac GPU (MPS)
uv run python evaluate.py                # held-out metrics -> export/metrics.json
uv run python export_coreml.py           # export/DoorYOLO.mlpackage for the iPhone app
uv run python export_tensorrt.py         # ONNX; TensorRT only on an NVIDIA GPU host
uv run pytest                            # converter tests
```

See [door-yolo/README.md](door-yolo/README.md) for the dataset, results and limits.

## What is committed

- `door-yolo/export/DoorYOLO.mlpackage` — the Core ML model the iOS app bundles
- `door-yolo/export/door-yolo.pt` — the same model for the server (PyTorch, ~5 MB)
- `door-yolo/export/*.json` — dataset statistics, training facts, metrics, Core ML smoke test

Datasets (`data/`), training runs (`runs/`), downloaded base checkpoints (`weights/`) and ONNX /
TensorRT files are not committed; the scripts recreate them.
