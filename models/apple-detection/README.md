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

## YOLOE-Blinder: 1,360 object names, one offline model

YOLO11 knows only COCO's 80 classes, so a phone charger comes out as "toilet". `yoloe_blinder.py` bakes a
fixed list of **1,360 names** into Ultralytics **YOLOE-11** (YOLO11 with a text-aligned class head). It runs
the MobileCLIP text encoder once on the Mac and fuses the embeddings into the head, so the phone gets an
ordinary fixed-class Core ML detector with no text encoder in it.

**The list** (`big_vocabulary.json`, in model order): the 139 `en` names of `shared/vocabulary.json`, 42
everyday / navigation extras (phone charger, power socket, light switch, door handle, pill bottle, banknote,
white cane, elevator button, price tag…), COCO's 80, the **1,203 LVIS v1** categories (taken from the official
`lvis_v1_val.json`, made readable: `cellular_telephone` → "cell phone", `mouse_(computer_equipment)` →
"computer mouse", `bow_(weapon)` → "bow (weapon)"), and 69 more everyday names (handrail, bollard, turnstile,
power bank, credit card…). Duplicates are removed ignoring case. The total is a multiple of 80 because
Ultralytics pads the class axis to one, and real names are better than the dummy "1300", "1301"… labels it
would add. `export/yoloe_labels.json` lists the labels and maps **161** of them to a `shared/vocabulary.json`
id when they are the same thing ("phone charger" → `charger`, "television" → `tv`, "banknote" → `money`).

**Detection only.** The YOLOE checkpoints (`yoloe-11{s,m}-seg.pt`, ultralytics/assets v8.3.0) are
segmentation models. Ultralytics builds Apple's NMS pipeline, which Vision needs, only for detect models.
`detect_only()` changes the head back to its parent class `YOLOEDetect` and deletes the mask branch
(`proto`, `cv5`). Boxes and class scores are computed exactly as before; masks are not exported. (The
prompt-free `-pf` checkpoints have their own built-in 4,585-tag vocabulary and cannot take a custom list, so
they do not fit here.)

**Results** (`export/yoloe_results.json`). Same harness and the same 643 holdout images as the YOLO11 table
above: Core ML, stretched to 640, IoU 0.45. COCO mAP counts only YOLOE names that *are* a COCO class. LVIS AP
uses the official LVIS v1 val annotations on the **612** of those images that are also LVIS val images.
`lvis.LVISEval` applies the federated rules (`neg_category_ids`, `not_exhaustive_category_ids`).

| Model | MB | ms / img | COCO mAP@0.5 | COCO mAP@0.5:0.95 | @0.4 P / R | LVIS AP | LVIS AP50 |
|---|---|---|---|---|---|---|---|
| YOLO11m int8 (80 classes, current) | 20.4 | 6.4 | 66.8 | 50.0 | 85.0 / 56.5 | – | – |
| YOLOE-11s fp16 | 20.2 | 8.3 | 46.2 | 31.6 | 79.5 / 42.4 | 20.8 | 30.6 |
| YOLOE-11s int8 | 10.3 | 6.9 | 45.7 | 31.4 | 79.4 / 41.9 | 20.8 | 30.8 |
| YOLOE-11m fp16 | 42.5 | 12.7 | 51.9 | 36.2 | 77.0 / 50.6 | 25.1 | 35.7 |
| **YOLOE-11m int8 (chosen)** | **21.5** | **10.8** | **51.9** | **36.1** | **76.9 / 50.9** | **24.7** | **35.4** |
| YOLOE-11m int8, class-agnostic NMS | 21.5 | 10.0 | 47.2 | 33.3 | 78.9 / 48.5 | 17.9 | 25.1 |

How to read it:
- **On COCO's own 80 classes, YOLOE-Blinder is weaker than YOLO11m**: −14 points of mAP@0.5:0.95 and −6
  points of recall at 0.4. Part of that is the scoring, not the model. Many correct answers are not COCO
  names ("wall clock", "armchair", "mug", "minivan"), and they count as misses here. Also counting obvious
  sub-kinds (`COCO_KIND_OF`) adds only about 0.5 point, so most of the gap is real. In exchange, almost half
  of what it reports at 0.4 (2,571 of 5,726 detections, about 9 per photo) is something YOLO11 cannot name
  at all.
- **LVIS AP 24.7** is the open-vocabulary score: a 1,203-category detector, all 1,203 present in the label
  list. Rare categories (APr) are near 0 on 612 images, because there are too few examples to measure them.
- **int8 = fp16** within noise, at half the size → int8. Class-agnostic NMS (one label per box) costs 7
  LVIS points, because near-synonyms then compete for the box. The chosen export keeps **per-class NMS**,
  so the same object can come back under two close names (`door` 0.50 and `garage door` 0.50 on one box in
  the qualitative file). The app should merge boxes with IoU ≥ 0.7 and keep the higher score.
- At the phone's 0.4, LVIS AP drops to 14.5. YOLOE's scores for the long tail are lower, and the app may
  want a lower threshold for non-COCO names. Not tuned here.

Eyeball check: `export/yoloe_qualitative.md`, the top detections on 20 held-out door photos (annotated
copies in `weights/yoloe/qualitative/`, gitignored).

**`export/YOLOE-Blinder.mlpackage`, checked:**
- Input `image`, 640 x 640 RGB. A Core ML pipeline `mlProgram` → `nonMaximumSuppression`, so Vision returns
  `VNRecognizedObjectObservation`. Outputs `confidence` (boxes x **1,360**) and `coordinates` (boxes x 4,
  centre x, y, width, height, normalised). Spec version 7 (iOS 16+).
- Class labels: the 1,360 names in `yoloe_labels.json` order (`person`, … `phone charger`, … `ceiling fan`).
- `iouThreshold` / `confidenceThreshold` inputs, marked **required** like YOLO11's. Without them, Core ML on
  this Mac used the defaults IoU 0.7 / confidence 0.25, so the app passes 0.45 / 0.4 as for YOLO11.
- 21.5 MB, 10.8 ms per image on this Mac (M5, Neural Engine allowed): within the 60 MB / 30 ms budget.
- **Licence: AGPL-3.0** (Ultralytics), like YOLO11. The text embeddings come from MobileCLIP (Apple ML
  Research licence, see above), used only on the Mac at export time.

**In the app (2026-11-30):** bundled next to YOLO11 (`ios-app/project.yml`), run by `ItemDetector` on the
slower frames only (about 2 per second, with Apple Vision and MobileCLIP; boxes reused for 0.7 s), sent with
`src: "open"`. Its boxes for ids YOLO11 reports are dropped, two boxes with IoU ≥ 0.7 (YOLOE vs YOLOE or vs
YOLO11) keep the higher score, at most 12 boxes in all. Ids: the `vocab_id` when there is one, else the
snake_case of the label (`door_handle`). **Names:** `translate_labels.py` had Claude Haiku 5.5 write French
and Arabic names for the 1,199 labels without a vocabulary id (the 161 others use vocabulary.json's
hand-checked names) → `ios-app/Blinder/Resources/open_vocabulary.json`, `{id: {en, fr, ar}}`; 12 requests of
100 names, structured JSON output, Arabic re-asked at higher effort when it came back half in Latin
letters; **$0.03** in all. 20 random names spot-checked by eye, no wrong sense found. On this Mac (M5, Core
ML, Neural Engine allowed, one 640 x 640 photo, mean of 100 after 10 warm-up): YOLO11 6.8 ms, YOLOE
10.6 ms, both in a row 17.3 ms; at 5 YOLO11 + 2 YOLOE runs a second that is about 55 ms of model time per
second instead of 34.

Reproduce: see the top of `yoloe_blinder.py` (`vocab`, `export`, `bench --pick yoloe-11m-int8`, `look`; needs
the door-yolo env plus `clip`, scikit-learn, pycocotools and lvis, and `data/lvis_v1_val.json` from
dl.fbaipublicfiles.com/LVIS/lvis_v1_val.json.zip).

## Depth Anything V2 Small: distances, step down, head height (2026-12-02)

Apple's Core ML conversion of **Depth Anything V2 Small** ([huggingface.co/apple/coreml-depth-anything-v2-small](https://huggingface.co/apple/coreml-depth-anything-v2-small),
revision `cfef6f6`) gives *relative* depth from the normal camera; the iPhone 15 has no LiDAR. **Licence:
Apache-2.0** — the model card says so and the package's own metadata says "Apache 2"; upstream, only the
*Small* model is Apache-2.0 (Base, Large and Giant are CC-BY-NC-4.0 and must not be swapped in).

In the app: `export/DepthAnything.mlpackage` (the **F16P8** variant, 25.2 MB), bundled by `ios-app/project.yml`
like Everyday and loaded by name in `ios-app/Blinder/Depth/DepthEstimator.swift` — only once the Settings switch
`feature.depth` is on (it is **off** by default until it has been measured on the phone).

Input `image` 518 x 392 (landscape, fixed), output `depth` 518 x 392 Float16, **normalised to 0…1 in every frame**
(1 = nearest), i.e. relative inverse depth. The phone's portrait frame is **stretched** over the landscape input.
`depth_anything.py padding` compared three ways on 7 landscape photos (the app's room photo + 6 COCO val2017
photos), each against the model's own upright view of the same 9:16 strip (`export/depth_padding.json`):
stretched abs-rel 0.166 / Pearson r 0.989, black bars 0.210 / 0.982, edge pixels repeated 0.579 / 0.948 (two
photos went badly wrong). Black bars also read as a near wall (0.73–0.86) and squeeze the frame's 0…1 range.

**Speed and error on this Mac** (M5, macOS 26.6, coremltools 9.0, `depth_anything.py bench`: one letterboxed
portrait photo per call, 8 warm-up + 60 runs over the app's 4 test photos; error = abs-rel against the F32
model after a scale+shift fit, so only what the app uses counts):

| Variant | MB | ms CPU_AND_NE (median / p90) | ms ALL | abs-rel vs F32 |
|---|---:|---:|---:|---:|
| F32 | 99.2 | 98.9 / 119.2 (no Neural Engine for F32: CPU) | 38.0 | — |
| F16 | 49.8 | 21.3 / 21.9 | 21.1 | 0.0079 |
| **F16P8** (8-bit palettized) | **25.2** | **18.5 / 18.8** | 22.4 | **0.012** |
| F16INT8 | 25.4 | 21.1 / 21.7 | 20.9 | 5.74 (broken output) |
| F16P6 | 19.0 | 18.4 / 18.7 | 21.6 | 0.079 |

**Choice: F16P8** — half the size of F16, the fastest on the Neural Engine, 1.2 % from F32 (F16: 0.8 %); P6 is no
faster and 6.6 times further off, INT8 activations break the output. Apple's card measured F16 at 33.9 ms on an
iPhone 15 Pro Max (A17 Pro); the iPhone 15's A16 has the Neural Engine of the generation before, so a guess is
35–45 ms until `-depthBenchmark` measures it. At ≤ 2.5 runs a second (slow frames only) that is about 100 ms of Neural Engine time per
second, next to YOLO11, Everyday, YOLOE and MobileCLIP — hence the switch, off by default, and the DEBUG
benchmark on the phone (`-depthBenchmark`, see ios-app/README.md) before turning it on for a demo.

**Limits:** relative depth (metres only when a door, person, car… of known size is in the same frame); measured
on a Mac, not on the phone; the warnings were tested on synthetic depth maps (BlinderTests/DepthTests), not on
recorded walks.

Reproduce:

```bash
uv sync
uv run python depth_anything.py fetch                 # 5 variants -> weights/depth/ (gitignored)
uv run python depth_anything.py bench                 # -> export/depth_bench.json
uv run python depth_anything.py padding --images <landscape photos>   # -> export/depth_padding.json
uv run python depth_anything.py export --pick DepthAnythingV2SmallF16P8   # -> export/DepthAnything.mlpackage
```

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
