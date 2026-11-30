# Fine-tune round 1: Claude as teacher, the phone's detector as student

**Verdict (2026-11-30): no measurable gain on the held-out photos.** The fine-tuned model is a tie with the
shipped YOLOE-Blinder on the 23 test photos (mAP50 58.1 → 59.0, paired 95% range −4.3 to +5.9). It is more
conservative: precision at the phone's 0.4 goes up (+4.6, better in 97% of resamples), recall goes slightly down,
and it lost about 1 point on COCO / LVIS. It was **not** published to `models/apple-detection/export/`. The
verified Core ML candidate is in `models/apple-detection/weights/yoloe/ft1-cls-lr1e-4.mlpackage` (gitignored).
Nothing in `ios-app/` changed.

Code: `finetune/clean.py` (labels), `finetune/evaluate.py` (scoring), `finetune/train.py`, `finetune/export.py`,
`finetune/py.sh` (runs them in `models/door-yolo`'s env plus YOLOE's extras; no pyproject / lock changed).
Outputs: `data/ft1/` (gitignored): cleaned dataset, `runs/`, `eval/report_test.json`, `eval/report_val.json`,
`eval/forget_cls-lr1e-4.json`.

## 1. Data

The 300 Open Images photos Claude labelled before the account's usage limit (README "The big run"): train 243,
val 34, **test 23 (held out: never used for training, tuning, early stopping or choosing a run)**. 3,168 boxes,
922 distinct names. How a box was made: Claude (Opus 5.5) named the objects, **YOLOE-11m drew the box** from that
name as a text prompt, Claude checked the crop (yes / no / "it's actually X").

## 2. Cleaning: 922 names → 63 classes

`finetune/clean.py`, an explicit table, no fuzzy matching:

- **Merge near-synonyms that a blind user would want spoken the same way** (215 Claude names → 75 canonical
  names). Examples: cabinet ← wall / upper / lower / base / kitchen / display / vanity cabinet; car ← car, suv,
  taxi; chair ← chair, office / dining / folding / plastic chair; pillow ← pillow, throw pillow, cushion;
  power socket ← electrical outlet / socket, wall outlet; streetlight ← street light, street lamp, lamp post;
  ceiling light ← ceiling light, recessed / track / pendant light; lamp ← wall lamp, wall light, sconce,
  table / desk / floor lamp; truck ← truck, pickup truck, fire truck.
- **Parts are not merged into the whole** ("cabinet door", "faucet handle", "car window", "drawer handle"): their
  boxes cover only the part and would teach wrong boxes. They are dropped.
- **Every canonical name is a YOLOE-Blinder label** (`export/yoloe_labels.json`), so training uses the phone's own
  text prompts and the full 1,360-name list can be fused back. Where Claude's word is missing from the vocabulary,
  the nearest label is used: bookshelf → **bookcase**, number plate → **license plate**, van → **minivan** (the
  vocabulary has no plain "van"; judgement call, kept separate from car), picture frame / framed picture / photo
  frame → **painting** (no "picture frame" label). Names with no sensible label (building, house, roof rack,
  computer tower, wall panel...) are dropped.
- **Keep classes with ≥ 8 boxes in TRAIN** (counted on train only): **63 classes survive** (of 75).
  Just under the bar: nightstand 7, basket 7, sofa 6, window blinds 6, toilet 6, eyeglasses 6, microphone 6,
  laptop 5, flag 5, dishwasher 5, locker 5, pen 3.
- Kept boxes: train 1,639 / 2,646 (62%), val 180 / 299, **test 119 / 223**. Dropped boxes become unlabelled
  background. Full list with per-split counts: `data/ft1/classes_ft1.json`.

Largest classes (train boxes): person 209, cabinet 115, car 103, window 71, chair 69, book 58, ceiling light 55,
faucet 45, bookcase 41, table 40, bottle 35, sink 34, box 32, pillow 30 ... 19 classes have 8-11 boxes.

## 3. Method

**Student: YOLOE-11m (the phone's YOLOE-Blinder), fine-tuned with its text embeddings fixed.** Ultralytics'
text-prompt YOLOE trainer (`YOLOETrainerFromScratch`, YOLOE's own pre-training recipe) on our one dataset,
starting from `yoloe-11m-seg.pt` loaded into the detect architecture (mask branch not loaded, as
`yoloe_blinder.detect_only` does). The class head is **not fused** during training: each image gets the MobileCLIP
embeddings of the 63 names (positives + negatives), and a box's class score is the contrastive product of its
visual embedding and the text embedding. MobileCLIP and the head's text projection (`reprta`) are frozen, so the
shipped model's 1,360 embeddings stay valid (`export.py` asserts they match the cached ones, |diff| < 1e-3). After training,
`set_classes(1,360 names)` fuses the whole vocabulary back, and every name the fine-tune never saw still works.
YOLO11m was not fine-tuned: it can name only 22 of the 63 classes and would lose the open vocabulary.

Augmentation for a blind user's handheld phone, on top of Ultralytics' mosaic / flip / HSV: rotation ±10°,
scale 0.6, brightness (hsv_v) 0.5, and a `HandheldCamera` transform: motion blur (p 0.3, 5-15 px, any
direction), low light = gamma 1.4-2.6 darkening + sensor noise (p 0.3), defocus blur (p 0.15). No vertical flip.
AdamW, cosine schedule, batch 8, 640 px, M5 GPU (`device="mps"`). Early stopping and `best.pt` from the
validation split (Ultralytics' YOLOE text-prompt validator).

**What was tried** (val = 34 photos, Ultralytics validator, letterboxed; the untouched model scores
**mAP50 69.6 / mAP50-95 67.3** there):

| Run | Trained | lr0 | Epochs run | Best val mAP50 / 50-95 | Minutes |
|---|---|---|---|---|---|
| `neck` | neck + whole detect head (backbone frozen) | 5e-4 | 6 (disk guard) | 71.1 / 61.6 (epoch 1); later epochs mAP50 up to 74.9 but 50-95 down to 49-59 | 5.8 |
| `cls` | classification side only (cv3 + cv4) | 1e-3 | 9 (early stop) | 75.9 / 75.0 at epoch 1, then unstable (43.6 at epoch 4) | 6.2 |
| **`cls-lr1e-4`** (chosen) | classification side only | 1e-4 | 11 (disk guard) | **76.8 / 75.8**, still rising | 8.5 |

Total GPU training **20.5 min** (plus ~3 min of crashed starts), inside the 90-minute budget.

Why classification only: **the label boxes are YOLOE-11m's own boxes.** Claude chose which ones to keep and what to
call them, but never moved a box. There is no new box geometry to learn, and training the box branch / neck only
drifts away from it. The `neck` run showed exactly that: mAP50-95 fell from 67.3 to 49-62 while mAP50 rose a little. So the
chosen run freezes the backbone, the neck and the box branch (cv2), and trains only the visual-embedding branch
(cv3) and the contrastive scale / bias (cv4).

Two runs were stopped by a **disk guard** I added (stop cleanly below 2 GB free). The Mac's disk was 99% full
before training started, and swap (up to 14.5 GB) plus other jobs on the machine (an iOS device build, the
Colima VM) pushed it to 0 GB once, which crashed a run mid-checkpoint. Nothing was deleted to make room. The
chosen run was still improving on val when the guard stopped it at epoch 11.

## 4. Before / after on the held-out test photos

How it is scored (`finetune/evaluate.py`): the **Core ML** models, run the way the phone runs them (photo
stretched to 640×640 = Vision `.scaleFill`, iouThreshold 0.45, arg-max label per box). Model labels map to the 63
classes (the class's own vocabulary name plus explicit aliases like "tv" → television, "couch" → sofa; COCO names
for YOLO11), same-class boxes with IoU ≥ 0.7 are merged as the app does. COCO-style AP (101-point) over classes
with ≥ 1 test box; P / R at the phone's 0.4 pooled over all boxes (IoU 0.5). **95% range** = 2,000 bootstrap
resamples of the 23 photos, the same resample for every model, so differences are paired. Scorer selftest:
ground truth as detections → 1.0.

**All classes present in test (36 classes, 119 boxes, 23 photos):**

| Model | mAP@0.5 | mAP@0.5:0.95 | P @0.4 | R @0.4 |
|---|---|---|---|---|
| YOLOE-Blinder, shipped (BEFORE) | 58.1 [52.5–71.2] | 50.0 [43.9–62.3] | 56.3 | 48.7 |
| YOLOE-Blinder-ft1 (AFTER) | 59.0 [53.6–71.9] | 50.6 [44.3–62.7] | 60.9 | 47.1 |
| **AFTER − BEFORE (paired)** | **+0.9 [−4.3, +5.9]** | **+0.6 [−3.8, +4.9]** | **+4.6 [−0.2, +8.7]** | **−1.7 [−6.4, +3.5]** |

**The 14 test classes YOLO11 can name** (person, car, chair, book... 59 boxes):

| Model | mAP@0.5 | mAP@0.5:0.95 | P @0.4 | R @0.4 |
|---|---|---|---|---|
| YOLO11m int8, shipped | 64.4 [59.2–82.5] | 55.2 [47.3–70.2] | 58.1 | 61.0 |
| YOLOE-Blinder, shipped (BEFORE) | 62.5 [52.4–80.1] | 55.7 [45.4–71.1] | 54.4 | 62.7 |
| YOLOE-Blinder-ft1 (AFTER) | 59.4 [48.7–77.9] | 51.4 [40.7–69.6] | 58.1 | 61.0 |
| AFTER − BEFORE (paired) | −3.1 [−8.1, +1.9] | −4.3 [−9.5, +0.9] | +3.7 [−1.3, +9.0] | −1.7 [−9.0, +6.4] |

YOLO11m and YOLOE-Blinder are statistically tied on these 14 classes.

**Per class, test** (AP50 / AP50-95, BEFORE → AFTER; n = test boxes). Most classes have 1-2 boxes, so a single
box flips a class between 0 and 100:

| Class | n | BEFORE | AFTER | | Class | n | BEFORE | AFTER |
|---|---|---|---|---|---|---|---|---|
| person | 24 | 76.9 / 63.7 | 76.4 / 63.3 | | handrail | 8 | 65.7 / 46.3 | **37.4 / 12.0** |
| car | 8 | 82.1 / 75.7 | 83.5 / 78.0 | | pillow | 8 | 87.5 / 87.5 | 84.3 / 84.3 |
| cabinet | 7 | 50.9 / 24.4 | **60.7 / 50.8** | | curtain | 6 | 78.4 / 68.1 | 69.8 / 60.7 |
| potted plant | 6 | 54.5 / 46.4 | 60.0 / 48.8 | | ceiling light | 4 | 83.2 / 65.8 | **51.7 / 39.0** |
| chair | 4 | 10.5 / 8.3 | 11.4 / 8.5 | | counter | 4 | 32.8 / 15.3 | 50.5 / 27.9 |
| streetlight | 4 | 60.9 / 49.5 | 66.7 / 53.8 | | truck | 4 | 50.5 / 43.1 | 50.5 / 45.5 |
| sign | 3 | 8.3 / 4.4 | 6.6 / 3.7 | | computer monitor | 2 | 50.5 / 35.3 | 100 / 85.1 |
| bottle | 2 | 83.5 / 80.2 | 66.7 / 60.0 | | door | 1 | 3.1 / 0.3 | 50.0 / 45.0 |
| bed | 1 | 25.0 / 25.0 | 0 / 0 | | 20 other classes | 1-2 each | | mostly unchanged |

Full table: `data/ft1/eval/report_test.json`.

**Validation photos** (34, same harness), for context only. They chose the learning rate and the epoch, so these
numbers are optimistic: mAP50 50.9 → **60.2** (+9.3 [+2.1, +13.8]), mAP50-95 45.9 → 55.4, **P @0.4 57.7 → 79.1**,
R 35.6 → 40.0. The gap between val (+9) and test (+1) is the clearest sign that 34 + 23 photos cannot tell a real
improvement from selection luck.

**Did it forget the other 1,297 names?** `yoloe_blinder.py`'s benchmark, rerun on the fine-tuned Core ML model
(643 COCO val2017 holdout photos; LVIS v1 federated AP on 612 of them):

| | COCO mAP50 | COCO mAP50-95 | @0.4 P / R | LVIS AP | AP50 | APr / APc / APf |
|---|---|---|---|---|---|---|
| shipped YOLOE-Blinder | 51.9 | 36.1 | 76.9 / 50.9 | 24.7 | 35.4 | 1.9 / 19.7 / 26.8 |
| ft1 | 50.2 | 34.7 | 81.3 / 46.2 | 23.6 | 34.1 | 0.0 / 18.9 / 25.6 |

About 1 point lost everywhere: a mild, real forgetting. The precision-up / recall-down shift is the same as on
the test photos.

**Core ML export** (`finetune/export.py export`, checked by `verify`): detection-only Apple NMS pipeline
(`mlProgram` → `nonMaximumSuppression`), int8, spec 7, 21.5 MB, inputs `image` / `iouThreshold` /
`confidenceThreshold` and outputs `confidence` (boxes × 1,360) / `coordinates` **identical to the shipped
model's**, labels identical to `yoloe_labels.json` in the same order. Not copied to `export/` because it is not
better. To publish it anyway: `finetune/py.sh export.py publish --run cls-lr1e-4` (writes
`export/YOLOE-Blinder-ft1.mlpackage` + `export/yoloe_ft1_labels.json`).

## 5. Limitations

- **Tiny test set.** 23 photos, 119 boxes, 36 classes, 23 of them with 1-2 boxes. The 95% ranges are about
  ±5 points on the paired difference and ±10 on each model's mAP. Only differences of 5+ points could show up.
- **The ground-truth boxes were drawn by YOLOE-11m**, the model being tested. The BEFORE model is favoured on box
  overlap (its val mAP50-95 of 67.3 is almost its mAP50), and no fine-tune can learn box geometry from these labels.
  YOLO11m is not favoured that way, and it still ties.
- **Incomplete labels.** An object Claude did not name is unlabelled, so (a) correct detections of it count as
  false positives (precision is a lower bound) and (b) training pushes the 63 names down on it. That pressure
  probably explains why the fine-tune became more conservative (precision up, recall down) on Claude's photos
  and on COCO alike.
- **Domain.** Open Images photos taken by sighted photographers, mostly well framed and lit, not a blind user's
  handheld iPhone. The blur / low-light augmentation only approximates that.
- **Model selection on 34 val photos**, one seed, 11 epochs (the run was stopped by low disk, not by convergence).
- Label mapping judgement calls (van → minivan, picture frame → painting) change what the phone would say.

## 6. Round 2 (~1,500 photos): what to change

1. **A real test set first:** hold out ≥ 150 photos, stratified by scene group, so every evaluated class has
   ≥ 10 test boxes. Report it once, at the end. Add some genuine blind-user iPhone photos (handheld, blurry, dark)
   as a second test set; that is the number that matters for the app.
2. **Give the boxes their own information.** Ground with a different box source (or two grounders and Claude
   picks the better box), and let Claude *correct* a box (tighter / looser / split), not only accept it.
   Otherwise the student can at best copy its own teacher's geometry. Then train the neck + box branch too.
3. **Federated negatives instead of "everything unlabelled is background":** penalise a name only on photos where
   Claude was asked about it. Its "no" verdicts on crops (1,000 in round 1) are hard negatives; other unlabelled
   regions are ignored for that name. This should remove the recall loss seen here.
4. **More classes:** with 5× the photos, about 150-250 names clear ≥ 8 boxes. Keep the merge table and the
   rule that every class is a vocabulary label. Maybe add the most-requested missing names (van, picture frame,
   building) to `big_vocabulary.json` in the same 80-padded slots.
5. **Guard against forgetting:** mix in some COCO / LVIS images with their own labels (replay), and keep the
   COCO / LVIS benchmark as a release gate (no more than 0.5 point lost).
6. **Tune the phone's threshold per name**, not only the weights: on both test sets the main effect of fine-tuning
   was moving the precision / recall trade-off, which a per-class threshold does without retraining.
7. Free disk space before training. The 2 GB guard stops runs on this Mac.

## Reproduce

```bash
python3 models/claude-teacher/finetune/clean.py                       # data/ft1 + classes_ft1.json
F=models/claude-teacher/finetune
$F/py.sh evaluate.py selftest
$F/py.sh evaluate.py predict --model export/YOLOE-Blinder.mlpackage --tag before_yoloe   # (--split val too)
$F/py.sh evaluate.py predict --model export/YOLO11.mlpackage --tag before_yolo11
$F/py.sh train.py --run x --val-only base                             # epoch-0 val reference (69.6 / 67.3)
$F/py.sh train.py --run cls-lr1e-4 --freeze cls --epochs 30 --patience 8 --lr0 1e-4 --hours 0.4
$F/py.sh export.py export --run cls-lr1e-4                            # weights/yoloe/ft1-cls-lr1e-4.mlpackage
$F/py.sh evaluate.py predict --model weights/yoloe/ft1-cls-lr1e-4.mlpackage --tag after_cls
$F/py.sh evaluate.py report --tags before_yoloe,after_cls,before_yolo11 --out $PWD/models/claude-teacher/data/ft1/eval/report_test.json
$F/py.sh export.py forget --model weights/yoloe/ft1-cls-lr1e-4.mlpackage --tag cls-lr1e-4
```

(`py.sh` runs from `models/apple-detection`, so model paths are relative to it and `--out` should be absolute.)
