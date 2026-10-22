# Blinder — an AI that describes the world out loud

Blinder is a voice assistant with eyes for blind and visually impaired people. The iPhone
camera streams live video to our server; the user asks a question out loud — *"What's in
front of me?"*, *"What did that sign say?"*, *"What was written on the door I just passed?"* —
and Blinder finds the right recent frames, writes a short, honest answer, and the phone
speaks it. English, French and Arabic.

> **Blinder is a helper, not a replacement for a white cane or a guide dog.** The app says so
> at every start, aloud and to VoiceOver.

Course project — *Multimedia Database and Image Processing*, Fall 2026/2027.
Results: [`tests/report/results.md`](tests/report/results.md) · Demo: [`DEMO.md`](DEMO.md) ·
Team: [`TEAM.md`](TEAM.md) · API contract: [`docs/API.md`](docs/API.md)

## How it works

```mermaid
flowchart LR
  subgraph Phone["iPhone (Swift 6, iOS 26)"]
    CAM[Camera<br/>AVFoundation] --> MTL[Metal 4 quick filter<br/>sharpness · brightness · new?]
    MTL --> FACE[Vision face blur<br/>+ Core Image fixes]
    FACE --> LK[LiveKit WebRTC<br/>H.264 via VideoToolbox]
    FACE --> DOOR[Core ML door model<br/>Neural Engine]
    DOOR -->|vibrate + "Door ahead"| USER((User))
    MIC[Speech-to-text<br/>on device] -->|POST /api/ask| API
    API -->|NDJSON: text + PCM audio| SPK[Audio player<br/>AVSpeech backup]
    SPK --> USER
  end
  LK --> LKS[LiveKit server]
  LKS --> ING[Ingest<br/>OpenCV final pick<br/>dark fix · face guard]
  LKS --> DASH[Dashboard<br/>Next.js]
  ING -->|JPEG| MINIO[(MinIO)]
  ING -->|row| PG[(PostgreSQL)]
  ING -->|frames.kept| RP{{Redpanda / Kafka}}
  RP --> OCR[OCR worker<br/>PaddleOCR EN/FR/AR]
  RP --> OBJ[Object worker<br/>YOLO + door model<br/>TensorRT on NVIDIA]
  RP --> EMB[Embedding worker<br/>SigLIP 2]
  OCR --> PG
  OBJ --> PG
  EMB --> QD[(Qdrant)]
  RP -->|frames.ready · alerts · qa| API[FastAPI]
  API -->|hybrid search| PG
  API --> QD
  API -->|confident?| CL[Claude Sonnet 5.5<br/>Opus 5.5 for hard ones<br/>Haiku 5.5 for time words]
  CL --> SAFE["'safe' filter<br/>per sentence"] --> TTS[ElevenLabs<br/>streaming]
  API -->|WebSocket| DASH
  CLEAN[Cleanup job<br/>every 30 s] -->|delete > 10 min| PG
  CLEAN --> QD
  CLEAN --> MINIO
```

1. The phone films. A **Metal 4** compute pass scores each frame (Laplacian-variance sharpness,
   brightness, difference from the last kept frame) and drops blurry or repeated frames — while
   always sending at least 5 fps so the live view never freezes. **Faces are blurred on the phone**
   (Apple Vision, detection only) before anything leaves the device.
2. Video goes over **WebRTC** to a self-hosted **LiveKit** server; the dashboard watches the same stream.
3. The server's **ingest** process pulls frames and makes the final pick with **OpenCV** (≤ 1 kept
   frame/s: sharp, bright enough, new, plus a "heartbeat" frame every 5 s when standing still),
   brightens dark frames (CLAHE + gamma), blurs any face the phone missed, and publishes to Kafka.
4. Three **workers** consume `frames.kept` in parallel: **PaddleOCR** (Latin + Arabic readers per text box),
   **YOLO** (COCO + our fine-tuned door model), and **SigLIP 2** embeddings. Images → MinIO,
   text/objects/scores → PostgreSQL (full-text index), vectors → Qdrant. The last worker to finish
   publishes `frames.ready`.
5. The user asks a question; the phone transcribes it **on device** and sends text + language to `POST /api/ask`.
6. The server parses **time words** ("just passed" = last 30 s, "earlier" = last 10 min, "now" = latest),
   runs a **hybrid search** (PostgreSQL full-text + trigram on OCR text, Qdrant meaning, detected objects,
   recency), takes the top 3 frames and computes a **confidence** score.
7. **Low confidence → "I'm not sure"**, instantly, without calling the AI. Otherwise the 3 frames + OCR text +
   objects + question go to **Claude** with a fixed, cached system prompt.
8. Claude's answer streams back sentence by sentence; each sentence passes the **"safe" filter** before
   **ElevenLabs** turns it into audio that streams to the phone — speech starts before the answer is finished.
9. Question, answer, frames used, confidence and the time of every step are saved (dashboard *Questions* page).
10. A **cleanup job** deletes everything older than the retention window from PostgreSQL, Qdrant and MinIO together.

Bonus: **door warnings** — a Core ML YOLO model fine-tuned on Open Images "Door" runs on the Neural
Engine; a door close and centred for 4 frames in a row → vibration + "Door ahead" (10 s cooldown),
also shown live on the dashboard.

## Run it (5 commands)

Requirements: Docker (Compose v2), [uv](https://docs.astral.sh/uv/), Node 22, Xcode 26+ for the app.

```bash
git clone <this repo> blinder && cd blinder
make env            # creates .env with random secrets + your LAN IP — then add ANTHROPIC_API_KEY and ELEVENLABS_API_KEY
make models         # downloads SigLIP 2, YOLO and PaddleOCR weights once (~2 GB)
make up             # starts everything: infrastructure, API, ingest, workers, cleanup, dashboard, Grafana
open http://localhost:3000    # dashboard (password printed by `make env`) → Accounts, Live, Timeline
```

Then build the app (`cd ios-app && xcodegen generate && open Blinder.xcodeproj`, set your team and
this Mac's address in `Config/Local.xcconfig`, run on an iPhone on the same Wi-Fi), listen to the
disclaimer, and **sign in**: Sign in with Apple, or create an account with an email and a password.
Sign in with Apple needs the app's bundle ID in `APPLE_AUDIENCE` in `.env`.
Details: [`ios-app/README.md`](ios-app/README.md), [`dashboard/README.md`](dashboard/README.md).

**No iPhone at hand?** `make simulate-phone` publishes one of the test-set walks into LiveKit as a
WebRTC video track, exactly like the app does, so the whole server pipeline (ingest, workers,
search, dashboard) can be watched and questioned.

**Docker memory:** everything in containers (`make up`) needs about 8–10 GB for Docker (two copies
of SigLIP 2, YOLO, Redpanda, Grafana…). With Colima: `colima stop && colima start --cpu 6 --memory 10`
(this restarts any other containers you run in Colima). `make dev` needs only ~2 GB for Docker: the
Python services run natively and use the Mac's GPU.

| Service | URL |
|---|---|
| Dashboard | http://localhost:3000 |
| API (+ `/docs`, `/metrics`, `/readyz`) | http://localhost:8000 |
| Grafana (*Blinder* dashboard) | http://localhost:3001 |
| Prometheus | http://localhost:9090 |
| MinIO console | http://localhost:9001 |
| LiveKit | ws://localhost:7880 |

Open the dashboard and the API through the **same host name** (both `localhost`, or both the LAN IP):
the login cookie is SameSite=Lax.

**Apple-silicon Macs:** Paddle publishes no Linux ARM build, so `make up` runs the OCR worker natively
(`uv`) next to the containers; on an x86/NVIDIA Linux host it runs in a container (`--profile ocr`),
and `--profile gpu` runs YOLO with TensorRT. `make dev` runs every Python service natively (fast
reload, Apple GPU for the models) with only the infrastructure in Docker.

### Fallback mode (no Kafka, no GPU)

```bash
make lite           # PostgreSQL + ONE process: API + ingest + workers + cleanup, CPU models, Claude only
```

The phone sees `"stream": "http"` in `/api/config` and uploads one frame per second over HTTP
instead of WebRTC, and speaks answers with its own voice. Everything else (search, confidence,
"I'm not sure", the "safe" filter, retention) works the same. On x86 hosts `make lite-docker` runs it in Docker.

## Deploy to AWS

[`infra/aws/`](infra/aws/README.md) runs the same system on managed AWS services, written as
OpenTofu (Terraform-compatible) code: CloudFront (free `*.cloudfront.net` HTTPS name) in front of
an internal load balancer, ECS Fargate for the API, dashboard, ingest, workers (on Spot), cleanup
and Qdrant, RDS PostgreSQL (Multi-AZ), Amazon MSK, S3, Secrets Manager, and a self-healing LiveKit
host on EC2 (`live.<ip>.sslip.io`), so camera video never leaves the account. About $530/month
running, about $155 paused; nothing is created until `make aws-apply`.

```bash
aws configure --profile blinder      # once, in your own terminal
make aws-bootstrap && make aws-apply # state bucket, then the infrastructure (~40 min the first time)
make aws-secrets && make aws-build && make aws-deploy   # keys, images, run -> prints the app URL
make aws-stop / make aws-start / make aws-destroy
```

## Test it

```bash
make infra          # PostgreSQL etc. for the integration tests
make test-server    # pytest: unit + integration (fake Claude/ElevenLabs, real database)
make test-models    # slow: real SigLIP 2, YOLO and PaddleOCR on real images
make test-dashboard # Playwright end-to-end tests against a mock API
make test-ios       # XCTest on the iOS simulator
make lint           # ruff, mypy, ESLint, Prettier, SwiftLint
```

CI (`.github/workflows/ci.yml`) runs lint + tests for all three on every push.

**The course numbers** (speed, recall@3, accuracy, honesty, "safe" violations):

```bash
make testset        # build the proxy walks (until the team's recorded walks are in tests/testset/walks)
make eval           # replay every walk through the real pipeline (threshold 0 = every question reaches Claude)
make report         # calibrate the threshold on half the walks, report on the other half → tests/report/results.md
```

## Privacy rules (enforced in code)

1. **Never says "safe"** — in Claude's instructions *and* a code filter on every sentence before it is
   spoken, on the server and on the phone (EN/FR/AR word lists in [`shared/safety_terms.json`](shared/safety_terms.json),
   42 shared test cases both sides must pass). French uses "Je ne suis pas certain" so "sûr" can be banned outright.
2. **"I'm not sure" when evidence is weak** — retrieval confidence (`0.5·match + 0.3·evidence + 0.2·recency`)
   below a threshold calibrated on the test set → the fixed phrase, no AI call.
3. **Only what the camera saw** — Claude gets only the frames, their OCR text and objects; the prompt forbids outside knowledge.
4. **No face recognition, ever** — faces are blurred on the phone before frames leave it, and blurred again on the
   server (YuNet detector). Nothing computes face embeddings or identities; the prompt forbids identifying people.
5. **Old frames are deleted automatically** — default 10 minutes (`RETENTION_SECONDS`), from PostgreSQL, Qdrant and
   MinIO together, every 30 s, plus orphan sweeps. Question history (text only) is kept 30 days (`QUESTION_RETENTION_DAYS`).
6. **Three languages** — English, French, Arabic everywhere: speech-to-text, time words, search, answers, voice, app UI (RTL).
7. **A helper, not a replacement** — the disclaimer at every app start.
8. **Keys only on the server** — Anthropic and ElevenLabs keys live in `.env` (gitignored); the phone holds a revocable
   token from signing in to its account and short-lived LiveKit tokens minted by the server.
9. **Each account only sees its own camera** — every frame, vector, image, question and alert carries its account;
   search filters on it in PostgreSQL and Qdrant, a phone cannot watch another phone's video, and the ingest only
   records phones signed in to an account. Passwords are scrypt hashes; Apple sign-ins are checked against Apple's
   keys, our bundle ID and a one-time nonce. **Deleting an account** (in the app, or by an admin) removes all of its
   frames from PostgreSQL, Qdrant and MinIO at once, with its questions, alerts and phones.

Test participants: only people who agreed to take part are filmed or asked for feedback; the feedback
form refuses to store anything without the consent box; recordings are never committed.

## Design decisions (agreed before building)

| # | Decision | Why |
|---|---|---|
| D1 | LiveKit's WebRTC encoder (VideoToolbox, H.264) encodes the live stream; VideoToolbox HEVC is used directly by the walk recorder | No second encoder for the same frames |
| D2 | The phone drops blurry/repeated frames but always sends ≥ 5 fps; the server makes the final pick | Live view never freezes |
| D3 | Real PaddleOCR; native on Apple silicon, container on x86 | Paddle has no Linux ARM wheel |
| D4 | TensorRT export/loading code is included but untestable here (no NVIDIA GPU) | CPU/MPS path tested instead |
| D5 | Second face-blur pass on the server | Defence in depth |
| D6 | "Hey Siri, ask Blinder" → Siri asks for the question | App Shortcut phrases cannot hold free text |
| D7 | Arabic speech-to-text falls back to the server (ElevenLabs Scribe) when the device can't do it | On-device Arabic support varies |
| D8 | French "not sure" = "Je ne suis pas certain"; every "sûr" is blocked | "pas sûr" would collide with the ban |
| D9 | `/api/ask` streams NDJSON (text, PCM audio, timings); "not sure" audio is pre-rendered | Lowest time to first sound |
| D10 | Lite mode: one process, in-process bus, embedded Qdrant, files instead of MinIO | Demo works without Kafka/GPU |
| D11 | Accounts instead of pairing: Sign in with Apple, or email + password; one revocable token per signed-in phone | No API key on the phone; replaces the first QR-code pairing (changed 2026-10-22) |
| D12 | One LiveKit room for every phone; the server maps `phone-<device id>` to its account, phones cannot subscribe | Simple ingest, still private per account |
| D13 | A `plan` field on accounts and one `can_use()` check in the server | Payments plug in later without touching every route |

Also: MinIO stopped publishing container images in 2025, so `infra/minio/Dockerfile` builds the last
official release from source.

## Configuration

Everything is an environment variable; see [`.env.example`](.env.example). The ones you will touch:
`ANTHROPIC_API_KEY`, `ELEVENLABS_API_KEY`, `PUBLIC_HOST` (the Mac's LAN IP), `RETENTION_SECONDS`,
`CONFIDENCE_THRESHOLD`, `CLAUDE_MODEL_MAIN/FAST/HARD`, `BLINDER_MODE` (`full` / `lite`).

## Known limits

- **Not tested on a real iPhone in this repository's CI** — camera capture, Metal 4 on device, LiveKit
  streaming, on-device speech, haptics, Siri and the Neural Engine run only on hardware; the simulator
  covers logic, UI and the Metal 3 fallback.
- **TensorRT** is written but has not run (no NVIDIA GPU was available).
- **The results report uses proxy walks** (real photos + rendered signs, replayed with a simulated
  clock) until the team's recorded walks are added; re-run `make eval && make report` then.
- **The "safe" rule is absolute**: a sign that literally says "Safe Exit" is not read out (the sentence is
  dropped). Arabic words sharing the root أمن (e.g. "الأمن العام") are also filtered.
- **Door warnings are a hint, not a guarantee**: the fine-tuned YOLO26n reaches precision 0.64 /
  recall 0.38 at the app's confidence (mAP50 0.47) on 244 held-out Open Images photos — it misses
  most doors ([`models/door-yolo/README.md`](models/door-yolo/README.md)). A first version also "saw"
  doors in blank walls; a hard-negative round cut false alarms on real door-free photos from 14 % to
  10 % (and to 0 % on synthetic walls), and the phone additionally ignores flat frames and boxes that
  fill the whole view.
- **OCR is the slowest worker** on a Mac CPU: median 0.4 s per kept frame, p95 1.7 s on text-heavy
  frames, so a long run of busy signs queues up briefly (visible as "lag" on the dashboard).
- **Rate limits are per process** (in memory) — fine for one server, not for a fleet.
- **Time** is the server's clock: the phone's capture time is not carried in the WebRTC stream; the
  ~0.1–0.3 s transport delay is ignored.
- **Search by meaning** in Arabic is weaker than in English (SigLIP 2 saw less Arabic text in training);
  OCR text search and objects compensate.

## Repository layout

| Folder | What lives there |
|---|---|
| `ios-app/` | Native iPhone app — see its README |
| `server/` | Python 3.13 backend (`blinder` package): `api/`, `ingest/`, `workers/`, `vision/`, `ask/`, `tts/`, `cleanup/`, `db/`, `storage/`, `bus/`; Alembic migrations |
| `dashboard/` | Next.js dashboard |
| `models/` | Door detector: dataset fetch, fine-tuning, evaluation, Core ML + TensorRT export |
| `shared/` | Phrases and "safe" word lists used by both the server and the phone |
| `tests/` | Test set, replay harness (`eval/`), results report (`report/`) |
| `infra/` | LiveKit, Redpanda, MinIO build, OpenTelemetry, Tempo, Prometheus, Grafana |
| `docs/API.md` | The API contract |
