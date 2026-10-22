# Item detection models (`apple-detection`)

Two of Apple's own Core ML models give the iPhone the names of the things around the user,
offline, on the Neural Engine (docs/API.md → "Item detection"):

| Model | Source | Licence | In the app |
|---|---|---|---|
| **YOLOv3**, 8-bit (k-means LUT) | [huggingface.co/apple/coreml-YOLOv3](https://huggingface.co/apple/coreml-YOLOv3) `YOLOv3Int8LUT.mlmodel` | MIT (model card) | `export/YOLOv3.mlmodel`, **62.2 MB** |
| **MobileCLIP-S0** image encoder | [huggingface.co/apple/coreml-mobileclip](https://huggingface.co/apple/coreml-mobileclip) `mobileclip_s0_image.mlpackage` | Apple ML Research Model licence | `export/MobileCLIPImage.mlpackage`, **22.9 MB** |
| MobileCLIP-S0 text encoder | same repo, `mobileclip_s0_text.mlpackage` | same | **not shipped** (84.9 MB): used once on the Mac |
| Vocabulary text embeddings | made here by `embed_vocabulary.py` | — | `export/VocabularyEmbeddings.bin`, **149 KB** |

> **MobileCLIP licence — read before shipping.** The weights are licensed for *research purposes
> only* ("non-commercial scientific research and academic development"; no "commercial
> product or service"). Using them in this course project is fine. **They must be replaced
> before Blinder is sold or used commercially** (for example by a CLIP model with a
> commercial licence). Redistribution must include the licence and the notice "Apple Machine
> Learning Research Model is licensed under the Apple Machine Learning Research Model License
> Agreement." The full text is in [`LICENSE_MobileCLIP_MODELS.txt`](LICENSE_MobileCLIP_MODELS.txt).
> YOLOv3 (Apple's conversion of pjreddie's darknet model) is MIT.

## How the phone uses them (ios-app/Blinder/Detection/)

- **YOLOv3**, about 5 times a second, on the frame the phone streams (faces already blurred):
  80 COCO objects with boxes, confidence ≥ 0.4. Apple's model uses the darknet/VOC names
  (`motorbike`, `sofa`, `tvmonitor`, `diningtable`, `pottedplant`, `aeroplane`); the app maps them to
  COCO names, then to vocabulary ids through the `coco` field of `shared/vocabulary.json`. Labels
  outside the vocabulary (elephant, kite…) are dropped.
- **MobileCLIP image encoder**, about twice a second, on the whole frame and a 3x3 grid (10 regions,
  each stretched to 256x256 like Vision's `.scaleFill`). Each region's embedding is compared (cosine)
  with the text embeddings of the current **focus** ids plus 9 background prompts ("a plain wall",
  "the floor", "a street"…); a softmax over `100 × cosine` gives a probability, and a region names an
  item when that probability is **≥ 0.4**. A grid match carries its cell as `box`; a whole-frame match
  has `box: null`. At most 5 such items per packet.

## Results

**Int8 vs FP16 YOLOv3** (`compare_yolo.py`, 120 held-out Open Images photos, confidence 0.4):
Int8 found 161 objects, FP16 162; **98.8 %** of the FP16 detections are also found by Int8 (same
label, IoU ≥ 0.5). Half the size for no visible loss → the app ships Int8.

**MobileCLIP threshold** (`calibrate_clip.py`, the 244 held-out photos of models/door-yolo, 195 with
doors and 49 without, every photo scored like the phone does it; only "door" has ground truth):

| Probability ≥ | Grid cells with a door: found | Door-free photos: cells wrongly named "door" | Named "door" and right |
|---|---|---|---|
| 0.2 | 74 % | 2.3 % | 59 % |
| 0.3 | 70 % | 1.4 % | 63 % |
| **0.4 (chosen)** | **65 %** | **1.1 %** | **66 %** |
| 0.5 | 62 % | 0.5 % | 68 % |
| 0.7 | 54 % | 0.2 % | 73 % |

Chosen rule: the lowest threshold with ≤ 2 % wrong "door" regions on door-free photos and ≥ 65 %
precision. ("Named door and right" counts a cell beside a door as wrong even when it shows part of the
door, so it is pessimistic.) The whole frame alone is much weaker (36 % of door photos at 0.2): the grid
is what finds doors. Full numbers: `export/clip_calibration.json`.

**Speed on this Mac (M5, Core ML, Neural Engine allowed):** YOLOv3 14.8 ms per frame, MobileCLIP-S0
2.9 ms per region (≈ 30 ms for the 10 regions). The phone's rates are shown in the app's
Settings → Status.

## Reproduce

```bash
uv sync
uv run python fetch_models.py --fp16   # downloads to weights/ (gitignored), copies the 2 shipped models to export/
uv run python embed_vocabulary.py      # export/VocabularyEmbeddings.bin from shared/vocabulary.json
uv run python calibrate_clip.py        # export/clip_calibration.json (needs models/door-yolo/data)
uv run python compare_yolo.py          # export/yolo_int8_vs_fp16.json
```

Re-run `embed_vocabulary.py` whenever `shared/vocabulary.json` changes (the app test
`VocabularyTests` fails when an id has no embedding). The tokenizer is OpenAI CLIP's BPE
(`openai/clip-vit-base-patch32` from Hugging Face), as MobileCLIP uses it.
