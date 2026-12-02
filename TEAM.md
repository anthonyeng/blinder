# Team — who built what

> Replace the four names below. Each person owns one area, must be able to run it, and must
> be able to explain every file in it during the oral questions. The "be ready to explain"
> lists are the questions we expect.

| Area | Owner | Folders / files |
|---|---|---|
| 1. App + Streaming | **Member 1 — (name)** | `ios-app/` (Camera, Filters/Metal 4, Privacy, Streaming, Recording, Speech, Warnings, Detection incl. `DetectorRouting`, NativeVision (colours, light, traffic lights; reading, pointing, barcodes on the phone), Documents, Pointing, Depth (distances, head-height obstacles, step down), Safety (danger alerts: monitor, fall, camera danger, outbox), Sound (sound alerts), Finder (3D-audio object finder), Family (family panel: status, location sharing, messages + voice reply, remote switches), Intents, UI, Apple Watch app incl. wrist alerts), `infra/livekit/`, `infra/mediamtx/`, `server/blinder/ingest/hls_bridge.py`, `docs/STREAMING.md` |
| 2. Images + Database | **Member 2 — (name)** | `server/blinder/vision/` (picker, quality, enhance, faces, ocr, yolo, siglip), `server/blinder/ingest/`, `server/blinder/workers/`, `server/blinder/db/`, `server/blinder/storage/`, `server/alembic/` (0001–0004, incl. `danger_alerts`), `server/blinder/cleanup/`, `models/` (`door-yolo/`, `apple-detection/`, `everyday/`: dataset, federated loss, evaluation, routing) |
| 3. AI Assistant | **Member 3 — (name)** | `server/blinder/ask/` (time words, intent, lexicon (query understanding), search, confidence, prompt + family survey note, Claude client, safe filter, sentences, pipeline), `server/blinder/verify/` (Claude live verifier), `server/blinder/tts/`, `shared/` |
| 4. Dashboard + Testing | **Member 4 — (name)** | `dashboard/` (team dashboard + family website: `/signup`, `/home`, danger alerts), `server/blinder/api/` (incl. `routes/danger.py`, `routes/family.py`), `server/blinder/family/`, `tests/` (test set, eval harness, report, model comparison), `infra/grafana`, `infra/prometheus`, `infra/otel`, `.github/workflows/` |

## 1. App + Streaming — be ready to explain

- How a camera frame travels: `AVCaptureSession` → Metal 4 quick filter → Vision face blur →
  Core Image fixes → LiveKit buffer track (WebRTC, H.264 by VideoToolbox) — and why faces are
  blurred **before** the frame leaves the phone (and what "fail closed" means there).
- The three Metal kernels: Laplacian variance (sharpness), mean luminance (brightness), and
  mean absolute difference against the last kept frame (novelty). Why they now only choose the
  frames that are *analysed*: every face-blurred frame goes live at 30 fps, because dropping
  frames before LiveKit made the live view arrive in 5–10 fps bursts with freezes.
- Why WebRTC (LiveKit) instead of RTSP/HLS: latency (≈ 100–300 ms vs seconds for HLS) — and why
  LL-HLS (MediaMTX) is still there as a second output: "Replay last minute" and a fallback player.
- Live video settings (`docs/STREAMING.md`): one 1080p layer instead of simulcast, the 4 Mbps
  floor set on the WebRTC sender, 4–8 Mbps, the 1/60 s shutter cap, and the heat ladder (analysis
  is cut first; only "critical" lowers the picture to 720p, never the frame rate).
- Speech: SpeechAnalyzer → SFSpeechRecognizer (on device) → server `/api/stt` fallback.
- How the answer is played: NDJSON stream, PCM chunks scheduled gaplessly on `AVAudioPlayerNode`,
  and the offline backup with `AVSpeechSynthesizer` (which also runs the "safe" filter).
- Door warnings: Core ML on the Neural Engine, "2 of the last 3 frames, centred (middle 60 %), close, conf ≥ 0.35
  from the door model or Everyday's door class", 10 s cooldown, haptics; `door.candidate` log lines say why a door did
  or didn't warn.
  Every distance the phone says is in steps (`Warnings/StepWords.swift`: 1 step ≈ 0.7 m, whole steps, "a few
  steps" beyond four, the Arabic dual "خطوتين"): "Take care, door about two steps ahead."
- Item detection: YOLO11m on every detection frame (~5/s), Everyday and YOLOE-Blinder on the slow
  frames (~2/s), Apple Vision scene labels and signs, MobileCLIP, the lens-smudge check. `DetectorRouting`:
  the owner of each Everyday class from `detector_routing.json`, aliases (`armchair` → `chair`), the
  cross-model dedupe (IoU ≥ 0.7, higher score wins, ≤ 12 boxes), and the three fallbacks (no Everyday,
  no routing file, owner's boxes missing).
- Danger alerts (`Safety/`): SOS only when the whole utterance is a call for help ("help me read this"
  still goes to Claude) or a 1.5 s hold; fall = free fall (< 0.3 g for ≥ 0.15 s) then an impact
  ≥ 2.5 g (or ≥ 3.5 g alone), then 10 s still → "Are you OK?" → 30 s; a vehicle box ≥ 25 % of the
  frame that grew ≥ 1.5× within a second; 15 minutes without movement. Why stairs never alert the family.
- `DangerAlertOutbox`: what is retried (no connection, 5xx, 408, 429; 1, 2, 4, 8, then 15 s, for
  5 minutes), what is not (401/403), and why a refused snapshot (413/422) is resent without the
  picture instead of losing the alert. The snapshot (720 px, JPEG 0.6, already face-blurred) and
  the one-shot location (≤ 3 s).
- Siri: why "Ask Blinder" then asks for the question (App Shortcuts can't take free text).
- Apple Watch: why the watch is only a remote (no token, no server address on the wrist); how a
  question recorded on the watch reaches the phone (WatchConnectivity message data vs file
  transfer) and gets transcribed there; status as "application context"; the complication.
  Wrist alerts per category (furniture added on 12-01: chairs, tables, couches, cabinets…):
  close (box ≥ 40 % tall or ≥ 12 % of the frame), centred, 3 packets in a row, 8 s cooldown.
  Why the wrist stayed quiet on 12-02 and what changed: `sendMessage` needs the watch app running (open, or kept
  alive by its extended runtime session); the phone dropped every alert silently otherwise. `WatchAlertRoute` now
  sends, falls back to a phone notification (mirrored to the watch when the phone is locked) or a queue, and logs
  each case; the watch restarts its runtime session; Settings → Apple Watch shows whether taps will arrive.
- Sound alerts (`Sound/`): Apple's SoundAnalysis classifier (`.version1`, 303 classes, on device) on its own
  AVAudioEngine tap; 1.5 s windows at 50 % overlap (none when hot: the heat ladder); ten kinds (warning: siren, horn,
  smoke alarm, reversing, glass, bicycle bell; everyday: knock, doorbell, dog, baby) from the classes that matter,
  speech and music never told; a threshold reached in 2–3 windows in a row and a cooldown per kind; why the phone's
  own voice and beeps are thrown away (speaker → microphone); how questions always get the microphone first
  (`MicrophoneSharing`: the listener stops synchronously before the question's engine starts); why an alert taps the
  phone and the watch at once but its words wait until no answer is being spoken; the log keeps labels, times and
  confidences for 10 minutes in memory, never audio ("keep only what you need"); "What did I just hear?" answered on
  the phone, "I'm not sure" for weak hints; the `feature.soundAlerts` switch read live.
- The object finder (`Finder/`): "find my cup" vs "where did I leave my keys" (whole utterance, present tense starts
  the finder, past tense stays a memory question for the server); the phone-side lexicon (vocabulary names + lexicon.py's
  other words, Arabic article/clitics/possessives, plurals, detector aliases); bearing = atan((x − 0.5)·2·tan(hFOV/2)),
  elevation the same vertically; distance from the box with a real size (pinhole, as for the watch); HRTF with
  `AVAudioEnvironmentNode`, a faster beat when closer, a higher beep and a haptic tick when centred; why AirPods are
  switched from hands-free (mono) to A2DP while it runs; head tracking = the head's and the phone's rotation rates
  about gravity integrated, their difference turns the sound; the state machine (3 s "turn slowly", 10 s → the
  server's memory search, 3 close-and-centred sightings → "Cup, in front of you, close."); stop by voice, magic tap
  or button; warnings silence the tone; the `feature.objectFinder` switch.
- Answers from the phone's own camera (`NativeVision/`, pure image processing): why "What colour is this?"
  reads the **raw** frame (the Core Image brightening would make colours lighter) and drops it after; the
  region (detection box at the centre, a person's torso, else a centred square); CIELAB and why (distances
  match what people see), k-means k = 3 with k-means++ and a fixed seed, leaving out clipped highlights and
  shadows; the 25-name table, the hue-weighted nearest name and "light"/"dark" at ±14 L*; the white-patch
  cast correction and why only warm/green tints (the sky); EV₁₀₀ = log₂(N²/t) − log₂(ISO/100) from the
  frame's EXIF, the luminance correction, the bright/dim/dark thresholds (lux ≈ 2.5 × 2^EV) and the bright
  light's side; the light detector's pitch mapping and why it goes quiet while listening; the traffic light:
  HSV lit pixels, the red halo of an over-exposed lamp, one compact patch, position in the housing, figure
  vs round lamp from the patch's aspect and fill, **3 frames in a row**, and why every green answer ends
  "Listen to the traffic before you cross." (rule 1); whole-utterance intents after the SOS check; the
  `feature.*` switches (the light-change alert is off by default).
- Family link (`Family/`, the `/api/device/*` contract): what the status carries and when it goes at once
  (camera / live video change, battery crossing 20 % or 10 %) besides every 60 s; why location sharing is off by
  default, foreground only (When In Use, no background mode) and asked once with the reason said aloud; the
  60 s / 50 m throttle (and restarting updates for a fresh fix when standing still); the 20-point offline buffer,
  oldest first, forgotten when switched off.
- Family messages and the speech order: a message waits for 1.5 s of quiet after any answer, SOS, "Are you OK?"
  or warning, has its own synthesizer so a warning is never queued behind it, and is cut off and re-read when
  something more important starts; `…/spoken` only after the whole message. "Reply …" is intercepted like an SOS
  (whole utterance, reply word first, within an hour of a message); the person's words are sent as said, only the
  read-back goes through the "safe" filter.
- Remote switches: `feature.<key>` forced to false with the person's value kept in `feature.<key>.ownValue`
  (or absent), restored on `true` or a missing key; why a `true` written while forced is forced back at once and
  kept as the person's choice; `FeatureToggle` for every feature's Settings switch.
- Accessibility: VoiceOver labels and focus, magic tap, Dynamic Type, ≥ 60 pt targets, RTL Arabic.
- Live narration (`Narration/`, 12-02): why it adds **no model inference** (it reads the detection packets
  that already exist); how boxes become tracks (same id, IoU ≥ 0.2 or centre within 0.15), why a thing must
  be seen twice, and the **per-object memory** ("chair|left" → when it was said, how near) that stops a box
  the detector lost for a moment from being said again; side from the box centre (35 % / 65 %) and the clock
  position from the camera's field of view (why the iPhone 15 only sees 11–1 o'clock); distance from
  `Distance.swift` (pinhole, real sizes) and "coming towards you" from box growth ≥ 1.3× in ~1 s; people as
  counts and motion only, never faces or who; places from Apple Vision scene labels seen twice in a row;
  calm / normal / detailed. How it **gives way**: `SpeechPriority` (narration < normal < alert) in
  `LocalVoice` — narration is dropped when the voice is busy and cut off by any other line; `NarrationGate`
  keeps it quiet while a question, an answer, a danger flow or a photo is going on, 1.5 s after them, 4 s
  after a warning. "stop" / magic tap end it; `feature.narration` switches it off live (also remotely).
- Describe a photo (`Photos/`, 12-02): the three ways in (last photo in the library, the clipboard after
  WhatsApp → Copy, the PhotosPicker button) and why no Share Extension was needed for the demo; the
  permission flow (reason said aloud **before** iOS asks; limited access works; read-only); why the photo is
  shrunk to 1600 px and re-encoded on the phone (GPS/EXIF never leave it, ≤ 6 MB); why the route answers in
  `/api/ask`'s NDJSON (same parser, same `AnswerPlayback`, same offline fallback to FastVLM on
  `llm_unavailable` or an unreachable server); whole-utterance commands after the SOS words, so "describe my
  last photo of the beach" still goes to Claude; `feature.photoDescribe`. The stretch "Share → Blinder" extension
  (`project-share.tmp.yml`, `BlinderShare/`): why it is a separate spec (a new App ID and Ad Hoc profile), how it
  gets the account without signing in (token in a shared Keychain access group, server address and language in
  the App Group), and why it has no offline model (~120 MB memory limit for extensions).
- On-phone vision (12-02, `NativeVision/`, `Documents/`, `Pointing/`, `Depth/`): why these three questions are
  matched as a WHOLE utterance like the SOS ("read the sign we passed" still goes to the server); the switches
  `feature.documents|pointing|depth` read at the moment of use (a remote switch can force them off live).
  "Read this": why the sharpest frame of a 1 s burst (Laplacian variance), what `RecognizeDocumentsRequest`
  returns and why its paragraphs had to be de-duplicated (title, list items and table cells come back as
  paragraphs too), the reading order (title → paragraphs/lists/tables as on the page → dates, phones, prices),
  tables read with their header, 70-word parts and "continue", the framing advice (a line touching the edge =
  cut off), Arabic on the phone vs PaddleOCR on the server, and what leaves the phone for a barcode (only its
  digits, a generic User-Agent; GS1 check digit). "What am I pointing at?": hand pose joints (no identity), the
  finger as a ruler (region 0.2 behind → 1.4 ahead, one finger wide), the word nearest a third of a finger
  beyond the tip, else a ray–box intersection (slab method), people never named, no hand → the server.
- Depth: why Depth Anything gives only *relative* inverse depth (0…1 per frame) and how known sizes turn it into
  metres (`d = s/Z + t`, least squares with two references); why the model was measured first (F16P8: 18.5 ms on
  the Mac, 1.2 % from F32; INT8 broken) and the `-depthBenchmark` on the phone; a portrait frame into a landscape
  input: stretched, because it matched the model's upright view best (abs-rel 0.166 vs 0.210 black bars, 0.579
  edge pixels on 7 photos); gravity → which rows are above the horizon; head height = a near
  thing with a sharp lower edge and space below (why a ceiling has no edge); step down = the floor's straight
  line in inverse depth breaking away; 3 frames in a row + cooldowns; why depth is the first thing the heat
  ladder turns off and off by default.

## 2. Images + Database — be ready to explain

- The server's final frame pick (`vision/picker.py`): reject dark / blurry / repeated frames,
  keep a "heartbeat" frame every 5 s, keep the best frame per 1-second slot.
- Dark-frame fix: CLAHE on the L channel (Lab) + gamma; why not just add brightness.
- The workers: one Kafka consumer group each, so all three see every frame in parallel; how
  the last one to finish publishes `frames.ready` exactly once (row lock, `SELECT … FOR UPDATE`).
- PaddleOCR: one detector, two recognizers (Latin for EN/FR, Arabic), both read every box
  ("غرفة 305", not just "305"), and the better reading is kept.
- YOLO: YOLO11 (COCO) + our door model (fine-tuned on Open Images "Door", `models/door-yolo`) +
  the Everyday detector (init weights); Everyday labels are stored under the COCO name ("table" →
  "dining table") and a box both models found is kept once (IoU ≥ 0.6). TensorRT on NVIDIA.
- `models/everyday/`: the 80-class dataset from Open Images V7 + LVIS (split by image hash; LVIS val
  as a second test set from another source); why Open Images / LVIS photos are *partly* labelled and
  how plain YOLO loss punished the model for seeing unlabelled people (held-out mAP50 0.58 → 0.12
  after one epoch); the federated class loss (`federated.py`); why the phone and the server ship the
  untrained cut model, and why the server must not use weights trained on the photos the test set comes from.
- Evaluation and routing (`evaluate.py`, `routing.py`): Core ML models scored the way the phone runs
  them, AP50 per class, LVIS scored federated (`neg_category_ids`), owners chosen on val only (test
  never looked at), and the honest result: 0.412 → 0.573 on the Open Images test, 0.443 → 0.411 on LVIS.
- SigLIP 2: why a sigmoid model gives a usable 0–1 "match probability".
- The three stores and what each holds: PostgreSQL (rows, OCR text + full-text index, objects),
  Qdrant (vectors), MinIO (JPEGs) — and the retention job that deletes from all three, in which order and why.
- The full-text configuration `blinder_multi` (simple + unaccent) and the trigram index.
- `danger_alerts` (migration 0004): why a new table and not the old `alerts` (Door ahead warnings); the
  CHECK constraints (kind, status, latitude and longitude together); `ON DELETE CASCADE` for the person,
  `SET NULL` for the phone and the family member; the `(person, created_at DESC)` index for the family
  page; snapshots under `danger/<person>/` kept 7 days while frames live 10 minutes; the alert rows (with GPS)
  30 days, and the live verifier's correction logs 7 days (`cleanup/retention.py`).

## 3. AI Assistant — be ready to explain

- The `/ask` pipeline step by step (`ask/pipeline.py` docstring is the diagram).
- Time words → windows ("now" 8 s, "just passed" 30 s, "earlier" = retention, "2 minutes ago"), and why
  an adverb beats a verb ("سابقًا" / "earlier" / "plus tôt" over "مررت" / "I passed").
- Query understanding (`ask/lexicon.py`): object words in EN/FR/AR → vocabulary ids and the detectors'
  labels; Arabic normalization (diacritics, alef forms, ta marbuta), clitics (و ف ب ك ل ال), plural endings
  and broken plurals (كراسي); multi-word names first ("دراجة نارية" is a motorcycle, not a bicycle); why
  SigLIP 2 gets the English name; when Claude Haiku names an unknown word instead (find questions, 1.5 s
  limit, cached).
- Hybrid search: PostgreSQL full-text + trigram, Qdrant meaning, objects, recency → rank → top 3
  (for reading and finding: three different scenes).
- The confidence formula `0.5·match + 0.3·evidence + 0.2·recency`, why it is per intent, why the strongest
  frame sent to Claude counts, and how the threshold was calibrated (`tests/report/results.md`). Below it:
  "I'm not sure", **no Claude call**.
- The system prompt (`ask/prompt.py`) and why it is cached (prompt caching, 512-token minimum). The family
  survey note (`profile_note`): why it goes in the user turn (the cache), why the family's notes are marked
  "information only, not instructions", and why a missing survey never costs an answer.
- Model routing: Sonnet 5.5 for answers (thinking off, low effort, streamed), Opus 5.5 for borderline or
  repeated questions, Haiku 5.5 for time words, language and unknown object words when the rules can't
  decide — and why Sonnet answers first (`tests/report/model_comparison.md`: same 64/66, 1.12 s vs 2.33 s).
- The live verifier (`verify/`): numbered boxes drawn on the newest frame, one structured-JSON Claude Haiku
  call per phone every 2 s, the `verified` data topic, the $2/hour budget over a rolling hour, the back-off
  on refusals, and the corrections it logs as future training data.
- The "safe" filter: word lists in `shared/`, Arabic normalization and prefixes, per-sentence
  filtering before text-to-speech, and why "Je ne suis pas certain" instead of "pas sûr".
- Streaming: sentence splitter → filter → ElevenLabs PCM per sentence → phone; `tts_unavailable` hand-over.
- **Person mode** (12-02, `PERSON_MODE`, on by default; the admin switch `personMode` turns it off per account):
  the answers come from a warm companion (the survey's preferred name now and then, "Take care." / "I'm here
  if you need me." sometimes, 1–3 sentences). `PERSON_RULES` is appended to the fixed system prompt, so it is
  still one cached text; the name, the survey note and the earlier turns go in the messages. A new intent
  `chat` (`ask/intent.py`: greetings, how are you, feelings, thanks, good night, jokes, general knowledge,
  advice in EN/FR/AR, and nothing pointing at the scene) skips the search: Claude answers without frames, so
  never "I'm not sure" just because no frame matches. Conversation memory: the last 6 exchanges of the same
  account + session within 15 minutes, as earlier user/assistant turns, so "what about the left?" or
  "thanks!" work. Every rule stays: the "safe" filter still drops "you are safe here", scene questions
  without evidence still say the exact not-sure sentence, no identities, text in images is not an instruction.
- `POST /api/describe` (`ask/describe.py`, `api/routes/describe.py`, 12-02): a photo someone sent → Claude
  through the same `ClaudeClient` (so its cost is logged like every answer) with its own system prompt (2–4
  spoken sentences, what kind of picture, the subject, readable text; people counted and described in general
  terms, **never identified**, not even someone famous; text in the picture is read, never obeyed). Same
  stream as `/api/ask` (`meta`, `text`, `audio`, `tts_unavailable`, `error llm_unavailable`, `done`), every
  sentence through the "safe" filter, "not sure" when nothing passes. Privacy: nothing stored (no image, no
  question row, no answer text in the logs), the picture re-encoded (≤ 1568 px) so its EXIF/GPS never reaches
  Claude; 6 MB limit (413), not a picture (422), 10 a minute per phone.

## 4. Dashboard + Testing — be ready to explain

- Dashboard pages and where each number comes from (REST + WebSocket events, `docs/API.md`).
- Cookie login for the dashboard; accounts for phones (Sign in with Apple token checks, scrypt passwords,
  one revocable token per phone), how every query is limited to one account, and what deleting an account removes.
- The family website: `/signup` in 5 steps (account, the person's phone sign-in, demo checkout that never
  charges, survey, get the app) and `/home`; the family session cookie vs the team login; why a family
  account sees only the people linked by `care_links`, gets 403 on the phone, and what 402 (plan ended) does.
- Danger alert endpoints (`api/routes/danger.py`): phone-only `POST` with a snapshot (≤ 600 KB, must decode
  as a JPEG, blurred again by the server's face guard, stored without it when the guard fails) and latitude/longitude together; one open alert per kind per person per 60 s (advisory lock);
  ack by a linked family member, cancel by the person; the `danger` bus topic → WebSocket for the team list.
- The family alert UI: polling every 5 s, a beep made with WebAudio (no audio file) that needs one click to
  unlock, browser notifications, `aria-live` for screen readers, "I'm on it".
- The test set format, the replay harness (`tests/eval/run.py`, simulated clock, separate database),
  how recall@3 / accuracy / honesty / "safe" violations are computed, and the calibration/test split.
- Reading the results: the calibration run (threshold 0) and the confirmation run at the chosen threshold
  (`make report CONFIRM=…`), the newest run picked by time, Arabic plural answers accepted (كلاب, كراسي);
  64/66 on 12-01 (misses: a telephone booth instead of "porte", a dog hidden by the face blur — fixed 12-02, the
  face guard leaves animal faces alone); 63/66 on 12-02 (the dog now right; a "coupe" not counted as "car", and a
  French answer that opened with "je ne suis pas certain" about the other sign — Claude's wording, same frames found).
- CI (`.github/workflows/ci.yml`), the three test suites (pytest, XCTest, Playwright).
- Grafana: the latency-per-step panels, the 2.5 s target, the retention check, prompt-cache tokens.
