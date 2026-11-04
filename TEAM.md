# Team — who built what

> Replace the four names below. Each person owns one area, must be able to run it, and must
> be able to explain every file in it during the oral questions. The "be ready to explain"
> lists are the questions we expect.

| Area | Owner | Folders / files |
|---|---|---|
| 1. App + Streaming | **Member 1 — (name)** | `ios-app/` (Camera, Filters/Metal 4, Privacy, Streaming, Recording, Speech, Warnings, Intents, UI, Apple Watch app), `infra/livekit/` |
| 2. Images + Database | **Member 2 — (name)** | `server/blinder/vision/` (picker, quality, enhance, faces, ocr, yolo, siglip), `server/blinder/ingest/`, `server/blinder/workers/`, `server/blinder/db/`, `server/blinder/storage/`, `server/alembic/`, `server/blinder/cleanup/`, `models/` |
| 3. AI Assistant | **Member 3 — (name)** | `server/blinder/ask/` (time words, intent, search, confidence, prompt, Claude client, safe filter, sentences, pipeline), `server/blinder/tts/`, `shared/` |
| 4. Dashboard + Testing | **Member 4 — (name)** | `dashboard/`, `server/blinder/api/`, `tests/` (test set, eval harness, report), `infra/grafana`, `infra/prometheus`, `infra/otel`, `.github/workflows/` |

## 1. App + Streaming — be ready to explain

- How a camera frame travels: `AVCaptureSession` → Metal 4 quick filter → Vision face blur →
  Core Image fixes → LiveKit buffer track (WebRTC, H.264 by VideoToolbox) — and why faces are
  blurred **before** the frame leaves the phone (and what "fail closed" means there).
- The three Metal kernels: Laplacian variance (sharpness), mean luminance (brightness), and
  mean absolute difference against the last kept frame (novelty). Why the phone still sends
  ≥ 5 fps even when nothing changes (the dashboard's live view would freeze otherwise).
- Why WebRTC (LiveKit) instead of RTSP/HLS: latency (≈ 100–300 ms vs seconds for HLS).
- Speech: SpeechAnalyzer → SFSpeechRecognizer (on device) → server `/api/stt` fallback.
- How the answer is played: NDJSON stream, PCM chunks scheduled gaplessly on `AVAudioPlayerNode`,
  and the offline backup with `AVSpeechSynthesizer` (which also runs the "safe" filter).
- Door warnings: Core ML on the Neural Engine, "4 frames in a row, centred, close", 10 s cooldown, haptics.
- Siri: why "Ask Blinder" then asks for the question (App Shortcuts can't take free text).
- Apple Watch: why the watch is only a remote (no token, no server address on the wrist); how a
  question recorded on the watch reaches the phone (WatchConnectivity message data vs file
  transfer) and gets transcribed there; status as "application context"; the complication.
- Accessibility: VoiceOver labels and focus, magic tap, Dynamic Type, ≥ 60 pt targets, RTL Arabic.

## 2. Images + Database — be ready to explain

- The server's final frame pick (`vision/picker.py`): reject dark / blurry / repeated frames,
  keep a "heartbeat" frame every 5 s, keep the best frame per 1-second slot.
- Dark-frame fix: CLAHE on the L channel (Lab) + gamma; why not just add brightness.
- The workers: one Kafka consumer group each, so all three see every frame in parallel; how
  the last one to finish publishes `frames.ready` exactly once (row lock, `SELECT … FOR UPDATE`).
- PaddleOCR: one detector, two recognizers (Latin for EN/FR, Arabic), keep the better reading per box.
- YOLO: COCO model + our door model (fine-tuned on Open Images "Door", `models/door-yolo`), TensorRT on NVIDIA.
- SigLIP 2: why a sigmoid model gives a usable 0–1 "match probability".
- The three stores and what each holds: PostgreSQL (rows, OCR text + full-text index, objects),
  Qdrant (vectors), MinIO (JPEGs) — and the retention job that deletes from all three, in which order and why.
- The full-text configuration `blinder_multi` (simple + unaccent) and the trigram index.

## 3. AI Assistant — be ready to explain

- The `/ask` pipeline step by step (`ask/pipeline.py` docstring is the diagram).
- Time words → windows ("now" 8 s, "just passed" 30 s, "earlier" = retention, "2 minutes ago").
- Hybrid search: PostgreSQL full-text + trigram, Qdrant meaning, objects, recency → rank → top 3.
- The confidence formula `0.5·match + 0.3·evidence + 0.2·recency`, why it is per intent, and how the
  threshold was calibrated (`tests/report/results.md`). Below it: "I'm not sure", **no Claude call**.
- The system prompt (`ask/prompt.py`) and why it is cached (prompt caching, 512-token minimum).
- Model routing: Sonnet 5.5 for answers (thinking off, low effort, streamed), Opus 5.5 for
  borderline or repeated questions, Haiku 5.5 for time words / language when the rules can't decide.
- The "safe" filter: word lists in `shared/`, Arabic normalization and prefixes, per-sentence
  filtering before text-to-speech, and why "Je ne suis pas certain" instead of "pas sûr".
- Streaming: sentence splitter → filter → ElevenLabs PCM per sentence → phone; `tts_unavailable` hand-over.

## 4. Dashboard + Testing — be ready to explain

- Dashboard pages and where each number comes from (REST + WebSocket events, `docs/API.md`).
- Cookie login for the dashboard; accounts for phones (Sign in with Apple token checks, scrypt passwords,
  one revocable token per phone), how every query is limited to one account, and what deleting an account removes.
- The test set format, the replay harness (`tests/eval/run.py`, simulated clock, separate database),
  how recall@3 / accuracy / honesty / "safe" violations are computed, and the calibration/test split.
- CI (`.github/workflows/ci.yml`), the three test suites (pytest, XCTest, Playwright).
- Grafana: the latency-per-step panels, the 2.5 s target, the retention check, prompt-cache tokens.
