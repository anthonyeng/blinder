# Blinder — an AI that describes the world out loud

Blinder is a voice assistant with eyes for blind and visually impaired people. The iPhone
camera streams live video to our server; the user asks a question out loud — *"What's in
front of me?"*, *"What did that sign say?"*, *"What was written on the door I just passed?"* —
and Blinder finds the right recent frames, writes a short, honest answer, and the phone
speaks it. English, French and Arabic. On the phone itself, detectors name what is around and
warn about doors, cars and stairs; a call for help, a fall or a car coming at the person
alerts their family on the Blinder website.

> **Blinder is a helper, not a replacement for a white cane or a guide dog.** The app says so
> at every start, aloud and to VoiceOver.

Course project — *Multimedia Database and Image Processing*, Fall 2026/2027.
Results: [`tests/report/results.md`](tests/report/results.md) · Demo: [`DEMO.md`](DEMO.md) ·
Team: [`TEAM.md`](TEAM.md) · API contract: [`docs/API.md`](docs/API.md) · Live video:
[`docs/STREAMING.md`](docs/STREAMING.md). The website and dashboard still show the working name *Sighter*.

## Results

Measured on the **synthetic proxy walks** (real Open Images photos with rendered EN/FR/AR signs, replayed
through the real pipeline and real Claude), not on recorded walks: 66 questions over 12 walks, the
"I'm not sure" threshold (0.20) calibrated on 6 walks and the test numbers taken on the other 6.

| Measure | Result |
|---|---|
| Questions answered correctly, all 12 walks | **63 / 66** (64 / 66 on 12-01; Claude's wording varies by one between runs) |
| Right frame in the top 3 (recall@3), test walks | **100%** (24/24) |
| Answer accuracy on things it saw, test walks | **96%** (23/24) |
| Honesty: "I'm not sure" on things it never saw, test walks | **100%** (12/12) |
| Question reaches the server → first sentence ready (median / p90) | **1.43 s / 2.47 s** (target < 2.5 s; 1.12 s / 1.77 s on 12-01 — our steps are unchanged, Claude's first token was 978 ms vs 754 ms) |
| "Safe" spoken | **0** |

Full report with charts: [`tests/report/results.md`](tests/report/results.md). Sonnet 5.5 vs Opus 5.5 as the
answering model (12-01: same 64/66, Sonnet twice as fast): [`tests/report/model_comparison.md`](tests/report/model_comparison.md).

## How it works

```mermaid
flowchart LR
  subgraph Phone["iPhone (Swift 6, iOS 26)"]
    CAM["Camera 1080p, 30 fps<br/>shutter ≤ 1/60 s"] --> MTL[Metal 4 quick filter<br/>sharpness · brightness · new?]
    MTL --> FACE[Vision face blur<br/>+ Core Image fixes]
    FACE --> LK["LiveKit WebRTC<br/>one 1080p H.264 layer, 4–8 Mbps"]
    FACE -->|kept frames| DET["Item detection, Core ML<br/>YOLO11m · Everyday · YOLOE-Blinder<br/>Apple Vision · MobileCLIP · door model"]
    DET -->|"door, car, stairs ahead"| USER((User))
    DET -->|wrist taps| WATCH[Apple Watch]
    DET -->|detections| LK
    DANGER[Danger monitor<br/>SOS · fall · vehicle · not moving]
    MIC[Speech-to-text<br/>on device]
    SPK[Audio player<br/>AVSpeech backup] --> USER
  end
  DANGER -->|POST /api/danger-alerts| API[FastAPI]
  MIC -->|POST /api/ask| API
  API -->|NDJSON: text + PCM audio| SPK
  LK --> LKS[LiveKit server]
  LKS --> ING[Ingest<br/>OpenCV final pick<br/>dark fix · face guard]
  LKS -->|video + boxes| DASH["Website, Next.js<br/>team dashboard · family home"]
  LKS --> VER[Claude live verifier<br/>checks the phone's boxes]
  VER -->|verified labels| LKS
  LKS --> HLS[HLS bridge + MediaMTX<br/>replay last minute]
  HLS --> DASH
  ING -->|JPEG| MINIO[(MinIO)]
  ING -->|row| PG[(PostgreSQL)]
  ING -->|frames.kept| RP{{Redpanda / Kafka}}
  RP --> OCR[OCR worker<br/>PaddleOCR EN/FR/AR]
  RP --> OBJ[Object worker<br/>YOLO11 + door model + Everyday<br/>TensorRT on NVIDIA]
  RP --> EMB[Embedding worker<br/>SigLIP 2]
  OCR --> PG
  OBJ --> PG
  EMB --> QD[(Qdrant)]
  RP -->|frames.ready · alerts · danger · qa| API
  API -->|query understanding + hybrid search| PG
  API --> QD
  API -->|confident?| CL[Claude Sonnet 5.5 answers<br/>Opus 5.5 on a repeat<br/>Haiku 5.5 for time + object words]
  CL --> SAFE["'safe' filter<br/>per sentence"] --> TTS[ElevenLabs<br/>streaming]
  API -->|WebSocket · danger alerts| DASH
  CLEAN[Cleanup job<br/>every 30 s] -->|delete > 10 min| PG
  CLEAN --> QD
  CLEAN --> MINIO
```

1. The phone films at 1080p and 30 fps (shutter ≤ 1/60 s, so walking does not smear). **Faces are blurred
   on the phone** on every frame (Apple Vision, detection only) before anything leaves the device, and
   every frame goes live as **one 1080x1920 H.264 layer at 4–8 Mbps** (a 4 Mbps floor; a hot phone cuts
   analysis, never the frame rate). A **Metal 4** compute pass scores sharpness (Laplacian variance),
   brightness and novelty, so only sharp, new frames are analysed.
2. Video goes over **WebRTC** to a self-hosted **LiveKit** server; the team dashboard watches the same
   stream about 0.1–0.3 s behind, with the phone's detection boxes on it. A second output, **LL-HLS**
   through MediaMTX, gives "Replay last minute" and a backup player when WebRTC can't connect.
3. The server's **ingest** process pulls frames and makes the final pick with **OpenCV** (≤ 1 kept
   frame/s: sharp, bright enough, new, plus a "heartbeat" frame every 5 s when standing still),
   brightens dark frames (CLAHE + gamma), blurs any face the phone missed, and publishes to Kafka.
4. Three **workers** consume `frames.kept` in parallel: **PaddleOCR** (Latin and Arabic readers on every
   text box), **YOLO** (YOLO11 for COCO objects, our fine-tuned door model, and the Open Images
   "Everyday" detector for stairs, doors, benches, signs…), and **SigLIP 2** embeddings. Images → MinIO,
   text/objects/scores → PostgreSQL (full-text index), vectors → Qdrant. The last worker to finish
   publishes `frames.ready`.
5. The user asks a question; the phone transcribes it **on device** and sends text + language to `POST /api/ask`.
6. The server **reads the question**: time words ("just passed" = last 30 s, "earlier" = last 10 min,
   "now" = latest); object words in EN/FR/AR → the detectors' labels and an English name for SigLIP 2
   (`ask/lexicon.py`: Arabic normalization, clitics, plurals); Claude Haiku 5.5 only when the rules can't
   decide. A **hybrid search** (PostgreSQL full-text + trigram on OCR text, Qdrant meaning, detected
   objects, recency) takes the top 3 frames and computes a **confidence** score.
7. **Low confidence → "I'm not sure"**, instantly, without calling the AI. Otherwise the 3 frames + OCR text +
   objects + question go to **Claude** with a fixed, cached system prompt; the family's setup survey (vision,
   cane or dog, detail, priorities, places) rides along as a short note in the user turn, so the cache holds.
   **Sonnet 5.5 answers first** (as accurate as Opus 5.5 here, twice as fast); **Opus 5.5 takes over** when the
   same question comes back within a minute or the evidence is only just above the threshold.
8. Claude's answer streams back sentence by sentence; each sentence passes the **"safe" filter** before
   **ElevenLabs** turns it into audio that streams to the phone — speech starts before the answer is finished.
9. Question, answer, frames used, confidence and the time of every step are saved (dashboard *Questions* page).
10. A **cleanup job** deletes everything older than the retention window from PostgreSQL, Qdrant and MinIO together.

## On the phone: what's around, warnings, danger alerts

**Item detection** ([`ios-app/Blinder/Detection/`](ios-app/Blinder/Detection), Core ML) sends `detections`
packets that the dashboard draws over the live video:

- **YOLO11m** (8-bit, COCO) about 5 times a second; **YOLOE-Blinder** (YOLOE-11m, 1,360 names in EN/FR/AR)
  and **Everyday** (Ultralytics' YOLOv8m Open Images model cut to our 80 everyday classes: doors, door
  handles, stairs, benches, bins…) about twice a second.
- **Per-class routing**: for each of Everyday's 80 classes the phone keeps the boxes of the model that was
  best on a validation split (YOLO11 28 classes, Everyday 38, YOLOE 14). Held-out mAP50 goes from 0.412 to
  **0.573** on 76 Open Images classes, and from 0.443 to 0.411 on the LVIS test set
  ([`routing.md`](models/everyday/results/routing.md)).
- **Apple Vision** names the scene and reads signs, **MobileCLIP-S0** matches the focus items, our **door
  model** drives "Door ahead", and a **lens-smudge check** (iOS 26) asks the user to wipe the camera.

On the server, the **Claude live verifier** (`blinder verify`) shows Claude Haiku 5.5 the phone's boxes on the
newest frame about every 2 s; the Live page marks corrected labels and dashes missed objects (≤ $2 an hour).

**Warnings to the person** (voice + haptics): *door ahead*, *car very close* (a vehicle box covering a quarter
of the picture that grew 1.5× within a second, with its side), *stairs ahead*. The **Apple Watch** taps a
pattern per category (doors, people, vehicles, bikes, stairs, poles, obstacles, furniture) when one is close
and centred in 3 packets in a row.

**Danger alerts to the family** ([`ios-app/Blinder/Safety/`](ios-app/Blinder/Safety)): an **SOS** said aloud
("help me", "au secours", "ساعدني") or the SOS button held 1.5 s, a **fall** (CoreMotion; "Are you OK?"
first), a **vehicle** coming at the person, or **no movement** for 15 minutes. The phone sends a face-blurred
snapshot and its location and retries for 5 minutes; "I'm OK" cancels. The family's home page beeps and
shows it in red with the snapshot, a map link and **"I'm on it"**. Stairs are told to the person only.

Without a server, the phone describes the latest frame itself with Apple's **FastVLM-0.5B** (MLX, downloaded once).

## The family website

A family member signs up at `/signup` (their account, the person's iPhone sign-in, a demo checkout — 7-day
trial, never charges — and a setup survey); `/home` shows the person, **their iPhone's camera live** with the
detection boxes and Claude's "what's around" (only that person's LiveKit room: [`docs/STREAMING.md`](docs/STREAMING.md)),
the plan, the editable survey and the danger alerts. Family accounts cannot sign in on the phone; the
dashboard is for the Blinder team.

**The admin panel** (`/admin`, team sign-in; "Admin" in the console's sidebar): families, people, demo plans
and demo revenue (never charged), phones live now; each account's phones, care links and plan, with extend /
end trial, cancel, reactivate, disable, a new password shown once, sign out everywhere and delete with all
its data; what every Claude and ElevenLabs call cost (and the free 10,000 ElevenLabs characters a month);
service heartbeats, disk and database size; remote switches for the phone's features; an audit log.

## Run it (5 commands)

Requirements: Docker (Compose v2), [uv](https://docs.astral.sh/uv/), Node 22, Xcode 26+ for the app.

```bash
git clone <this repo> blinder && cd blinder
make env            # creates .env with random secrets (PUBLIC_HOST=auto) — then add ANTHROPIC_API_KEY and ELEVENLABS_API_KEY
make models         # downloads SigLIP 2, YOLO and PaddleOCR weights once (~2 GB)
make up             # starts everything: infrastructure, API, ingest, workers, cleanup, dashboard, Grafana
open http://localhost:3000    # dashboard (password printed by `make env`) → Dashboard, Live, Timeline; family sign-up at /signup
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
Python services run natively and use the Mac's GPU. Only `make dev` starts the Claude live verifier and
the LL-HLS replay (the replay needs `livekit-server`, `mediamtx` and `ffmpeg` installed, e.g. with Homebrew).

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

## Use it from anywhere (one user, free): Tailscale

The whole system stays on the Mac — live video, the family website, `/admin` — and the iPhone (or a
laptop) reaches it from any network through [Tailscale](https://tailscale.com) (a private WireGuard
network; nothing is uploaded to a cloud). Render's free plan cannot do this: 512 MB cannot hold the
vision models, and no Render plan carries LiveKit's UDP (its cloud mode, below, runs without both).

1. Mac (once per boot): `sudo brew services start tailscale && sudo tailscale up` (brew formula, the
   daemon keeps running with the lid shut). iPhone: the Tailscale app, same account, VPN on.
2. `.env`: `PUBLIC_HOST=tailscale`, then `make dev-stop && make dev` — LiveKit and `/api/config` use the
   Mac's `100.x` address (`tailscale ip -4`); if Tailscale is down it falls back to the Wi-Fi address
   and the API logs `api.public_host how=tailscale-missing`.
3. iPhone app: Settings → Server address → `http://<100.x address>:8000`, sign in again. Website from a
   laptop on the same tailnet: `http://<100.x address>:3000`.

For a demo on a room's Wi-Fi, `PUBLIC_HOST=auto` (the LAN path) is the more robust choice.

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

## Render (free, cloud mode)

[`render.yaml`](render.yaml) is a Render Blueprint (region frankfurt, plan free): `blinder-db` (free
Postgres), `blinder-api` with `BLINDER_MODE=cloud`, and `blinder-web`. Cloud mode is one process on the
base dependencies only (no `vision`/`ocr` extras). Measured on the Mac (12-02, RSS): about 180 MB at rest and
at most 245 MB while frames come in and Claude answers, of the plan's 512 MB; the website (Next standalone) about 75 MB.

- **Works:** accounts and sign-in, the phone's frames over HTTPS (`/api/config` says `"stream": "http"`,
  or `"livekit+http"` with LiveKit Cloud, below; one frame every 2 s: `MAX_KEPT_FPS=0.5` for the 0.1 CPU), face blur (YuNet; every face found, no dog/cat
  exception), questions answered by Claude from 2–6 frames picked by time and intent
  ([`blinder/ask/timepick.py`](server/blinder/ask/timepick.py): "now" = the newest seconds, "earlier" =
  spread over the 10 minutes, "2 minutes ago" = around then; Claude reads the signs itself), every answer
  rule ("I'm not sure", never "safe", never who a person is, the family survey), describe a photo, danger
  alerts, the family website and `/admin`, and deletion of frames after 10 minutes.
- **Live video through LiveKit Cloud (optional):** set `LIVEKIT_URL=wss://<project>.livekit.cloud`,
  `LIVEKIT_API_KEY` and `LIVEKIT_API_SECRET` (that project's key; replace the secret the Blueprint
  generated) on `blinder-api`. `/api/config` then says `"stream": "livekit+http"`: the phone publishes its
  camera to LiveKit Cloud (room `person-<account id>`, as on the Mac) **and** keeps uploading its kept frames
  to `POST /api/frames` for memory and answers (0.5 CPU cannot decode video). The API only signs tokens
  with that key (PyJWT; it never joins a room: no ingest, Claude verifier or HLS bridge, and `/readyz` does
  not look at LiveKit). The team's `/live` and the family's live card connect to the URL in the token and
  draw the boxes from the phone's data packets; there is no "Replay last minute" or backup player (no
  LL-HLS in cloud mode). Without the three variables nothing changes (`"stream": "http"`, tokens `409`).
  Known limit: signing a phone out does not kick it out of the LiveKit Cloud room (its token lasts 6 h;
  the app leaves the room itself).
- **The ElevenLabs voice (optional):** set `ELEVENLABS_API_KEY` (and, if not the defaults,
  `ELEVENLABS_VOICE_ID`, `ELEVENLABS_MODEL_ID`, `ELEVENLABS_STABILITY`, `ELEVENLABS_SIMILARITY`,
  `ELEVENLABS_STYLE`, `ELEVENLABS_SPEED`, `ELEVENLABS_SPEAKER_BOOST`). `/api/config` then says `"tts":
  "elevenlabs"` and answers stream audio as on the Mac. The fixed phrases are recorded on first use, not at
  start (the disk is wiped at every deploy, which would spend the 10,000 free characters again); when
  ElevenLabs refuses (wrong key, quota used up, rate limit) the voice pauses and the phone speaks with its own
  voice, without retrying in a loop. Without the key the phone always speaks itself.
- **Does not:** live video and the family's live view without LiveKit Cloud (no UDP, so no LiveKit server on Render), the server's vision models
  (no OCR, YOLO or SigLIP search: no confidence score, so Claude itself says "I'm not sure"), and the
  Claude live verifier.
- **Free-plan limits:** each service sleeps after 15 minutes without traffic (the first request then
  takes about a minute), the disk is wiped at every restart (frames only live 10 minutes anyway), and
  the free database expires 30 days after it was created.
- **The website talks to the API through itself:** it is built with `NEXT_PUBLIC_API_SAME_ORIGIN=1`, so the
  browser only calls `https://blinder-web.onrender.com/api/...` and Next forwards `/api/*` to
  `API_INTERNAL_URL`. `onrender.com` is a public suffix: a cookie set by the API's own host would be
  third-party there, and Safari/iOS drop it. Free services cannot receive private-network traffic, so
  `API_INTERNAL_URL` is the API's public address, read when the website is built (redeploy after
  changing it). The WebSockets pass through the rewrite too (checked with the standalone server); when
  one does not get through, the console polls `GET /api/status`.
- **Set by hand** when the Blueprint is created: `ANTHROPIC_API_KEY`, `DASHBOARD_PASSWORD`
  (`/admin`), optionally `LIVEKIT_URL` / `LIVEKIT_API_KEY` / `LIVEKIT_API_SECRET` (LiveKit Cloud), and `API_INTERNAL_URL` (e.g. `https://blinder-api.onrender.com`, the name Render gave
  `blinder-api`). If the API's address is not `blinder-api.onrender.com`, change `DASHBOARD_ORIGINS` too.
- **iPhone app:** Settings → Advanced → Server address → `https://blinder-api.onrender.com` (the API's
  address: https, no port, no path), then sign in again. Accounts live in the Render database, not on the Mac.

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
3. **Only what the camera saw** — Claude gets only the frames, their OCR text and objects (plus the family's
   survey note, marked as information, not instructions); the prompt forbids outside knowledge. The live
   verifier sends Claude one face-blurred frame about every 2 s per streaming phone, under an hourly budget.
4. **No face recognition, ever** — faces are blurred on the phone before frames leave it, and blurred again on the
   server (YuNet detector), danger-alert snapshots included. Nothing computes face embeddings or identities; the prompt forbids identifying people.
5. **Old frames are deleted automatically** — default 10 minutes (`RETENTION_SECONDS`), from PostgreSQL, Qdrant and
   MinIO together, every 30 s, plus orphan sweeps. Question history (text only) is kept 30 days (`QUESTION_RETENTION_DAYS`).
   A danger alert's snapshot (already face-blurred) is kept 7 days for the family, then deleted; the alert itself,
   with its GPS position, 30 days (`DANGER_ALERT_RETENTION_DAYS`). The live verifier's correction logs: 7 days.
6. **Three languages** — English, French, Arabic everywhere: speech-to-text, time words, search, answers, voice, app UI (RTL).
7. **A helper, not a replacement** — the disclaimer at every app start.
8. **Keys only on the server** — Anthropic and ElevenLabs keys live in `.env` (gitignored); the phone holds a revocable
   token from signing in to its account and short-lived LiveKit tokens minted by the server.
9. **Each account only sees its own camera** — every frame, vector, image, question and alert carries its account;
   search filters on it in PostgreSQL and Qdrant, every account's phones stream into their own LiveKit room, a
   phone cannot watch another phone's video, and the ingest only records phones signed in to that room's account
   with a running plan. A family member sees only the people linked to their account: their live camera (a
   token for that person's room only), plan, survey and danger alerts. Passwords are scrypt hashes; Apple sign-ins are checked against Apple's
   keys, our bundle ID and a one-time nonce. **Deleting an account** (in the app, or by an admin) removes all of its
   frames from PostgreSQL, Qdrant and MinIO at once, with its questions, alerts and phones.

Test participants: only people who agreed to take part are filmed or asked for feedback; the feedback
form refuses to store anything without the consent box; recordings are never committed.

## Design decisions (agreed before building)

| # | Decision | Why |
|---|---|---|
| D1 | LiveKit's WebRTC encoder (VideoToolbox, H.264) encodes the live stream; VideoToolbox HEVC is used directly by the walk recorder | No second encoder for the same frames |
| D2 | Every face-blurred frame goes live at 30 fps; the phone's keep policy only picks the frames it analyses; the server makes the final pick | Dropping frames before LiveKit made the live view stutter (changed 2026-11-30) |
| D3 | Real PaddleOCR; native on Apple silicon, container on x86 | Paddle has no Linux ARM wheel |
| D4 | TensorRT export/loading code is included but untestable here (no NVIDIA GPU) | CPU/MPS path tested instead |
| D5 | Second face-blur pass on the server | Defence in depth |
| D6 | "Hey Siri, ask Blinder" → Siri asks for the question | App Shortcut phrases cannot hold free text |
| D7 | Arabic speech-to-text falls back to the server (ElevenLabs Scribe) when the device can't do it | On-device Arabic support varies |
| D8 | French "not sure" = "Je ne suis pas certain"; every "sûr" is blocked | "pas sûr" would collide with the ban |
| D9 | `/api/ask` streams NDJSON (text, PCM audio, timings); "not sure" audio is pre-rendered | Lowest time to first sound |
| D10 | Lite mode: one process, in-process bus, embedded Qdrant, files instead of MinIO | Demo works without Kafka/GPU |
| D11 | Accounts instead of pairing: Sign in with Apple, or email + password; one revocable token per signed-in phone | No API key on the phone; replaces the first QR-code pairing (changed 2026-10-22) |
| D12 | One LiveKit room per person (`person-<account>`); every token names one room; phones cannot subscribe | The family sees the live camera: the SFU, not the browser, keeps other people's video and packets out (changed 2026-12-02; was one room for every phone) |
| D13 | A `plan` field on accounts and one `can_use()` check in the server | Payments plug in later without touching every route |
| D14 | One 1080p layer with a 4 Mbps floor instead of simulcast; LL-HLS only for replay and fallback | The uplink estimate kept the 1080p and 720p layers off; one encoder runs cooler; WebRTC is sub-second ([`docs/STREAMING.md`](docs/STREAMING.md)) |
| D15 | Three detectors on the phone, one owner per class chosen on a validation split | Each model is best at different things; the test split is never used to choose |
| D16 | Danger alerts go to the family website only; stairs warn the person only | No SMS or email for the course; an alert for every staircase would teach the family to ignore them |
| D17 | Sonnet 5.5 answers first, Opus 5.5 on a repeated question | Same accuracy, twice as fast ([`model_comparison.md`](tests/report/model_comparison.md)) |

Also: MinIO stopped publishing container images in 2025, so `infra/minio/Dockerfile` builds the last
official release from source.

## Configuration

Everything is an environment variable; see [`.env.example`](.env.example). The ones you will touch:
`ANTHROPIC_API_KEY`, `ELEVENLABS_API_KEY`, `PUBLIC_HOST` (`auto` = the Mac's current LAN IP at every start), `RETENTION_SECONDS`,
`CONFIDENCE_THRESHOLD` (0.20, calibrated in the report), `CLAUDE_MODEL_MAIN/FAST/HARD`, `BLINDER_MODE`
(`full` / `lite` / `cloud`: no models, for Render's free plan), and `VERIFY_MAX_USD_PER_HOUR` for the live verifier's budget.

## Known limits

- **Not tested on a real iPhone in this repository's CI** — camera capture, Metal 4 on device, LiveKit
  streaming, on-device speech, haptics, Siri, the Neural Engine models, fall detection and the Apple Watch
  run only on hardware; the simulator covers logic, UI and the Metal 3 fallback.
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
- **The Everyday detector is not fine-tuned**: the phone and the server use the Open Images model cut to 80
  classes (our fine-tuning runs scored lower). Routing was scored per class, not on the phone's merged output.
- **Danger alerts are heuristics**, tested on synthetic motion traces and detection sequences, not on real
  falls; they reach the family only on the website (no SMS or push).
- **The server's face guard can take an animal's face for a person's**: YuNet blurred the dog of the one Arabic
  "dog" question missed in the report. Since 12-02 a face that lies mostly inside a clear dog or cat box of
  YOLO11n (run only when YuNet found a face: about +7 ms on the Mac's GPU, +20 ms on a CPU) and touches no
  person box is left alone; when that check cannot run, every face is blurred. Not re-measured with `make eval` yet.
- **OCR is the slowest worker** on a Mac CPU: median 0.4 s per kept frame, p95 1.7 s on text-heavy
  frames, so a long run of busy signs queues up briefly (visible as "lag" on the dashboard).
- **Rate limits are per process** (in memory) — fine for one server, not for a fleet.
- **Time** is the server's clock: the phone's capture time is not carried in the WebRTC stream; the
  ~0.1–0.3 s transport delay is ignored.
- **Search by meaning** in Arabic is weaker than in English (SigLIP 2 saw less Arabic text in training):
  object words are translated to English first, and OCR text search and objects compensate for the rest.

## Repository layout

| Folder | What lives there |
|---|---|
| `ios-app/` | Native iPhone app and its Apple Watch app — see its README |
| `server/` | Python 3.13 backend (`blinder` package): `api/`, `accounts/`, `family/`, `ingest/` (+ HLS bridge), `workers/`, `vision/`, `ask/`, `verify/`, `tts/`, `cleanup/`, `db/`, `storage/`, `bus/`; Alembic migrations |
| `dashboard/` | Next.js: the team dashboard and the family website (`/signup`, `/home`) |
| `models/` | Door detector (`door-yolo/`), the phone's Core ML exports and benchmarks (`apple-detection/`: YOLO11m, YOLOE-Blinder, MobileCLIP), the Everyday detector (`everyday/`: dataset, training, evaluation, routing), Claude as a labelling teacher (`claude-teacher/`) |
| `shared/` | Phrases, "safe" word lists and the object vocabulary used by the server, the phone and the dashboard |
| `tests/` | Test set, replay harness (`eval/`), results report (`report/`) |
| `infra/` | LiveKit, MediaMTX, Redpanda, MinIO build, OpenTelemetry, Tempo, Prometheus, Grafana, AWS (OpenTofu) |
| `docs/` | The API contract (`API.md`) and the live video design and measurements (`STREAMING.md`) |
