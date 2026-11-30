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
# tests: mocked Claude, no key, no network (26 tests)
./models/claude-teacher/run.sh -m pytest -c models/claude-teacher/pytest.ini --rootdir models/claude-teacher models/claude-teacher/tests

# dry run: A-D on 3 photos from door-yolo val, canned Claude answers, estimated tokens, $0
./models/claude-teacher/run.sh label.py --dry-run

# real run on the iPhone photos (Opus 5.5 by default). More than 3 photos: it labels a 3-photo
# pilot, prints the projected cost for the whole folder and stops. Add --yes to label the rest.
./models/claude-teacher/run.sh label.py --images ~/Desktop/blinder-photos
./models/claude-teacher/run.sh label.py --images ~/Desktop/blinder-photos --yes

# cheaper model
./models/claude-teacher/run.sh label.py --images ~/Desktop/blinder-photos --model claude-haiku-5-5 --yes

# big run at half price via the Message Batches API (two batches: names, then crops; usually < 1 h).
# Resumable: batch ids are kept in <out>/batch_state.json, rerun the same command to keep polling.
./models/claude-teacher/run.sh label.py --images ~/Desktop/blinder-photos --batch --yes

# then fine-tune (from models/door-yolo, which has ultralytics)
cd models/door-yolo && uv run yolo detect train data=../claude-teacher/data/dataset/data.yaml model=../weights/yolo/yolo11n.pt imgsz=640 epochs=50 device=mps
```

Useful options: `--out DIR` (default `models/claude-teacher/data/dataset`), `--limit N`,
`--conf 0.05`, `--effort low|medium|high`, `--concurrency 8`, `--crops-per-request 12`,
`--val-frac 0.2`, `--estimate-n N`, `--no-fallback`, `--redo`.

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

## Files

- `label.py`: the command line
- `teacher/claude.py`: prompts, JSON schemas, request building, streaming + fallback transport, parsing
- `teacher/ground.py`: YOLOE grounding and box filtering
- `teacher/verify.py`: crops, batching crops into requests, applying verdicts
- `teacher/dataset.py`: YOLO dataset writer and train/val split
- `teacher/cost.py`: prices, per-call cost, running total, estimate
- `teacher/batch.py`: `--batch` mode (Message Batches API)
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
