# Phone today vs Everyday, per class (Core ML, held-out photos)

Written by `evaluate.py --phone-report` from `eval-coreml.json`. Everyday.mlpackage here is the UNTRAINED starting model (YOLOv8m-oiv7 with its head mapped to our 80 classes); rerun after the trained export replaces it.

Everyday model scored: `Everyday.mlpackage`, weights written 2026-12-01 11:29 (sha256 e646df2ff468).

How: the three `.mlpackage` files in `models/apple-detection/export`, run with coremltools on the Mac's CPU + Neural Engine as the phone runs them: photo stretched to 640x640 (Vision `.scaleFill`), Apple NMS with iouThreshold 0.45 and confidenceThreshold 0.001, one label per box (the arg-max, Vision's `labels[0]`), at most 300 boxes. Labels map to our 80 classes by name (our label, its Open Images, LVIS and COCO names; `classes.py`), and YOLOE's also by the app's vocabulary id (its "phone", "fridge", "plant", "eyeglasses", "keys", "keychain" are announced as the same items). AP50 per class; mAP50 = mean over the classes with ground truth. A model with no label for a class scores 0 there (shown as `-`).

- `test`: 1,238 Open Images photos, every class with boxes there.
- `test_lvis`: 1,863 LVIS photos, 11 classes, federated (a class counts on a photo only if LVIS verified it there).

**Phone today = per class, the better of YOLO11 and YOLOE. This is an upper bound on today's merged output**, not what the app scores: the app keeps YOLO11's boxes for the classes YOLO11 knows and uses YOLOE only for the rest (`ItemDetector.mergedOpen`), so it cannot pick the better model per class.

## Overall

| split | classes | YOLO11 | YOLOE | phone today (max) | Everyday | Everyday - phone today |
|---|---:|---:|---:|---:|---:|---:|
| test | 76 | 0.324 | 0.351 | 0.420 | 0.563 | +0.143 |
| test_lvis | 11 | 0.318 | 0.369 | 0.443 | 0.149 | -0.294 |

## Where Everyday loses to phone today (largest gap first; gaps under 0.0005 count as ties; a class with few boxes is a noisy AP)

### test: Everyday loses on 21 of 76 classes

- stove (16 boxes): 0.295 vs 0.680 (-0.385; better today: YOLOE)
- stop sign (6 boxes): 0.631 vs 0.995 (-0.364; better today: YOLO11)
- traffic light (32 boxes): 0.584 vs 0.914 (-0.330; better today: YOLO11)
- truck (29 boxes): 0.544 vs 0.803 (-0.258; better today: YOLO11)
- fork (23 boxes): 0.283 vs 0.525 (-0.243; better today: YOLO11)
- spoon (42 boxes): 0.315 vs 0.537 (-0.222; better today: YOLO11)
- bench (3 boxes): 0.034 vs 0.243 (-0.209; better today: YOLO11)
- microwave (12 boxes): 0.205 vs 0.362 (-0.157; better today: YOLO11)
- person (635 boxes): 0.505 vs 0.652 (-0.147; better today: YOLO11)
- washing machine (26 boxes): 0.546 vs 0.682 (-0.137; better today: YOLOE)
- vase (43 boxes): 0.406 vs 0.534 (-0.129; better today: YOLOE)
- toilet paper (3 boxes): 0.000 vs 0.103 (-0.103; better today: YOLOE)
- refrigerator (27 boxes): 0.569 vs 0.662 (-0.093; better today: YOLO11)
- suitcase (26 boxes): 0.386 vs 0.467 (-0.081; better today: YOLO11)
- sink (23 boxes): 0.468 vs 0.541 (-0.073; better today: YOLO11)
- laptop (48 boxes): 0.616 vs 0.655 (-0.038; better today: YOLO11)
- bed (34 boxes): 0.798 vs 0.826 (-0.027; better today: YOLO11)
- shelf (107 boxes): 0.061 vs 0.079 (-0.018; better today: YOLOE)
- couch (46 boxes): 0.601 vs 0.618 (-0.017; better today: YOLO11)
- plate (59 boxes): 0.441 vs 0.455 (-0.014; better today: YOLOE)
- mobile phone (32 boxes): 0.806 vs 0.815 (-0.009; better today: YOLO11)

### test_lvis: Everyday loses on 11 of 11 classes

- remote control (483 boxes): 0.052 vs 0.710 (-0.658; better today: YOLO11)
- mobile phone (575 boxes): 0.298 vs 0.736 (-0.437; better today: YOLO11)
- scissors (265 boxes): 0.220 vs 0.656 (-0.436; better today: YOLO11)
- stop sign (216 boxes): 0.487 vs 0.859 (-0.372; better today: YOLO11)
- bench (807 boxes): 0.220 vs 0.538 (-0.319; better today: YOLO11)
- wallet (29 boxes): 0.000 vs 0.317 (-0.317; better today: YOLOE)
- headphones (146 boxes): 0.034 vs 0.304 (-0.270; better today: YOLOE)
- towel (445 boxes): 0.029 vs 0.251 (-0.222; better today: YOLOE)
- toilet paper (349 boxes): 0.146 vs 0.251 (-0.105; better today: YOLOE)
- sculpture (442 boxes): 0.152 vs 0.229 (-0.077; better today: YOLOE)
- key (104 boxes): 0.000 vs 0.021 (-0.021; better today: YOLOE)

## Per class, test

| class | boxes | YOLO11 | YOLOE | phone today (max) | Everyday | Everyday - phone today |
|---|---:|---:|---:|---:|---:|---:|
| person | 635 | 0.652 | 0.614 | 0.652 | 0.505 | -0.147 |
| dog | 41 | 0.854 | 0.521 | 0.854 | 0.856 | +0.003 |
| cat | 28 | 0.856 | 0.705 | 0.856 | 0.871 | +0.016 |
| bird | 45 | 0.757 | 0.556 | 0.757 | 0.823 | +0.067 |
| car | 204 | 0.602 | 0.556 | 0.602 | 0.609 | +0.007 |
| bus | 50 | 0.775 | 0.744 | 0.775 | 0.791 | +0.016 |
| truck | 29 | 0.803 | 0.615 | 0.803 | 0.544 | -0.258 |
| bicycle | 57 | 0.517 | 0.560 | 0.560 | 0.759 | +0.199 |
| motorcycle | 31 | 0.758 | 0.485 | 0.758 | 0.758 | -0.000 |
| traffic light | 32 | 0.914 | 0.836 | 0.914 | 0.584 | -0.330 |
| traffic sign | 18 | - | 0.087 | 0.087 | 0.183 | +0.096 |
| stop sign | 6 | 0.995 | 0.878 | 0.995 | 0.631 | -0.364 |
| street light | 59 | - | 0.351 | 0.351 | 0.404 | +0.053 |
| bench | 3 | 0.243 | 0.069 | 0.243 | 0.034 | -0.209 |
| trash can | 30 | - | 0.036 | 0.036 | 0.833 | +0.797 |
| fire hydrant | 16 | 0.959 | 0.959 | 0.959 | 0.995 | +0.036 |
| wheelchair | 47 | - | 0.459 | 0.459 | 0.694 | +0.236 |
| stairs | 41 | - | 0.268 | 0.268 | 0.518 | +0.251 |
| door | 37 | - | 0.059 | 0.059 | 0.205 | +0.146 |
| door handle | 32 | - | 0.005 | 0.005 | 0.268 | +0.263 |
| window | 210 | - | 0.092 | 0.092 | 0.319 | +0.227 |
| cart | 33 | - | 0.000 | 0.000 | 0.616 | +0.616 |
| chair | 77 | 0.406 | 0.359 | 0.406 | 0.558 | +0.151 |
| couch | 46 | 0.618 | 0.594 | 0.618 | 0.601 | -0.017 |
| bed | 34 | 0.826 | 0.757 | 0.826 | 0.798 | -0.027 |
| table | 104 | 0.162 | 0.394 | 0.394 | 0.504 | +0.110 |
| shelf | 107 | - | 0.079 | 0.079 | 0.061 | -0.018 |
| bookcase | 52 | - | 0.127 | 0.127 | 0.611 | +0.484 |
| cabinet | 126 | - | 0.160 | 0.160 | 0.326 | +0.166 |
| lamp | 23 | - | 0.041 | 0.041 | 0.284 | +0.243 |
| light switch | 2 | - | 0.000 | 0.000 | 0.995 | +0.995 |
| mirror | 14 | - | 0.143 | 0.143 | 0.551 | +0.408 |
| clock | 39 | 0.360 | 0.243 | 0.360 | 0.371 | +0.012 |
| vase | 43 | 0.451 | 0.534 | 0.534 | 0.406 | -0.129 |
| houseplant | 36 | 0.351 | 0.202 | 0.351 | 0.422 | +0.071 |
| sculpture | 44 | - | 0.063 | 0.063 | 0.477 | +0.414 |
| sink | 23 | 0.541 | 0.523 | 0.541 | 0.468 | -0.073 |
| toilet | 10 | 0.510 | 0.556 | 0.556 | 0.643 | +0.088 |
| bathtub | 13 | - | 0.563 | 0.563 | 0.775 | +0.213 |
| tap | 34 | - | 0.445 | 0.445 | 0.444 | -0.000 |
| toilet paper | 3 | - | 0.103 | 0.103 | 0.000 | -0.103 |
| refrigerator | 27 | 0.662 | 0.515 | 0.662 | 0.569 | -0.093 |
| microwave | 12 | 0.362 | 0.317 | 0.362 | 0.205 | -0.157 |
| oven | 14 | 0.304 | 0.365 | 0.365 | 0.675 | +0.309 |
| stove | 16 | - | 0.680 | 0.680 | 0.295 | -0.385 |
| kettle | 20 | - | 0.044 | 0.044 | 0.782 | +0.737 |
| washing machine | 26 | - | 0.682 | 0.682 | 0.546 | -0.137 |
| fan | 11 | - | 0.281 | 0.281 | 0.788 | +0.507 |
| bottle | 85 | 0.263 | 0.323 | 0.323 | 0.488 | +0.166 |
| cup | 56 | 0.608 | 0.475 | 0.608 | 0.686 | +0.078 |
| wine glass | 45 | 0.587 | 0.495 | 0.587 | 0.618 | +0.031 |
| bowl | 48 | 0.175 | 0.093 | 0.175 | 0.325 | +0.150 |
| plate | 59 | - | 0.455 | 0.455 | 0.441 | -0.014 |
| knife | 38 | 0.688 | 0.150 | 0.688 | 0.833 | +0.144 |
| fork | 23 | 0.525 | 0.328 | 0.525 | 0.283 | -0.243 |
| spoon | 42 | 0.537 | 0.166 | 0.537 | 0.315 | -0.222 |
| television | 22 | 0.538 | 0.359 | 0.538 | 0.560 | +0.022 |
| laptop | 48 | 0.655 | 0.618 | 0.655 | 0.616 | -0.038 |
| computer monitor | 36 | - | 0.174 | 0.174 | 0.554 | +0.380 |
| computer keyboard | 41 | 0.726 | 0.644 | 0.726 | 0.885 | +0.159 |
| computer mouse | 22 | 0.718 | 0.436 | 0.718 | 0.864 | +0.146 |
| mobile phone | 32 | 0.815 | 0.573 | 0.815 | 0.806 | -0.009 |
| tablet | 7 | - | 0.145 | 0.145 | 0.489 | +0.344 |
| remote control | 10 | 0.764 | 0.555 | 0.764 | 0.775 | +0.011 |
| headphones | 18 | - | 0.113 | 0.113 | 0.659 | +0.545 |
| glasses | 34 | - | 0.538 | 0.538 | 0.740 | +0.202 |
| sunglasses | 41 | - | 0.223 | 0.223 | 0.825 | +0.602 |
| watch | 21 | - | 0.023 | 0.023 | 0.344 | +0.322 |
| handbag | 27 | 0.391 | 0.225 | 0.391 | 0.872 | +0.480 |
| backpack | 23 | 0.474 | 0.467 | 0.474 | 0.733 | +0.259 |
| suitcase | 26 | 0.467 | 0.297 | 0.467 | 0.386 | -0.081 |
| umbrella | 17 | 0.363 | 0.280 | 0.363 | 0.490 | +0.127 |
| coin | 63 | - | 0.029 | 0.029 | 0.869 | +0.840 |
| pen | 38 | - | 0.022 | 0.022 | 0.478 | +0.457 |
| book | 398 | 0.109 | 0.035 | 0.109 | 0.336 | +0.227 |
| box | 49 | - | 0.245 | 0.245 | 0.552 | +0.307 |

## Per class, test_lvis

| class | boxes | YOLO11 | YOLOE | phone today (max) | Everyday | Everyday - phone today |
|---|---:|---:|---:|---:|---:|---:|
| stop sign | 216 | 0.859 | 0.726 | 0.859 | 0.487 | -0.372 |
| bench | 807 | 0.538 | 0.496 | 0.538 | 0.220 | -0.319 |
| sculpture | 442 | - | 0.229 | 0.229 | 0.152 | -0.077 |
| towel | 445 | - | 0.251 | 0.251 | 0.029 | -0.222 |
| toilet paper | 349 | - | 0.251 | 0.251 | 0.146 | -0.105 |
| mobile phone | 575 | 0.736 | 0.620 | 0.736 | 0.298 | -0.437 |
| remote control | 483 | 0.710 | 0.467 | 0.710 | 0.052 | -0.658 |
| headphones | 146 | - | 0.304 | 0.304 | 0.034 | -0.270 |
| wallet | 29 | - | 0.317 | 0.317 | 0.000 | -0.317 |
| key | 104 | - | 0.021 | 0.021 | 0.000 | -0.021 |
| scissors | 265 | 0.656 | 0.373 | 0.656 | 0.220 | -0.436 |

## Classes a model has no label for

- YOLO11 (Core ML): traffic sign, street light, trash can, wheelchair, stairs, door, door handle, window, cart, shelf, bookcase, cabinet, lamp, light switch, mirror, sculpture, bathtub, tap, towel, toilet paper, stove, kettle, washing machine, fan, plate, computer monitor, tablet, headphones, glasses, sunglasses, watch, wallet, key, coin, pen, box
- YOLOE-Blinder (Core ML): none
- Everyday (Core ML): none
