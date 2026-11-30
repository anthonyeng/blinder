# Claude as teacher: auto-labelling photos for the phone's detector

Turns a folder of photos into a **YOLO training set with an open vocabulary**: no fixed class list.
Claude names what is in each photo, YOLOE draws the boxes, Claude checks the boxes.

```
photo ──A NAME──▶ Claude: every visible object as JSON {name, detail, where}
      ──B GROUND─▶ YOLOE (yoloe-11m-seg.pt) with the names as text prompts ─▶ boxes
      ──C VERIFY─▶ Claude: up to 12 crops per request, "is this a <name>?" yes / no / it's actually X
      ──D WRITE──▶ images/ labels/ classes.json data.yaml + raw/<photo>.json (Claude's raw answers)
      ──E COST───▶ every call's tokens and running $ (cost_log.jsonl), estimate for N photos
```

- **A. Name.** Structured outputs (`output_config.format` = JSON schema), so the answer is always
  valid JSON. The prompt asks for short plain noun phrases ("phone charger", "door handle"), puts
  brand, colour and readable text in `detail`, includes small items, signs and text-bearing objects
  and every navigation hazard (stairs, curb, pole, hole, door...), and says "person" for people,
  never who they are.
- **B. Ground.** `model.set_classes(names, model.get_text_pe(names))`, then predict. Confidence
  floor **0.05**: YOLOE text-prompt scores are low, and every box is checked in step C anyway, so
  grounding favours recall. On the pilot photos, boxes between 0.05 and 0.15 were about half right
  (the second handrail, the metal roof...) and the rest were the kind Claude rejects or renames;
  below 0.05 it is mostly fragments. Caps: 5 boxes per name, 40 per photo; same-name duplicates
  (IoU ≥ 0.5 or one inside the other) and boxes under 12 px are dropped. Override with `--conf`.
- **C. Verify.** Crops (box + 12% context, ≤ 384 px) go back to Claude 12 per request. Only
  "yes" boxes and "it's actually X" boxes (renamed to X) are kept; "no" and unanswered crops are dropped.
- **D. Write.** YOLO txt labels, `classes.json` that only ever appends (indices never change between
  runs), `data.yaml`, train/val split **by photo** from a hash of the file name (deterministic, an
  image is never in both). Photos where nothing survived verification get a raw JSON but no
  image/label (an open-vocabulary photo with no labels would teach "nothing here", which is false).
  Reruns skip photos that already have `raw/<stem>.json` (`--redo` to relabel).
- **E. Cost.** One line per call in `cost_log.jsonl` (tokens in / out / cache read / cache write,
  $ for the call, running total), printed live; after the first 3 photos it prints the projected
  cost for the whole folder.

Claude calls follow `server/blinder/ask/llm.py`: official `anthropic` SDK, `AsyncAnthropic`,
streaming + `get_final_message()`, the server-side refusal fallback beta (`fallbacks="default"`) on
Opus 5.5 (Haiku 5.5 has none), cached system prompt. No assistant prefill, no temperature/top_p, no
`budget_tokens`: thinking is adaptive, `--effort` (default `low`) is the only dial. A photo whose
request ends with `stop_reason: "refusal"` (or `max_tokens`, or an API error) is skipped and logged
in `refusals.jsonl`. Images are sent as base64 JPEG with the long side ≤ 1568 px. HEIC works
(pillow-heif, or macOS `sips` as a fallback). Claude calls run concurrently under an asyncio
semaphore (`--concurrency`, default 8); YOLOE runs one photo at a time on MPS.

The API key is read from `~/blinder/.env` (`ANTHROPIC_API_KEY`) at runtime, never printed or logged.

## Commands

Run from the repo root. `run.sh` uses the `models/door-yolo` environment (ultralytics + torch) and
adds `anthropic`, `pillow-heif`, `openai-clip` (the tokenizer YOLOE's text encoder imports) and
`setuptools<81`; no pyproject or lock file is changed.

```bash
# tests: mocked Claude, no key, no network (29 tests)
./models/claude-teacher/run.sh -m pytest -c models/claude-teacher/pytest.ini --rootdir models/claude-teacher models/claude-teacher/tests

# dry run: A-D on 3 photos from door-yolo val, canned Claude answers, estimated tokens, $0
./models/claude-teacher/run.sh label.py --dry-run

# real run on the iPhone photos (Opus 5.5 by default). More than 3 photos: it labels a 3-photo
# pilot, prints the projected cost for the whole folder and stops. Add --yes to label the rest.
./models/claude-teacher/run.sh label.py --images ~/Desktop/blinder-photos
./models/claude-teacher/run.sh label.py --images ~/Desktop/blinder-photos --yes

# cheaper model
./models/claude-teacher/run.sh label.py --images ~/Desktop/blinder-photos --model claude-haiku-5-5 --yes

# big run at half price via the Message Batches API, in waves (each wave: a names batch, then a
# crops batch) with a HARD budget: a batch is only sent if its worst case fits under the cap.
# Resumable: batch ids are in <out>/batch_state.json and the running total in cost_log.jsonl,
# so rerunning the same command keeps polling and keeps counting.
./models/claude-teacher/run.sh label.py --images ~/Desktop/blinder-photos --batch --yes --budget 20

# the Open Images run (see "The big run" below)
./models/claude-teacher/run.sh fetch_photos.py
./models/claude-teacher/run.sh label.py --images models/claude-teacher/data/photos --batch --yes \
    --budget 19.90 --max-side 1024 --val-frac 0.1 --test-frac 0.1 --max-wave 400
./models/claude-teacher/run.sh stats.py         # -> data/dataset/stats.json

# then fine-tune: round 1 (YOLOE-Blinder, vocabulary kept) is in FINETUNE.md + finetune/; a plain YOLO11 run:
cd models/door-yolo && uv run yolo detect train data=../claude-teacher/data/dataset/data.yaml model=../weights/yolo/yolo11n.pt imgsz=640 epochs=50 device=mps
```

Useful options: `--out DIR` (default `models/claude-teacher/data/dataset`), `--limit N`,
`--budget $`, `--conf 0.05`, `--effort low|medium|high`, `--concurrency 8`,
`--crops-per-request 12`, `--val-frac 0.2`, `--test-frac 0.1` (held-out split, written as `test:`
in data.yaml: evaluate the fine-tune there only), `--max-side 1568`, `--first-wave 150`,
`--max-wave 600`, `--estimate-n N`, `--no-fallback`, `--redo`.

## Cost per photo (measured)

Pilot on 2026-11-30, the same 3 photos from `models/door-yolo/data/images/val` (640 px Open Images
photos), effort `low`, grounding floor 0.15 at the time:

| Model | 3 photos | per photo | 1,000 photos | 1,000 with `--batch` |
|---|---|---|---|---|
| Claude Haiku 5.5 (`claude-haiku-5-5`) | $0.0015 | **$0.0005** | ~$0.50 | ~$0.25 |
| Claude Opus 5.5 (`claude-opus-5-5`) | $0.0566 | **$0.019** | ~$19 | ~$9.50 |

Per photo that is one NAME call (~400 image + ~300 text tokens in, 300–500 out including adaptive
thinking) and one VERIFY call (~3–6 crops). Estimates for full-size iPhone photos (sent at
1568 px, ~2,400 image tokens, and more objects per scene): about **$0.03 per photo on Opus** and
**$0.001 on Haiku**. The 0.05 grounding floor adds ~2 crops per photo (~$0.002 on Opus).

What each model named on `00794645d77184eb` (garage next to a brick building):

- **Haiku 5.5** (9 names): garage door, garage, downspout, chain-link fence, wall lamp, balcony
  railing, window, metal pole, tree.
- **Opus 5.5** (16 names): garage, garage door, downspout, metal roof, chain-link fence, building,
  window, balcony railing, wall light, wall lamp, iron fence, low wall, pole, tree, driveway, **curb**.
- Kept after YOLOE + verification: Haiku: garage door, balcony railing, wall lamp, plus a second
  "garage door" box around the whole garage that Haiku wrongly confirmed (the duplicate rule added
  after the pilot now drops it before verification). Opus: building, garage door, balcony railing,
  wall lamp.

Opus lists more of the hazard-relevant small things (curb, low wall, iron fence) and reads text more
carefully (on the bomber photo it found the "DISCOVERY" label and the "Memphis Belle" text); Haiku
is ~40x cheaper. The weak link is grounding: YOLOE finds a box for roughly a third of the names.

## The big run (2026-11-30, Opus 5.5, batch) - stopped by the account's usage limit

**Photos.** `fetch_photos.py` picked 1,541 everyday scenes from Open Images V7 test + validation
(human-verified image labels, at least 3 everyday objects per photo, upright only, ≤ 1024 px), in
eight scene groups: kitchen 220, bathroom 121 (all the pool had), home 260, office 200, street 260,
shop/pharmacy shelves 180, public transport 160, stairs/doors 140. The order interleaves the groups.
Excluded: all 1,208 images in `models/door-yolo/data` (its train set and its val evaluation set). The
YOLOE / apple-detection benchmarks use COCO val2017 and LVIS val, different datasets. Attribution
(Flickr author, licence, URL) for every photo is in `data/photos_selection.json`.
`~/Desktop/blinder-photos` did not exist, so there are no iPhone photos in this run.

**How it ran.** Waves of 150-200 photos through the Message Batches API at half price. A batch is
only submitted if the running total plus that batch's worst case fits under the cap
(`--budget 19.90`, i.e. the $20 approved minus the earlier pilot). From the third wave on, wave k+1's
names run while wave k's crops are checked. Crops are 224 px JPEG (q75) and photos are sent as
q75 JPEG, because uploads on this network ran at 25-110 KB/s. Every Claude call is in
`data/dataset/cost_log.jsonl`.

**Where it stopped.** After 300 photos were fully labelled, plus the names for 200 more, the API
started returning `400 You have reached your specified API usage limits. You will regain access on
2026-12-01 at 00:00 UTC`. That is a spend limit set on the Anthropic account, not this tool's cap.
**Spent: $5.16** of the $19.90 cap (990 calls), plus $0.06 for the pilot. No batch was lost or paid
twice (checked against the batches list). To finish, after 00:00 UTC or once the limit is raised,
rerun the same command. It resumes wave 2 (names already paid, only the crop check is left), then
continues: about $0.0125 per photo, ~$15 for the remaining ~1,240 photos, which still fits the cap.

```bash
./models/claude-teacher/run.sh label.py --images models/claude-teacher/data/photos --out models/claude-teacher/data/dataset \
    --model claude-opus-5-5 --batch --yes --budget 19.90 --max-wave 200 --max-side 1024 --val-frac 0.1 --test-frac 0.1
./models/claude-teacher/run.sh stats.py
```

**Dataset so far** (`data/dataset/`, `data.yaml` has train / val / test, test = 10% held out for
evaluating the fine-tune):

| | |
|---|---|
| photos labelled | 300 (train 243, val 34, test 23), 37-38 per scene group |
| boxes | 3,168 (2,728 confirmed, 440 renamed by Claude), 10.6 per photo |
| distinct class names | 922 in the boxes (1,506 distinct names from Claude) |
| Claude names per photo | mean 14.0, median 14, max 33 |
| names that got a YOLOE box | 55.3% |
| names that got a **confirmed** box | 43.8% (47.0% counting renamed boxes) |
| crop verdicts | yes 2,739 · it's actually X 473 · no 1,000 (4,212 crops checked) |
| cost | $0.0072 per photo for names, ~$0.005 for verification (batch prices) |

Top 50 names by boxes: person 257, car 113, window 71, book 64, cabinet 49, chair 48, ceiling light 47,
bookshelf 42, faucet 35, computer monitor 28, sink 26, potted plant 26, curtain 25, desk 24, door 23,
table 22, bottle 22, number plate 20, shelf 20, cabinet door 19, van 19, picture frame 19, towel 18,
pillow 18, wall cabinet 17, keyboard 17, bicycle 17, drawer 16, suv 16, sign 16, wheel 16, office chair 16,
throw pillow 16, bed 15, street light 14, computer mouse 13, television 13, trash can 12, lower cabinet 12,
bus 12, upper cabinet 11, kitchen sink 11, shelving unit 11, poster 11, electrical outlet 10, printer 10,
light switch 10, bathtub 10, bowl 10, box 10. Full numbers: `data/dataset/stats.json`.

The long tail is the point of an open vocabulary, but it is long: most of the 922 names have 1-3
boxes. For a phone detector, either train on names with ≥ N boxes, or merge near-synonyms first
("cabinet" / "wall cabinet" / "upper cabinet", "car" / "suv").

## Files

- `label.py`: the command line
- `teacher/claude.py`: prompts, JSON schemas, request building, streaming + fallback transport, parsing
- `teacher/ground.py`: YOLOE grounding and box filtering
- `teacher/verify.py`: crops, batching crops into requests, applying verdicts
- `teacher/dataset.py`: YOLO dataset writer and train/val split
- `teacher/cost.py`: prices, per-call cost, running total, estimate
- `teacher/batch.py`: `--batch` mode (Message Batches API, waves, hard budget)
- `fetch_photos.py`: picks and downloads the Open Images scenes
- `stats.py`: dataset statistics -> stats.json
- `teacher/fake.py`: the mocked Claude used by the tests and `--dry-run`
- `tests/test_teacher.py`: unit tests

Datasets, images and run outputs (`data/`) are never committed (`.gitignore`).

## Limits

- Labels are incomplete by design: an object Claude did not name, or YOLOE could not box, is
  unlabelled in that photo, so the detector may learn to ignore it there. More photos per class help.
- Burst or near-identical iPhone photos land in train and val independently (the split is by file
  name). Remove near-duplicates first if val numbers matter.
- Class names are free text; near-synonyms ("wall lamp" / "wall light") stay separate classes.
  Merge them in `classes.json` + labels before training if needed.
