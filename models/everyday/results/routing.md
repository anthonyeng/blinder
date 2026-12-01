# Detector routing: which model owns each Everyday class

Written by `routing.py`.

Models (Core ML, run as on the phone by evaluate.py: CPU + Neural Engine, photo stretched to 640x640, Apple NMS iou 0.45, arg-max label, conf 0.001 for AP):

- YOLO11: `models/apple-detection/export/YOLO11.mlpackage`, weights written 2026-11-30 20:23 (sha256 8cb17c257fdc); the phone can name 43 of the 80 classes from it
- Everyday: `models/apple-detection/export/Everyday.mlpackage`, weights written 2026-12-01 14:35 (sha256 1f3b63164962); the phone can name 80 of the 80 classes from it
- YOLOE: `models/apple-detection/export/YOLOE-Blinder.mlpackage`, weights written 2026-11-30 21:14 (sha256 c9846cee7392); the phone can name 80 of the 80 classes from it

**Owner** of a class = the best AP50 on **val** among the models the phone can take the class from (ties: YOLO11, then Everyday). val = 829 Open Images photos (every class scored) + 299 LVIS v1 train photos scored federated (a class counts on a photo only if LVIS verified it present or absent there, `neg_category_ids`). test and test_lvis are never looked at for the choice; they are scored exactly as `evaluate.py` scores them (test: 1,238 Open Images photos; test_lvis: 1,863 LVIS val photos, 11 classes, federated).

Owners: **YOLO11 28, Everyday 38, YOLOE 14** (of 80).

**Routed** score of a class = its owner's AP50 there; **phone today** = YOLO11's AP for the classes the phone gets from YOLO11, YOLOE's for the rest (the app before Everyday). Both are per-class picks, not a run of the merged output: the phone's cross-model dedupe (IoU >= 0.7) and YOLOE's name on another model's box are not modelled. The last row picks the best model per class on the scored split itself, so it is optimistic (an upper bound for routing).

## mAP50

| | test | test_lvis | val |
|---|---:|---:|---:|
| YOLO11 alone | 0.324 | 0.318 | 0.315 |
| YOLOE alone | 0.351 | 0.369 | 0.357 |
| Everyday alone | 0.563 | 0.149 | 0.429 |
| phone today (YOLO11, else YOLOE) | 0.412 | 0.443 | 0.412 |
| routed (owner chosen on val) | 0.573 | 0.411 | 0.518 |
| best per class on this split (optimistic) | 0.603 | 0.443 | 0.518 |

Classes with boxes: test 76, test_lvis 11, val 80.

## Per class

AP50; `-` = the phone cannot take that class from the model; **bold** = owner.

| class | id | owner | val boxes | val YOLO11 | val Everyday | val YOLOE | test YOLO11 | test Everyday | test YOLOE | test routed - today |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| person | `person` | YOLO11 | 513 | **0.626** | 0.474 | 0.596 | 0.652 | 0.505 | 0.614 | +0.000 |
| dog | `dog` | Everyday | 27 | 0.816 | **0.892** | 0.672 | 0.854 | 0.856 | 0.521 | +0.003 |
| cat | `cat` | YOLO11 | 30 | **0.859** | 0.857 | 0.840 | 0.856 | 0.871 | 0.705 | +0.000 |
| bird | `bird` | YOLO11 | 22 | **0.940** | 0.843 | 0.862 | 0.757 | 0.823 | 0.556 | +0.000 |
| car | `car` | Everyday | 137 | 0.527 | **0.562** | 0.484 | 0.602 | 0.609 | 0.556 | +0.007 |
| bus | `bus` | Everyday | 27 | 0.869 | **0.909** | 0.796 | 0.775 | 0.791 | 0.744 | +0.016 |
| truck | `truck` | YOLO11 | 30 | **0.822** | 0.429 | 0.523 | 0.803 | 0.544 | 0.615 | +0.000 |
| bicycle | `bicycle` | Everyday | 50 | 0.532 | **0.593** | 0.494 | 0.517 | 0.759 | 0.560 | +0.242 |
| motorcycle | `motorcycle` | YOLO11 | 56 | **0.718** | 0.598 | 0.675 | 0.758 | 0.758 | 0.485 | +0.000 |
| traffic light | `traffic_light` | YOLO11 | 16 | **0.648** | 0.605 | 0.582 | 0.914 | 0.584 | 0.836 | +0.000 |
| traffic sign | `street_sign` | Everyday | 39 | - | **0.235** | 0.038 | - | 0.183 | 0.087 | +0.096 |
| stop sign | `stop_sign` | YOLO11 | 49 | **0.836** | 0.569 | 0.715 | 0.995 | 0.631 | 0.878 | +0.000 |
| street light | `streetlight` | YOLOE | 81 | - | 0.148 | **0.162** | - | 0.404 | 0.351 | +0.000 |
| bench | `bench` | YOLO11 | 76 | **0.550** | 0.212 | 0.404 | 0.243 | 0.034 | 0.069 | +0.000 |
| trash can | `trash_can` | Everyday | 30 | - | **0.378** | 0.036 | - | 0.833 | 0.036 | +0.797 |
| fire hydrant | `fire_hydrant` | YOLO11 | 13 | **0.914** | 0.759 | 0.845 | 0.959 | 0.995 | 0.959 | +0.000 |
| wheelchair | `wheelchair` | Everyday | 42 | - | **0.721** | 0.565 | - | 0.694 | 0.459 | +0.236 |
| stairs | `stairs` | Everyday | 14 | - | **0.366** | 0.121 | - | 0.518 | 0.268 | +0.251 |
| door | `door` | Everyday | 23 | - | **0.422** | 0.193 | - | 0.205 | 0.059 | +0.146 |
| door handle | `door_handle` | Everyday | 30 | - | **0.159** | 0.059 | - | 0.268 | 0.005 | +0.263 |
| window | `window` | Everyday | 194 | - | **0.201** | 0.053 | - | 0.319 | 0.092 | +0.227 |
| cart | `shopping_cart` | Everyday | 32 | - | **0.629** | 0.018 | - | 0.616 | 0.000 | +0.616 |
| chair | `chair` | YOLO11 | 55 | **0.386** | 0.335 | 0.307 | 0.406 | 0.558 | 0.359 | +0.000 |
| couch | `couch` | YOLO11 | 38 | **0.645** | 0.574 | 0.602 | 0.618 | 0.601 | 0.594 | +0.000 |
| bed | `bed` | YOLO11 | 29 | **0.670** | 0.662 | 0.637 | 0.826 | 0.798 | 0.757 | +0.000 |
| table | `dining_table` | YOLOE | 104 | 0.087 | 0.355 | **0.382** | 0.162 | 0.504 | 0.394 | +0.232 |
| shelf | `shelf` | Everyday | 61 | - | **0.187** | 0.068 | - | 0.061 | 0.079 | -0.018 |
| bookcase | `bookcase` | Everyday | 36 | - | **0.371** | 0.178 | - | 0.611 | 0.127 | +0.484 |
| cabinet | `cabinet` | Everyday | 63 | - | **0.206** | 0.155 | - | 0.326 | 0.160 | +0.166 |
| lamp | `lamp` | YOLOE | 36 | - | 0.223 | **0.269** | - | 0.284 | 0.041 | +0.000 |
| light switch | `light_switch` | Everyday | 1 | - | **0.995** | 0.000 | - | 0.995 | 0.000 | +0.995 |
| mirror | `mirror` | YOLOE | 35 | - | 0.457 | **0.488** | - | 0.551 | 0.143 | +0.000 |
| clock | `clock` | YOLO11 | 37 | **0.530** | 0.501 | 0.370 | 0.360 | 0.371 | 0.243 | +0.000 |
| vase | `vase` | YOLO11 | 33 | **0.703** | 0.694 | 0.604 | 0.451 | 0.406 | 0.534 | +0.000 |
| houseplant | `potted_plant` | Everyday | 65 | 0.214 | **0.422** | 0.204 | 0.351 | 0.422 | 0.202 | +0.071 |
| sculpture | `sculpture` | Everyday | 24 | - | **0.214** | 0.050 | - | 0.477 | 0.063 | +0.414 |
| sink | `sink` | YOLO11 | 41 | **0.744** | 0.211 | 0.582 | 0.541 | 0.468 | 0.523 | +0.000 |
| toilet | `toilet` | YOLOE | 37 | 0.862 | 0.736 | **0.883** | 0.510 | 0.643 | 0.556 | +0.045 |
| bathtub | `bathtub` | YOLOE | 15 | - | 0.423 | **0.817** | - | 0.775 | 0.563 | +0.000 |
| tap | `faucet` | Everyday | 42 | - | **0.348** | 0.341 | - | 0.444 | 0.445 | -0.000 |
| towel | `towel` | YOLOE | 144 | - | 0.001 | **0.124** | - |  |  |  |
| toilet paper | `toilet_paper` | YOLOE | 56 | - | 0.123 | **0.191** | - | 0.000 | 0.103 | +0.000 |
| refrigerator | `refrigerator` | YOLOE | 26 | 0.748 | 0.643 | **0.833** | 0.662 | 0.569 | 0.515 | -0.147 |
| microwave | `microwave` | YOLO11 | 9 | **0.187** | 0.115 | 0.138 | 0.362 | 0.205 | 0.317 | +0.000 |
| oven | `oven` | Everyday | 13 | 0.208 | **0.290** | 0.153 | 0.304 | 0.675 | 0.365 | +0.370 |
| stove | `stove` | YOLOE | 6 | - | 0.176 | **0.528** | - | 0.295 | 0.680 | +0.000 |
| kettle | `kettle` | Everyday | 15 | - | **0.558** | 0.004 | - | 0.782 | 0.044 | +0.737 |
| washing machine | `washing_machine` | YOLOE | 13 | - | 0.598 | **0.803** | - | 0.546 | 0.682 | +0.000 |
| fan | `fan` | Everyday | 13 | - | **0.713** | 0.341 | - | 0.788 | 0.281 | +0.507 |
| bottle | `bottle` | YOLO11 | 59 | **0.303** | 0.192 | 0.238 | 0.263 | 0.488 | 0.323 | +0.000 |
| cup | `cup` | YOLO11 | 51 | **0.488** | 0.336 | 0.409 | 0.608 | 0.686 | 0.475 | +0.000 |
| wine glass | `wine_glass` | Everyday | 42 | - | **0.663** | 0.402 | - | 0.618 | 0.495 | +0.123 |
| bowl | `bowl` | Everyday | 24 | 0.180 | **0.351** | 0.180 | 0.175 | 0.325 | 0.093 | +0.150 |
| plate | `plate` | YOLOE | 41 | - | 0.318 | **0.318** | - | 0.441 | 0.455 | +0.000 |
| knife | `knife` | Everyday | 28 | 0.439 | **0.745** | 0.115 | 0.688 | 0.833 | 0.150 | +0.144 |
| fork | `fork` | YOLO11 | 27 | **0.633** | 0.509 | 0.346 | 0.525 | 0.283 | 0.328 | +0.000 |
| spoon | `spoon` | YOLO11 | 51 | **0.509** | 0.274 | 0.256 | 0.537 | 0.315 | 0.166 | +0.000 |
| television | `tv` | YOLO11 | 36 | **0.576** | 0.434 | 0.435 | 0.538 | 0.560 | 0.359 | +0.000 |
| laptop | `laptop` | YOLO11 | 58 | **0.837** | 0.762 | 0.704 | 0.655 | 0.616 | 0.618 | +0.000 |
| computer monitor | `computer_monitor` | Everyday | 59 | - | **0.676** | 0.199 | - | 0.554 | 0.174 | +0.380 |
| computer keyboard | `keyboard` | Everyday | 64 | 0.717 | **0.726** | 0.594 | 0.726 | 0.885 | 0.644 | +0.159 |
| computer mouse | `mouse` | YOLO11 | 32 | **0.645** | 0.335 | 0.572 | 0.718 | 0.864 | 0.436 | +0.000 |
| mobile phone | `cell_phone` | YOLO11 | 39 | **0.795** | 0.594 | 0.642 | 0.815 | 0.806 | 0.573 | +0.000 |
| tablet | `tablet` | Everyday | 4 | - | **0.232** | 0.122 | - | 0.489 | 0.145 | +0.344 |
| remote control | `remote` | YOLO11 | 75 | **0.674** | 0.015 | 0.396 | 0.764 | 0.775 | 0.555 | +0.000 |
| headphones | `headphones` | Everyday | 67 | - | **0.211** | 0.110 | - | 0.659 | 0.113 | +0.545 |
| glasses | `glasses` | Everyday | 32 | - | **0.587** | 0.492 | - | 0.740 | 0.538 | +0.202 |
| sunglasses | `sunglasses` | Everyday | 27 | - | **0.648** | 0.156 | - | 0.825 | 0.223 | +0.602 |
| watch | `watch` | Everyday | 37 | - | **0.236** | 0.037 | - | 0.344 | 0.023 | +0.322 |
| handbag | `handbag` | Everyday | 41 | 0.310 | **0.470** | 0.134 | 0.391 | 0.872 | 0.225 | +0.480 |
| backpack | `backpack` | Everyday | 33 | 0.417 | **0.482** | 0.275 | 0.474 | 0.733 | 0.467 | +0.259 |
| suitcase | `suitcase` | YOLO11 | 50 | **0.368** | 0.073 | 0.127 | 0.467 | 0.386 | 0.297 | +0.000 |
| umbrella | `umbrella` | YOLO11 | 37 | **0.418** | 0.299 | 0.275 | 0.363 | 0.490 | 0.280 | +0.000 |
| wallet | `wallet` | YOLOE | 19 | - | 0.000 | **0.419** | - |  |  |  |
| key | `keys` | YOLOE | 59 | - | 0.000 | **0.001** | - |  |  |  |
| coin | `coin` | Everyday | 52 | - | **0.474** | 0.122 | - | 0.869 | 0.029 | +0.840 |
| pen | `pen` | Everyday | 95 | - | **0.282** | 0.200 | - | 0.478 | 0.022 | +0.457 |
| book | `book` | Everyday | 333 | 0.137 | **0.204** | 0.037 | 0.109 | 0.336 | 0.035 | +0.227 |
| scissors | `scissors` | YOLO11 | 93 | **0.505** | 0.165 | 0.211 |  |  |  |  |
| box | `box` | Everyday | 55 | - | **0.362** | 0.222 | - | 0.552 | 0.245 | +0.307 |

## test_lvis per class

| class | boxes | owner | YOLO11 | Everyday | YOLOE | routed | today |
|---|---:|---|---:|---:|---:|---:|---:|
| stop sign | 216 | YOLO11 | 0.859 | 0.487 | 0.726 | 0.859 | 0.859 |
| bench | 807 | YOLO11 | 0.538 | 0.220 | 0.496 | 0.538 | 0.538 |
| sculpture | 442 | Everyday | - | 0.152 | 0.229 | 0.152 | 0.229 |
| towel | 445 | YOLOE | - | 0.029 | 0.251 | 0.251 | 0.251 |
| toilet paper | 349 | YOLOE | - | 0.146 | 0.251 | 0.251 | 0.251 |
| mobile phone | 575 | YOLO11 | 0.736 | 0.298 | 0.620 | 0.736 | 0.736 |
| remote control | 483 | YOLO11 | 0.710 | 0.052 | 0.467 | 0.710 | 0.710 |
| headphones | 146 | Everyday | - | 0.034 | 0.304 | 0.034 | 0.304 |
| wallet | 29 | YOLOE | - | 0.000 | 0.317 | 0.317 | 0.317 |
| key | 104 | YOLOE | - | 0.000 | 0.021 | 0.021 | 0.021 |
| scissors | 265 | YOLO11 | 0.656 | 0.220 | 0.373 | 0.656 | 0.656 |

## Ids

The phone routes a box by the id it sends. 65 ids that YOLO11 or YOLOE send for one of these classes under another name (YOLOE's `armchair`, `desk`, `mug`…) go in `_aliases` and are routed as that class, as evaluate.py scores them.

- YOLO11 "wine glass" (scored as wine glass) has no id on the phone: dropped there
