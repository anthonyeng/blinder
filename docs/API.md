# Blinder API contract

This file is the single source of truth shared by the iPhone app, the server and
the dashboard. If you change a shape here, change all three.

- Base URL: `http://<server>:8000`. All JSON routes live under `/api`.
- Times are ISO 8601 UTC strings (`2026-10-21T14:03:07.123Z`).
- Boxes are normalized `[x1, y1, x2, y2]` in 0..1, origin top-left.
- Languages: `"en" | "fr" | "ar"`.
- Errors: `{"detail": "<message>"}` with a 4xx/5xx status (FastAPI default).

## Who can call what

| Caller | How it authenticates |
|---|---|
| Dashboard (admin) | `blinder_session` cookie from `POST /api/auth/login` (HttpOnly, SameSite=Lax). Browser requests use `credentials: "include"`. |
| iPhone (device) | `Authorization: Bearer <device_token>` from pairing. The phone never holds a third-party API key. |
| Feedback participants | No login; `POST /api/feedback` is public and rate limited. |

Routes marked **admin** accept the cookie. Routes marked **device** accept a
device token. Routes marked **admin|device** accept either.

## Health and metrics (no auth)

- `GET /healthz` → `{"status":"ok"}` (process is up)
- `GET /readyz` → `{"status":"ok"|"degraded","checks":{"db":true,"qdrant":true,"storage":true,"bus":true}}`
- `GET /metrics` → Prometheus text format

## Auth (dashboard)

- `POST /api/auth/login` `{"password": "..."}` → `200 {"ok":true}` + cookie, `401` on a wrong password (rate limited: 5/min/IP)
- `POST /api/auth/logout` → `200 {"ok":true}`
- `GET /api/auth/me` → `200 {"role":"admin"}` or `401`

## Pairing a phone

1. Dashboard: `POST /api/pair/code` (**admin**) →
   `{"code":"482913","expires_at":"...","server_url":"http://172.16.186.59:8000","qr":"blinder://pair?server=http%3A%2F%2F172.16.186.59%3A8000&code=482913"}`
   The dashboard renders `qr` as a QR code. Codes live 5 minutes and work once.
2. Phone scans it, then `POST /api/pair/claim` (no auth, 5/min/IP)
   `{"code":"482913","device_name":"Maya's iPhone"}` → `{"device_id":"uuid","token":"blt_...","server_time":"..."}`
   The phone stores the token in the Keychain.
- `GET /api/devices` (**admin**) → `{"items":[{"id","name","created_at","last_seen_at","revoked":false}]}`
- `DELETE /api/devices/{id}` (**admin**) → `204` (token stops working immediately)

## Config

- `GET /api/config` (**admin|device**) →
```json
{
  "mode": "full",                 // "full" | "lite"
  "stream": "livekit",            // "livekit": publish video to LiveKit; "http": POST /api/frames
  "livekit_url": "ws://172.16.186.59:7880",
  "room": "blinder",
  "languages": ["en", "fr", "ar"],
  "retention_seconds": 600,
  "max_kept_fps": 1.0,
  "tts": "elevenlabs",            // "elevenlabs" | "device" (phone speaks with AVSpeechSynthesizer)
  "door_alerts": true,
  "confidence_threshold": 0.45    // below this the server says "I'm not sure" without calling Claude
}
```

## LiveKit (live video)

- `POST /api/livekit/token` (**admin|device**) → `{"url":"ws://...:7880","token":"<jwt>","room":"blinder","identity":"phone-<device_id>"}`
  - device token: may publish video + data, cannot subscribe.
  - admin token: subscribe only (identity `dashboard-<random>`).
- The phone publishes **one video track named `camera`** (source: camera, H.264, no simulcast).
  Every frame in it already has faces blurred on the phone.
- The phone publishes a JSON data packet on topic **`stats`** about once per second (lossy).
  Counts (`dropped_blurry`, `dropped_repeat`, `faces_blurred`, `enhanced`) are for the last
  one-second window, not totals; `*_fps` and `avg_*` are averages over that window. Frames are
  sent already rotated upright (portrait pixels), so the server does not rotate them again.
```json
{"t": 1761055387123, "camera_fps": 30, "sent_fps": 9.5, "dropped_blurry": 12, "dropped_repeat": 40,
 "faces_blurred": 1, "avg_sharpness": 182.4, "avg_brightness": 0.46, "enhanced": 3, "thermal": "nominal"}
```

## Frames

- `POST /api/frames` (**device**) — used when `stream == "http"` (lite mode) or as a fallback.
  `multipart/form-data`: `image` (JPEG, ≤ 2 MB, faces already blurred), `captured_at`, `session_id`,
  optional `sharpness`, `brightness`, `novelty` (phone Metal scores).
  → `202 {"accepted":true,"kept":true,"frame_id":"uuid"|null}`
- `GET /api/frames?limit=50&before=<iso>&since=<iso>&q=<text>` (**admin**) → `{"items":[Frame],"next_before":"<iso>"|null}`
  newest first; `q` searches OCR text.
- `GET /api/frames/{id}` (**admin**) → `Frame`
- `GET /api/frames/{id}/image` (**admin**) → `image/jpeg`

```json
// Frame
{
  "id": "uuid", "session_id": "s-…", "captured_at": "...", "expires_at": "...",
  "image_url": "/api/frames/<id>/image",
  "ocr_text": "PHARMACIE\nOuvert 8h-20h", "ocr_confidence": 0.93,
  "ocr_lines": [{"text": "PHARMACIE", "confidence": 0.97, "box": [0.1, 0.2, 0.5, 0.3]}],
  "objects": [{"label": "door", "confidence": 0.88, "box": [0.3, 0.1, 0.6, 0.95]}],
  "sharpness": 210.5, "brightness": 0.52, "novelty": 0.31,
  "enhanced": false, "faces_blurred": 0,
  "ready": true                  // OCR + objects + embedding all done
}
```

## Asking a question

`POST /api/ask` (**admin|device**)

```json
{"question": "What did that sign say?", "language": "en", "session_id": "s-…", "audio": true}
```

- `question`: 1–500 characters. `language`: optional; the server detects it when missing.
- `audio`: `false` skips text-to-speech (dashboard test box, eval runs).

Response: `200`, `Content-Type: application/x-ndjson`, one JSON object per line, streamed:

```json
{"type":"meta","question_id":"uuid","language":"en","intent":"read","window":{"from":"...","to":"..."},
 "confidence":0.71,"said_not_sure":false,"frame_ids":["..."],"model":"claude-sonnet-5-5","tts":true}
{"type":"text","text":"The sign says \"Pharmacie, open 8 to 20\"."}
{"type":"audio","seq":0,"format":"pcm_s16le_22050_mono","data":"<base64>"}
{"type":"audio","seq":1,"format":"pcm_s16le_22050_mono","data":"<base64>"}
{"type":"done","answer":"The sign says ...","latency_ms":{"parse":3,"embed":41,"search":58,"images":12,"llm_first_token":820,"first_sentence":1010,"tts_first_audio":230,"first_audio":1240,"llm_total":1400,"total":1900},"safety_hits":0}
```

`latency_ms` keys (milliseconds; keys are absent when the step did not run):

| key | meaning |
|---|---|
| `parse` | language + intent + time words (incl. a Claude Haiku call when the rules need help) |
| `embed` | SigLIP 2 text embedding of the question (part of `search`) |
| `search` | the whole hybrid search (PostgreSQL + Qdrant + ranking) |
| `images` | loading + resizing the chosen frames for Claude |
| `llm_first_token` | Claude call start -> first token |
| `llm_total` | Claude call start -> end |
| `tts_first_audio` | first sentence sent to ElevenLabs -> first audio chunk |
| `first_sentence` | **request received** -> first filtered sentence ready |
| `first_audio` | **request received** -> first audio chunk sent (the server half of "end of question -> first audio") |
| `total` | request received -> `done` |

- `text` events are whole sentences that already passed the "safe" filter. The phone may show them.
- `audio` events: raw 16-bit little-endian mono PCM at 22 050 Hz, base64. Play in `seq` order.
- When `meta.tts` is `false` (no ElevenLabs key, lite mode) the phone speaks the
  `text` events itself with AVSpeechSynthesizer, applying the same safe filter.
- `{"type":"tts_unavailable","from_text_index":1}`: ElevenLabs failed in the middle of an answer.
  The phone speaks the `text` events from that index on (0-based, counting text events) with
  AVSpeechSynthesizer, after any audio it already received has finished playing.
- Low confidence: `said_not_sure: true`, `model: null`, one `text` event with the "not sure" phrase.
- Errors: `{"type":"error","code":"llm_unavailable","text":"<spoken apology in the user's language>"}`,
  then audio for it when possible, then `done`.

`POST /api/questions/{id}/client-timing` (**device**)
`{"speech_end_to_first_audio_ms": 1830, "request_to_first_audio_ms": 1610, "stt_ms": 220}` → `204`

`GET /api/questions?limit=50&before=<iso>` (**admin**) → `{"items":[Question],"next_before":...}`

```json
// Question
{
  "id": "uuid", "asked_at": "...", "language": "fr", "question": "...", "answer": "...",
  "intent": "read",                // "describe" | "read" | "find"
  "frame_ids": ["..."],
  "frames": [{"id": "...", "captured_at": "...", "image_url": "/api/frames/<id>/image"}],  // only frames not yet deleted
  "confidence": 0.71, "said_not_sure": false, "model_used": "claude-sonnet-5-5",
  "latency_ms": {"parse": 3, "embed": 41, "search": 58, "images": 12, "llm_first_token": 820, "llm_total": 1400,
                 "first_sentence": 1010, "tts_first_audio": 230, "first_audio": 1240, "total": 1900},
  "client_timing": {"speech_end_to_first_audio_ms": 1830} ,
  "safety_hits": 0, "error": null
}
```

## Speech-to-text fallback

`POST /api/stt` (**device**) — only when on-device recognition is not available for the language.
`multipart/form-data`: `audio` (m4a or wav, ≤ 5 MB), `language` → `{"text":"...","language":"ar"}`.
`503` when the server has no ElevenLabs key.

## Door alerts

- `POST /api/alerts` (**device**) `{"kind":"door","confidence":0.82,"box":[0.3,0.1,0.6,0.95],"at":"..."}` → `202 {"id":"uuid"}`
- `GET /api/alerts?limit=50` (**admin**) → `{"items":[{"id","kind","confidence","box","at"}]}`

## Live status

`GET /api/status` (**admin**) →

```json
{
  "mode": "full",
  "phone": {"connected": true, "identity": "phone-…", "last_frame_at": "...", "stats": { /* last stats packet */ }},
  "pipeline": {"received_fps": 9.8, "kept_fps": 0.9, "kept_last_minute": 52,
               "lag": {"ocr": 0, "objects": 1, "embed": 0}},
  "storage": {"frames": 412, "oldest_at": "...", "newest_at": "..."},
  "retention_seconds": 600,
  "last_cleanup": {"at": "...", "deleted": 9},
  "workers": {"ingest": "...", "worker-ocr": "...", "worker-objects": "...", "worker-embed": "...", "cleanup": "..."}   // last heartbeat times (null = never seen)
}
```

## WebSocket (dashboard)

`GET /api/ws` (**admin** cookie). Server → client messages:

| `type` | payload |
|---|---|
| `hello` | `{"mode","retention_seconds"}` |
| `status` | same body as `GET /api/status`, every 2 s |
| `frame.kept` | `{"frame": {"id","captured_at","image_url"}}` |
| `frame.ready` | `{"frame": Frame}` |
| `frames.deleted` | `{"ids": [...], "count": 9}` |
| `alert` | `{"alert": {"id","kind","confidence","box","at"}}` |
| `question` | `{"question": Question}` |

Client → server: `{"type":"ping"}` → `{"type":"pong"}`.

## Participant feedback

- `POST /api/feedback` (public, 10/hour/IP)
```json
{"consent": true, "language": "en", "alias": "P07",
 "ratings": {"usefulness": 4, "speed": 3, "clarity": 5, "trust": 4},
 "would_use_again": true, "comments": "..."}
```
  `consent` must be `true` or the server answers `422` and stores nothing. Ratings are 1–5, comments ≤ 2000 chars.
- `GET /api/feedback` (**admin**) → `{"items":[...], "summary":{"count":12,"avg":{"usefulness":4.1,...}}}`

## Kafka topics (Redpanda)

| Topic | Producer | Message |
|---|---|---|
| `frames.kept` | ingest | `{"frame_id","session_id","captured_at","image_key","width","height"}` |
| `frames.ready` | last worker to finish a frame | `{"frame_id"}` |
| `frames.deleted` | cleanup job | `{"ids":[...]}` |
| `alerts` | API (`POST /api/alerts`) | `{"id","kind","confidence","box","at","device_id"}` |
| `qa` | API (after each answer) | `{"question_id"}` |

Images never travel through Kafka; workers read them from MinIO by `image_key`.
