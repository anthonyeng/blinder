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

## YOLO11 vs YOLOv3

Apple's YOLOv3 dates from 2018. `compare_yolo11.py` exports Ultralytics **YOLO11** n, s and m to
Core ML (640 x 640, `nms=True`, fp16 and 8-bit k-means palettized weights) and scores them against the
current `export/YOLOv3.mlmodel` the same way the phone runs them: Core ML with the Neural Engine
allowed, every photo stretched to the model input (Vision's `.scaleFill`), iouThreshold 0.45,
YOLOv3's darknet names mapped to COCO names, and pycocotools' COCOeval for the metrics.

**The test images are unseen by both models.** YOLO11 was trained on COCO train2017, so all of
val2017 is new to it. YOLOv3 is not: pjreddie's darknet model was trained on "trainvalno5k" (COCO
2014 train+val minus a 5,000-image hold-out list), and **4,357 of the 5,000 val2017 images were
YOLOv3 training images**. The headline set is therefore the **643 val2017 images in darknet's
hold-out list** (4,332 objects; the list comes from a GitHub copy, since pjreddie.com no longer
serves it, and three independent copies are identical).

Holdout set, 643 images. mAP in %, "standard" = confidence 0.001 (how published mAPs are
measured); "@ 0.4" = only what the phone reports (confidence ≥ 0.4). Precision and recall at 0.4,
IoU ≥ 0.5. Speed = mean `MLModel.predict` time on this Mac (M5) over 1,079 images (after 10 warm-up).

| Model | Size MB | Input | ms / image | mAP@0.5 | mAP@0.5:0.95 | mAP@0.5 @ 0.4 | mAP@0.5:0.95 @ 0.4 | Precision @ 0.4 | Recall @ 0.4 |
|---|---|---|---|---|---|---|---|---|---|
| YOLOv3 int8 (Apple, current) | 62.2 | 416 | 13.5 | 58.3 | 32.8 | 45.0 | 27.3 | 82.0 | 51.3 |
| YOLO11n fp16 | 5.5 | 640 | 1.9 | 56.6 | 39.2 | 39.1 | 29.9 | 86.3 | 42.4 |
| YOLO11n int8 | 2.9 | 640 | 1.9 | 56.4 | 38.9 | 38.9 | 29.7 | 86.1 | 42.6 |
| YOLO11s fp16 | 19.1 | 640 | 3.4 | 61.9 | 44.8 | 47.1 | 36.7 | 85.0 | 50.5 |
| YOLO11s int8 | 9.7 | 640 | 3.4 | 61.5 | 44.6 | 47.1 | 36.8 | 85.0 | 50.2 |
| YOLO11m fp16 | 40.5 | 640 | 9.5 | 66.3 | 49.5 | 52.5 | 41.8 | 84.7 | 56.4 |
| **YOLO11m int8 (chosen)** | **20.4** | 640 | **6.4** | **66.8** | **50.0** | **52.5** | **41.8** | **85.0** | **56.5** |

At the phone's 0.4 threshold, YOLO11m int8 finds 2,448 of the 4,332 objects with 432 false
detections; YOLOv3 finds 2,221 with 486. That is +17 points of mAP@0.5:0.95, +8.5 points of mAP@0.5,
+3 points of precision and +5 points of recall, in a file 3 times smaller that runs twice as fast on
this Mac.

**Why the holdout matters**, on a random 500 val2017 images (seed 0; 436 of them YOLOv3 training images):

| Model | mAP@0.5 random 500 | mAP@0.5:0.95 random 500 | mAP@0.5 holdout | mAP@0.5:0.95 holdout |
|---|---|---|---|---|
| YOLOv3 int8 (Apple) | 67.0 | 37.3 | 58.3 | 32.8 |
| YOLO11m int8 | 64.2 | 47.6 | 66.8 | 50.0 |

On images it was trained on, YOLOv3 even seems to beat YOLO11m at mAP@0.5; on unseen images it drops
8.7 points and loses by 8.5. Every YOLO11 model scores 2 to 4 points *higher* on the holdout, so if
anything the holdout is the easier set: the YOLOv3 drop is memorisation, not harder photos.

**Choice:** the best holdout mAP@0.5:0.95 that runs in ≤ 25 ms on this Mac and is ≤ 45 MB →
**YOLO11m int8**, copied to `export/YOLO11.mlpackage` (20.4 MB). The 8-bit weights cost nothing
measurable compared with fp16 (the differences, ≤ 0.5 point, are noise on 643 images) and halve
the size. YOLO11s int8 (9.7 MB, 3.4 ms) is the fallback if the phone needs more headroom.

**`export/YOLO11.mlpackage`, checked:**
- Input `image`, 640 x 640 RGB (`.scaleFill` stretches the camera frame to it).
- A Core ML pipeline: `mlProgram` → `nonMaximumSuppression`, outputs `confidence` (boxes x 80) and
  `coordinates` (boxes x 4, centre x, y, width, height normalised to the image), like YOLOv3. Vision
  returns `VNRecognizedObjectObservation`.
- Class labels: the 80 COCO names in COCO order (`motorcycle`, `couch`, `tv`, `dining table`,
  `potted plant`, `airplane`: no darknet names, so the app's darknet → COCO mapping does nothing for it).
- `iouThreshold` and `confidenceThreshold` inputs with the same names as YOLOv3, so the app's
  `featureProvider` (0.45, 0.4) applies unchanged. One difference: Apple's YOLOv3 marks them optional,
  this export marks them required (its descriptions still say "optional"); a Core ML prediction
  without them still ran on this Mac and used the built-in defaults, **IoU 0.7 and confidence
  0.25**, so the app must keep passing both.
- Spec version 7 (mlProgram with palettized weights: iOS 16+; the app targets iOS 26).
- **Licence: AGPL-3.0** (Ultralytics, like `models/door-yolo`), not MIT like YOLOv3. Fine for this
  course project; a commercial release needs an Ultralytics Enterprise licence or another model.

**Limits:** speed is measured on an M5 Mac, not on an iPhone (the order holds, the milliseconds will
differ: check Settings → Status). YOLO11 is scored with stretched photos, as the phone feeds it; its
published mAPs (letterboxed, full val2017; 51.5 mAP@0.5:0.95 for YOLO11m) are a little higher.
YOLOv3 runs at its fixed 416 x 416 input. 643 images are a modest test: read differences under about
1 point as ties. Raw numbers, settings and metadata: `export/yolo11_vs_yolov3.json`.

## Reproduce

```bash
uv sync
uv run python fetch_models.py --fp16   # downloads to weights/ (gitignored), copies the 2 shipped models to export/
uv run python embed_vocabulary.py      # export/VocabularyEmbeddings.bin from shared/vocabulary.json
uv run python calibrate_clip.py        # export/clip_calibration.json (needs models/door-yolo/data)
uv run python compare_yolo.py          # export/yolo_int8_vs_fp16.json

# YOLO11 vs YOLOv3 (yolo11{n,s,m}.pt from github.com/ultralytics/assets/releases/tag/v8.3.0 in models/weights/yolo/)
uv run --project ../door-yolo --no-sync --with scikit-learn python compare_yolo11.py export  # weights/yolo11/
uv run python compare_yolo11.py fetch                          # data/: COCO val2017 annotations + 1,079 images
uv run --with pycocotools python compare_yolo11.py bench --pick  # export/yolo11_vs_yolov3.json + YOLO11.mlpackage
```

Re-run `embed_vocabulary.py` whenever `shared/vocabulary.json` changes (the app test
`VocabularyTests` fails when an id has no embedding). The tokenizer is OpenAI CLIP's BPE
(`openai/clip-vit-base-patch32` from Hugging Face), as MobileCLIP uses it.
