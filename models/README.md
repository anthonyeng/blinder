# models/

Machine-learning models used by Blinder and the scripts that produce them.

| Model | Runs on | What it does | Where it comes from |
|---|---|---|---|
| **Door detector** (`door-yolo/`) | iPhone (Core ML, Neural Engine) and server object worker | Spots doors for the proactive "Door ahead" hint | Ultralytics YOLO nano, fine-tuned here on the Open Images "Door" class |
| General object detector (COCO, 80 classes) | Server object worker | Labels people, cars, chairs… in kept frames | Ultralytics release weights, downloaded by the server |
| SigLIP 2 | Server embedding worker | Image and question vectors for search by meaning (Qdrant) | Hugging Face, downloaded by the server |
| PaddleOCR (PP-OCRv5) | Server OCR worker | Reads text in EN / FR / AR | PaddleOCR model zoo, downloaded on first use |
| YuNet | Server face guard | Finds faces so they can be blurred (detection only, never identity) | OpenCV model zoo |

Only the door detector is trained in this repository. Everything else is used as published.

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
