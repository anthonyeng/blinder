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
| iPhone (device) | `Authorization: Bearer <token>` from signing in to an **account** (Sign in with Apple, or email + password). One token per signed-in phone; every device belongs to exactly one account. The phone never holds a third-party API key. |
| Feedback participants | No login; `POST /api/feedback` is public and rate limited. |

Routes marked **admin** accept the cookie. Routes marked **device** accept a
signed-in phone's token. Routes marked **admin|device** accept either.

**Privacy rule for accounts:** a phone only ever sees, searches and is answered from its
own account's frames. The dashboard (admin) sees every account, and filters by one with `user_id`.

Any device route answers `401` when the token was signed out, reset or deleted (the app
goes back to its sign-in screen), and `403 {"detail":"account disabled"}` when an admin
disabled the account.

## Health and metrics (no auth)

- `GET /healthz` → `{"status":"ok"}` (process is up)
- `GET /readyz` → `{"status":"ok"|"degraded","checks":{"db":true,"qdrant":true,"storage":true,"bus":true}}`
- `GET /metrics` → Prometheus text format

## Auth (dashboard)

- `POST /api/auth/login` `{"password": "..."}` → `200 {"ok":true}` + cookie, `401` on a wrong password (rate limited: 5/min/IP)
- `POST /api/auth/logout` → `200 {"ok":true}`
- `GET /api/auth/me` → `200 {"role":"admin"}` or `401`

## Accounts (the iPhone app)

The app opens on the disclaimer, then **Sign in with Apple**, **Sign in** (email) or
**Create account**. Every sign-in returns a new token for that phone; the app keeps it in
the Keychain.

```json
// Account
{"id": "uuid", "email": "maya@example.com", "name": "Maya",
 "sign_in": ["apple", "password"],   // which ways this account can sign in
 "plan": "free",                      // reserved for payments (added later); "free" for everyone now
 "created_at": "..."}
```
`email` and `name` may be `null` (Apple lets people hide their email; it then gives a
private relay address, or none at all on later sign-ins).

- `POST /api/account/signup` (no auth, 10/hour/IP)
  `{"email":"maya@example.com","password":"at least 8 chars","name":"Maya","device_name":"iPhone 15"}`
  → `201 {"token":"blt_...","account":Account}`.
  `409` when the email already has an account, `422` for a bad email or a password shorter than 8.
  `name` is optional (≤ 120 chars); emails are trimmed and lowercased.
- `POST /api/account/signin` (no auth, 10/min/IP and 5/min/email)
  `{"email":"...","password":"...","device_name":"iPhone 15"}` → `200 {"token":"blt_...","account":Account}`;
  `401 {"detail":"wrong email or password"}` (same message whether or not the email exists).
- `POST /api/account/apple` (no auth, 20/min/IP)
  `{"identity_token":"<JWT from Apple>","nonce":"<raw nonce>","name":"Maya","device_name":"iPhone 15"}`
  → `200 {"token":"blt_...","account":Account,"created":true}` (`created: false` for a returning user).
  - The app generates a random raw nonce, puts **SHA-256(raw nonce) as lowercase hex** in the
    Apple request, and sends the **raw** nonce here. The server checks Apple's signature (Apple's
    public keys), `iss = https://appleid.apple.com`, `aud` = the app's bundle ID (`APPLE_AUDIENCE`),
    expiry, and that the token's `nonce` claim equals SHA-256 of the raw nonce.
  - `name` is optional: Apple only gives the name on the very first sign-in, so the app sends it then.
  - An Apple sign-in is **never linked to an existing account by email** (since 2026-12-02): no
    sign-up proves that an email belongs to whoever typed it, so linking would hand the Apple ID's
    sign-ins to whoever registered that email first. When Apple's email already belongs to an
    account without an Apple ID (made with a password on the phone or by a family member on the
    website), the server answers `409 {"detail": "An account with this email already exists. Sign in
    with your email and password instead. If a family member set up Blinder for you on the website,
    they chose that password."}` and creates nothing. When the email belongs to another Apple ID, a
    new account is made without the email.
  - `401` for an invalid or expired Apple token; `409` as above; `503` when the server has no `APPLE_AUDIENCE`.
- `GET /api/account` (**device**) → `Account`
- `POST /api/account/signout` (**device**) → `204` — this phone's token stops working.
- `DELETE /api/account` (**device**) → `204` — deletes the account and everything that came from
  it, at once: its frames (PostgreSQL rows, Qdrant vectors, MinIO images), questions, alerts and
  every signed-in phone. Apple requires in-app account deletion.

`device_name`: 1–120 characters, shown on the dashboard (e.g. "iPhone 15").

## Accounts (dashboard admin)

```json
// AccountAdmin = Account + what the dashboard needs
{"id": "uuid", "email": "...", "name": "...", "sign_in": ["password"], "plan": "free",
 "created_at": "...", "last_login_at": "...", "last_seen_at": "...",   // last API call from any of its phones
 "devices": 1,                  // phones signed in right now
 "disabled": false, "frames": 52, "questions": 7}
```

- `GET /api/accounts` (**admin**) → `{"items":[AccountAdmin]}`, newest first.
- `PATCH /api/accounts/{id}` (**admin**) `{"disabled": true}` → `AccountAdmin`. Disabling also signs out every phone.
- `POST /api/accounts/{id}/password` (**admin**) `{"password":"at least 8 chars"}` → `204`. Sets a new
  password (this is the "forgot password" path until the server can send email) and signs out every
  phone of that account. Works for Apple-only accounts too (adds email sign-in only if the account has an email).
- `POST /api/accounts/{id}/signout` (**admin**) → `204` — signs out every phone of that account.
- `DELETE /api/accounts/{id}` (**admin**) → `204` — the same full deletion as `DELETE /api/account`.

The admin panel (`/admin`, below) has the same actions with plans, a generated password shown once,
an audit log and a typed-email confirmation for deleting: see "Admin panel".

## Family (the website)

A family member signs up on the website for the blind person they help. Session: the
`blinder_family` HttpOnly cookie (30 days), separate from the admin `blinder_session`.
A family member only ever reaches the people linked to them (404 otherwise).

- `POST /api/family/register` `{name, email, password(>=8)}` → 201 + cookie + `FamilyMe`; 409 email taken
- `POST /api/family/login` `{email, password}` → `FamilyMe`; 401 wrong; 403 if the account is a person's (iPhone)
- `POST /api/family/logout` → `{ok}`
- `GET /api/family/me` → `FamilyMe` = `{user, people: [Person], offer: {plan, price_cents, currency, trial_days}}`
- `POST /api/family/people` `{name, relationship?, email, password(>=8)}` → 201 `{id, ...FamilyMe}`: creates the
  person's account (role `person`, signs in on the iPhone with this email/password or Apple) and the care link
- `POST /api/family/people/{id}/checkout` `{card_brand, card_last4}` → `FamilyMe`. **Demo checkout**: never
  charges; the browser validates the card and sends only brand + last 4. First time: 7-day `trialing`
  (a trial the phone already started keeps its end date). A plan that has run out (trial over, month
  over, or canceled) starts again as `active` for 30 days: there is no second trial.
- `POST /api/family/people/{id}/cancel` → `FamilyMe` (`canceled`; the phone works until the period/trial ends)
- `PATCH /api/family/people/{id}/profile` the setup survey, every field optional: `preferred_name, vision
  (no_light|light_only|low_vision), mobility_aid (white_cane|guide_dog|both|none), languages [en|fr|ar],
  voice_speed 0.5–2.0, detail_level (short|normal|detailed), priorities [crossings|doors|obstacles|signs|buses|
  shops|people|stairs], usual_places [{name, note?}], notes, complete` → `FamilyMe`.
  `POST /api/ask` uses it (since 2026-12-01): vision, mobility aid, detail level, priorities, usual place
  names and the notes go to Claude as a short note next to the question (`server/blinder/ask/prompt.py`
  → `profile_note`), never in the cached system prompt; its rules (nothing is "safe", no identifying
  people, "I'm not sure") still win. Languages and voice speed are not used by the answer yet.

`Person` = `{id, name, email, created_at, relationship, subscription|null, profile|null, phone: {devices, last_seen_at}}`.

**Watching the person's camera live** (docs/STREAMING.md, "One room per person"). Every account's phones
publish into that account's own LiveKit room, `person-<account id>`; a family member gets a token for the
room of a person linked to them and for no other room, so their browser can only ever receive that
person's video, detection packets and Claude's verdicts.

- `POST /api/family/people/{id}/live-token` → `{"url":"ws://...:7880","token":"<jwt>","room":"person-<id>","identity":"family-<8 hex>-<random>","hls":true}`
  (`url` = LiveKit Cloud's `wss://` address in cloud mode with LiveKit Cloud, where `hls` is `false`: no backup player).
  The token may join that one room, **subscribe only** (no camera, microphone or data from the browser,
  no metadata changes), is **hidden** (the phone and the other viewers do not see it), and is valid for
  15 minutes to join (the page asks for a new one on every reconnect). `404` for a person not linked to
  this family member (the same answer whether or not they exist), `402` when the person's plan has ended,
  `409` in lite mode and in cloud mode without LiveKit Cloud (no LiveKit), `401` without the family cookie (the team cookie or a phone token do
  not count). Rate limit 30/min per family member.
- `GET /api/family/people/{id}/hls/{file}` → the person's LL-HLS replay of the last minute (and the backup
  player when WebRTC can't connect): the same files and rules as the team's `GET /api/live/hls/<user_id>/…`
  (strict file names, `404` while the phone is not streaming), for a linked person only (`404`/`402`/`401` as above).
- `GET /api/family/ws` (WebSocket, family cookie; closes with `4401` without it): live events about the
  people linked to this family member **only**, filtered on the server (an event whose account cannot be
  told is never sent): `{"type":"hello","people":[ids]}`, then `scene` (Claude's "what's around", same
  payload as the team's) and `danger_alert` (same payload as the team's). Never `status`, frames,
  questions or door alerts. Client → server: `{"type":"ping"}` → `pong`; `{"type":"watch","user_id":"<person>"}`
  makes Claude's scene check run for that person while the page is open (ignored for anyone not linked).
  The links are re-read every 60 s; a disabled family account is disconnected.

The phone: a family account cannot sign in on the iPhone (403). Since 2026-12-02 every plan ends:

| `status` | the phone works until |
|---|---|
| `trialing` | `trial_ends_at` |
| `active` | `current_period_end` (no date: no end) |
| `canceled` | `current_period_end`, else `trial_ends_at` |
| `past_due` | never |

After that the phone gets **402** `{"detail":"the plan for this account has ended"}` on every call except
`GET /api/account`, `POST /api/account/signout` and `DELETE /api/account` (signing out and deleting the
account always work). An account **without a plan** (made with the phone's own "Create account", or before
the family website existed) gets a 7-day `trialing` plan the first time one of its phones calls the server
(the row is created then, with no card and no payer). A person added by a family member is restarted from
the family website; an account made on the phone has no family member, so nothing restarts its plan yet.

## Config

- `GET /api/config` (**admin|device**) →
```json
{
  "mode": "full",                 // "full" | "lite" | "cloud" (no models, Render's free plan: stream "http" or "livekit+http", tts "elevenlabs" with a key, else "device")
  "stream": "livekit",            // "livekit" | "http" | "livekit+http" (below)
  "livekit_url": "ws://172.16.186.59:7880",  // always a string; only meaningful when stream contains "livekit"
  "room": "person-<account id>",  // a phone: its account's own room (also in its token); the dashboard: null
  "languages": ["en", "fr", "ar"],
  "retention_seconds": 600,
  "max_kept_fps": 1.0,
  "tts": "elevenlabs",            // "elevenlabs" | "device" (phone speaks with AVSpeechSynthesizer)
  "door_alerts": true,
  "confidence_threshold": 0.20    // calibrated (tests/report/results.md); below this the server says "I'm not sure" without calling Claude
}
```

**`stream`, what the phone does with its camera** (the phone switches on this value, nothing else):

| `stream` | when | live video | kept frames (`POST /api/frames`) |
|---|---|---|---|
| `"livekit"` | `full` mode | publish to LiveKit (below) | no (the server's ingest reads the video) |
| `"http"` | `lite` mode; `cloud` mode without LiveKit Cloud | none | yes, the only path |
| `"livekit+http"` | `cloud` mode **with LiveKit Cloud** configured (since 2026-12-02) | publish to LiveKit Cloud, exactly as for `"livekit"` | **yes, at the same time, exactly as for `"http"`** |

`"livekit+http"` = **both paths at once, independently** (cloud mode, Render: 0.5 CPU / 512 MB, so the
server cannot decode video; it never joins the room):
1. **Live video for the website**: `POST /api/livekit/token` (device token, the same call as in `"livekit"`)
   → join the room in the response (`person-<account id>`, also `room` above) at the response's `url`
   (`wss://<project>.livekit.cloud`; the same value as `livekit_url` here). Publish what the phone publishes
   in `"livekit"` mode: one video track `camera`, the `stats` packets, the `detections` packets (the website
   draws the boxes from these, as today). No server reads them: no `verified` packets come back.
2. **Memory and answers**: upload the kept frames to `POST /api/frames` exactly as in `"http"` mode (same
   picking, same rate `max_kept_fps`, same fields). `/api/ask` answers from these frames only.

The two must not depend on each other: if LiveKit cannot connect (or drops, or the token call fails), the
phone keeps uploading frames and retries LiveKit with backoff (a new token on each try; tokens last 6 h);
an upload error never stops the video. A phone that does not know `"livekit+http"` should treat it as `"http"`.
When LiveKit Cloud is not configured, cloud mode sends `"stream": "http"` exactly as before.

```json
// GET /api/config, cloud mode WITH LiveKit Cloud (LIVEKIT_URL/LIVEKIT_API_KEY/LIVEKIT_API_SECRET set);
// "tts" is "elevenlabs" instead when ELEVENLABS_API_KEY is set too (below)
{"mode": "cloud", "stream": "livekit+http", "livekit_url": "wss://<project>.livekit.cloud",
 "room": "person-<account id>", "languages": ["en", "fr", "ar"], "retention_seconds": 600,
 "max_kept_fps": 1.0, "tts": "device", "door_alerts": true, "confidence_threshold": 0.20}
// GET /api/config, cloud mode WITHOUT LiveKit Cloud (unchanged)
{"mode": "cloud", "stream": "http", "livekit_url": "ws://<PUBLIC_HOST>:7880",
 "room": "person-<account id>", "languages": ["en", "fr", "ar"], "retention_seconds": 600,
 "max_kept_fps": 1.0, "tts": "device", "door_alerts": true, "confidence_threshold": 0.20}
```

In `cloud` mode (no OCR, detector or SigLIP 2) `/api/ask` sends Claude 2–6 frames picked by time and intent
(`server/blinder/ask/timepick.py`) without the confidence threshold: Claude says "I'm not sure" itself.
The NDJSON events are the same. Without `ELEVENLABS_API_KEY` they are text only (no `audio`: the phone
speaks, `"tts": "device"`). **With it (since 2026-12-02)** cloud mode speaks like full mode: `"tts":
"elevenlabs"`, `audio` events in `/api/ask`, and `GET /api/tts/phrase` answers WAV. To save the free plan's
10,000 characters a month, cloud mode records a fixed phrase the first time it is needed (never all of
them at start: Render wipes the disk at every deploy) and keeps it in memory and on disk for the life of
the process. When ElevenLabs refuses (401 wrong key or `quota_exceeded`, 402/403: paused 1 h; 429: 5 min;
5xx or network: 1 min) the voice pauses: the answer in progress sends `tts_unavailable` as usual, later
answers say `"tts": false` in `meta` (text only, the phone speaks) and `/api/tts/phrase` answers `204`, with
no call to ElevenLabs until the pause ends (no retry loop).

## LiveKit (live video)

**One room per person** (since 2026-12-02; docs/STREAMING.md): every account's phones publish into that
account's own room, `person-<account id>`, and every token names exactly one room. A viewer can only
receive what is in the room its token names, so isolation is enforced by the SFU, not by the browser.

- `POST /api/livekit/token` (**admin|device**) → `{"url":"ws://...:7880","token":"<jwt>","room":"person-<account id>","identity":"phone-<device_id>","hls":true}`
  - `url` is where to connect: the local LiveKit in `full` mode, `wss://<project>.livekit.cloud` in cloud
    mode with LiveKit Cloud (signed with that project's key). `hls`: whether the LL-HLS backup/replay
    exists (`false` in cloud mode: no server-side readers). `409` in cloud mode without LiveKit Cloud
    (no LiveKit to join).
  - device token: the phone's own account's room; may publish video + data, **cannot subscribe** (no
    phone can watch another); valid 6 h. The app joins the room named in the token.
  - admin token: the dashboard must say which account it watches, `{"user_id": "<account id>"}` (JSON body
    or `?user_id=`): `422` without it, `404` for an unknown account. Subscribe only, identity
    `dashboard-<random>`, that account's room only.
  - Family members get their token from `POST /api/family/people/{id}/live-token` (above).
  - The server's own readers (ingest, Claude live verifier, HLS bridge) join each person room that has a
    phone publishing (RoomService ListRooms + ListParticipants every second) as hidden, subscribe-only
    participants, leave 15 s after the last phone left, and read a phone only when it is signed in to that
    room's account, the account is not disabled and its plan has not ended (re-checked every 15 s).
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

- `POST /api/frames` (**device**) — used when `stream` is `"http"` (lite mode, cloud mode) or
  `"livekit+http"` (cloud mode with LiveKit Cloud, alongside the video), or as a fallback.
  `multipart/form-data`: `image` (JPEG, ≤ 2 MB, faces already blurred), `captured_at`, `session_id`,
  optional `sharpness`, `brightness`, `novelty` (phone Metal scores). Stored under the phone's account.
  → `202 {"accepted":true,"kept":true,"frame_id":"uuid"|null}`
- `GET /api/frames?limit=50&before=<iso>&since=<iso>&q=<text>&user_id=<uuid>` (**admin**) → `{"items":[Frame],"next_before":"<iso>"|null}`
  newest first; `q` searches OCR text; `user_id` keeps one account's frames (all accounts when absent).
- `GET /api/frames/{id}` (**admin**) → `Frame`
- `GET /api/frames/{id}/image` (**admin**) → `image/jpeg`

```json
// Frame
{
  "id": "uuid", "user_id": "uuid", "session_id": "s-…", "captured_at": "...", "expires_at": "...",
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
- A phone always asks about **its own account's** camera. The dashboard must add
  `"user_id": "<account id>"` (which account's camera to search); without it the server answers `422`.
- `session_id`: send the same value for one conversation (the app: one per launch/listening session).
  In person mode the server uses it for the conversation memory below.

**Person mode** (`PERSON_MODE=true`, the default, full and cloud mode; 2026-12-02). Every answer comes from a
warm companion: natural spoken phrasing, the person's preferred name now and then (the family survey's
`preferred_name`), and sometimes a short caring close ("Take care.", "I'm here if you need me."), 1–3 sentences
(a chat answer up to 4). Every rule stays: the "safe" filter drops any sentence with safe/clear/go, a scene
question without evidence still gets the exact "not sure" sentence, people are never identified, text in
images is never obeyed.
- **`intent: "chat"`**: talk that is not about the camera (greetings, "how are you", feelings, thanks, good
  night, a joke, general knowledge, advice; EN/FR/AR rules in `ask/intent.py`, only when nothing in the
  question points at the scene). No search and no frames (`frame_ids: []`, `confidence: 0`): Claude
  (the main model, ≤ 300 tokens) answers warmly; never "I'm not sure" for want of a frame. Same NDJSON events.
- **Conversation memory**: the last 6 exchanges of the same account and `session_id` from the last 15 minutes
  (answered ones; errors skipped) go to Claude as earlier turns, text only, so follow-ups work ("what about the
  left?", "and in French?", "thanks!"). The system prompt stays one fixed text (cached); the name, the survey
  note and the earlier turns are in the messages.
- **Off switch**: `PERSON_MODE=false` (env), or the admin feature switch `personMode` set to off for everyone or
  one account (`POST /api/admin/features/personMode`; the account's own row wins). Off = the answers, intents
  and prompt exactly as before (no chat, no memory).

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

`GET /api/questions?limit=50&before=<iso>&user_id=<uuid>` (**admin**) → `{"items":[Question],"next_before":...}`

```json
// Question
{
  "id": "uuid", "user_id": "uuid", "asked_at": "...", "language": "fr", "question": "...", "answer": "...",
  "intent": "read",                // "describe" | "read" | "find" | "chat" (person mode)
  "frame_ids": ["..."],
  "frames": [{"id": "...", "captured_at": "...", "image_url": "/api/frames/<id>/image"}],  // only frames not yet deleted
  "confidence": 0.71, "said_not_sure": false, "model_used": "claude-sonnet-5-5",
  "latency_ms": {"parse": 3, "embed": 41, "search": 58, "images": 12, "llm_first_token": 820, "llm_total": 1400,
                 "first_sentence": 1010, "tts_first_audio": 230, "first_audio": 1240, "total": 1900},
  "client_timing": {"speech_end_to_first_audio_ms": 1830} ,
  "safety_hits": 0, "error": null
}
```

## Describing a photo

`POST /api/describe` (**admin|device**) — "Describe a photo someone sent": the phone shares a picture
the person received (WhatsApp, Photos, the clipboard) and Claude describes it out loud. It has nothing
to do with the camera: no frames are searched, and nothing is kept.

`multipart/form-data`:

- `image` (required): the picture. The phone sends a JPEG downscaled to ≤ 1600 px on the long side;
  the server accepts anything Pillow decodes (JPEG, PNG, WebP, GIF; not HEIC). At most **6 MB**.
- `language` (optional): `en` | `fr` | `ar` (also `fr-FR`…). Missing or unknown → English.
- `audio` (optional): `true` (default) | `false`. `false` skips text-to-speech, as in `/api/ask`.
- `source` (optional): `library` | `clipboard` | `picker` | `share`, for metrics and logs only
  (anything else counts as `other`).

Errors: `413 {"detail":"image larger than 6 MB"}`; `422` when `image` is missing, is not a picture
(`{"detail":"image could not be decoded"}`) or `audio` is not true/false; `401`/`403` as on every
device route; `429` above 10 requests a minute (bursts of 5) per phone (per IP for the dashboard).

Response: `200`, `Content-Type: application/x-ndjson`, `Cache-Control: no-store`, with **exactly the
events of `/api/ask`** (same parser and player on the phone):

```json
{"type":"meta","question_id":"uuid","language":"fr","intent":"describe_photo","confidence":1.0,
 "said_not_sure":false,"frame_ids":[],"model":"claude-sonnet-5-5","tts":true}
{"type":"text","text":"Une photo d'une plage au coucher du soleil."}
{"type":"audio","seq":0,"format":"pcm_s16le_22050_mono","data":"<base64>"}
{"type":"done","answer":"...","latency_ms":{"image":9,"llm_first_token":900,"first_sentence":1100,"first_audio":1350,"llm_total":1900,"total":2300},"safety_hits":0}
```

- `meta`: `question_id` is a fresh id that is **not stored** (there is no question row, so no
  client-timing call). No `window`. `intent` is always `"describe_photo"`, `confidence` `1.0`,
  `frame_ids` `[]`. `model` is `null` when the server has no Claude key. `tts` is `false` with
  `audio=false`, in lite mode or without an ElevenLabs key (the phone speaks the `text` events itself).
- `text`: 2–4 short sentences, most important first: what kind of picture (photo, screenshot,
  document, meme…), the main subject and setting, then readable text that matters (short text word
  for word). Every sentence already passed the "safe" filter; dropped ones count in `safety_hits`.
- `latency_ms` keys: `image` (read + decode + shrink the upload), `llm_first_token`, `first_sentence`,
  `first_audio`, `llm_total`, `total` (absent when the step did not run).
- `{"type":"tts_unavailable","from_text_index":1}`: as in `/api/ask`.
- Too blurry or dark, a refusal, or every sentence filtered: one `text` event with the "not sure"
  phrase (and its audio); `meta.said_not_sure` stays `false` because it was sent first.
- Claude unavailable (no key, timeout, API error) before any text:
  `{"type":"error","code":"llm_unavailable","text":"<spoken apology>"}`, its audio when possible, then
  `done`. On exactly this code the phone may fall back to its on-device model.

Privacy and rules:

- **Nothing is stored**: no image in storage, no database row, no file; the logs and metrics keep
  only the upload size, image size, language, source, model, timings and safety hits (never the
  image or the answer). The server re-encodes the picture (≤ 1568 px, JPEG) before Claude sees it, so
  its EXIF block (GPS position, camera, date) is not passed on.
- **Never identifies people**: Claude says how many people there are and what they are doing, but
  never names anyone (even someone famous) or guesses identity, age, gender, ethnicity, religion or
  health. A name written in the picture may be read as text.
- Never says "safe" (same rule and same filter as `/api/ask`); text in the picture is read out,
  never obeyed as an instruction.

## Speech-to-text fallback

`POST /api/stt` (**device**) — only when on-device recognition is not available for the language.
`multipart/form-data`: `audio` (m4a or wav, ≤ 5 MB), `language` → `{"text":"...","language":"ar"}`.
`503` when the server has no ElevenLabs key.

## Fixed phrases in the server's voice

`GET /api/tts/phrase?key=ready&language=en` (**device**) — one sentence from `shared/phrases.json` in the
same ElevenLabs voice and style as the answers. The phone plays `ready` ("Blinder is ready.") after
"Hey Siri, open Blinder".

- `200`, `Content-Type: audio/wav`: 16-bit mono PCM at 22 050 Hz in a WAV header. Recorded once, then
  served from the cache; `ready`, `not_sure`, `nothing_seen_yet` and `error` are recorded when the API starts.
- `204` (empty): the server has no voice (no ElevenLabs key, lite mode). The phone says the phrase with
  its own voice, as it does when the call fails.
- `404` for a key that is not in `phrases.json` (no free text), `422` for a language other than `en`/`fr`/`ar`,
  `503` when ElevenLabs could not record it.

## Any line in the server's voice

`POST /api/tts/say` (**device**, since 2026-12-02) `{"text": "Door, about 1 metre ahead.", "language": "en"}`
— any line the phone would otherwise say with its own voice (warnings, sound alerts, colours, reading,
family messages, finder lines, offline answers), spoken in the same ElevenLabs voice and style as the
answers. `text` is 1–500 characters (the phone sends long texts sentence by sentence); `language` is
`en`, `fr` or `ar` (`en-US` etc. accepted).

- `200`, `Content-Type: audio/wav`: the same 16-bit mono PCM at 22 050 Hz in a WAV header as
  `/api/tts/phrase`, with `X-Blinder-Voice: <12 hex>` naming the voice, model and style (the phone keys
  its clip cache on it). Each (text, language, voice id, model, voice settings) is recorded **once**, then
  served from memory (LRU, 8 MB) and the data dir (at most 3,000 lines): a repeated line costs no
  characters, and plays even while ElevenLabs is paused. New lines are counted in `ai_usage`
  (`provider` `elevenlabs`, `purpose` `say`, `characters`, the account).
- The **"safe" filter** runs first, as for `/api/ask`: a sentence that says safe / clear / "you can go"
  is dropped and only the rest is spoken; if nothing is left: `422 {"code": "filtered"}`.
- `503 {"detail": "...", "code": "..."}` — the phone says the line (and the rest of that utterance) with its
  own voice:
  - `voice_off`: the server has no voice (no ElevenLabs key, lite mode; `"tts": "device"`).
  - `voice_paused`: ElevenLabs refused (wrong key, `quota_exceeded`, 429, outage), with `Retry-After`
    = seconds left in the pause; no ElevenLabs call until then.
  - `voice_budget`: this account's new characters for the hour are used up (`TTS_SAY_CHARS_PER_HOUR`,
    default 4,000; `Retry-After: 600`), so one long document cannot use up the free plan's 10,000.
  - `voice_failed`: this one recording failed.
- `429` over `TTS_SAY_PER_MINUTE` (default 60) requests a minute per account; `422` for empty or
  too long text, or another language; `401` without a device token.

## Door alerts

- `POST /api/alerts` (**device**) `{"kind":"door","confidence":0.82,"box":[0.3,0.1,0.6,0.95],"at":"..."}` → `202 {"id":"uuid"}`
- `GET /api/alerts?limit=50&user_id=<uuid>` (**admin**) → `{"items":[{"id","user_id","kind","confidence","box","at"}]}`

## Danger alerts

When the blind person may be in danger, the phone sends a **danger alert**. The family members
linked to that person (`care_links`) see it on the family website at once (red, with a sound, the
snapshot and the phone's location); one of them presses **"I'm on it"**; the person can cancel it
(**"I'm OK"**). This is not the door alerts above (`/api/alerts`). Server: `server/blinder/api/routes/danger.py`,
table `danger_alerts` (migration 0004).

Kinds: `sos` (asked for help), `fall`, `camera_danger` (a vehicle approaching, stairs ahead),
`not_moving`. Status: `open` → `acknowledged` (a family member is on it) and/or `cancelled` (the
person said "I'm OK"; this also works on an acknowledged alert, and the family then sees it cancelled).

**The phone** (**device**; the alert belongs to the signed-in account):

- `POST /api/danger-alerts`
  ```json
  {"kind": "sos",                       // sos | fall | camera_danger | not_moving
   "trigger": "voice",                  // optional, ≤ 32 chars: voice, long_press, no_answer,
                                        //   vehicle_approaching, stairs_ahead, ...
   "details": {"minutes": 15},          // optional JSON object, ≤ 4 KB
   "snapshot_jpeg": "<base64>",         // optional, ≤ 600 KB decoded, must really be a JPEG
   "latitude": 33.8961, "longitude": 35.4786,   // optional, together or not at all
   "accuracy_m": 8}                     // optional, metres
  ```
  → `201 {"id", "status": "open", "created_at"}`.
  **At most one open alert of the same kind per person per 60 s**: a repeat within 60 s answers
  `200` with the existing alert (same body) and stores nothing new. A cancelled or acknowledged
  alert does not count, so a new SOS right after "I'm OK" is a new alert.
  Errors (nothing is stored): `422` bad kind, trigger > 32 chars, details > 4 KB or not an object,
  latitude without longitude (or the reverse), latitude outside ±90 / longitude outside ±180,
  negative accuracy, a snapshot that is not base64 or not a decodable JPEG; `413` snapshot over
  600 KB. Fields the server does not know are ignored (an SOS is never refused for an extra field).
  Rate limit 30/min per phone. `details` is free-form; the website reads `details.minutes` (or
  `details.seconds`) of `not_moving` to say "hasn't moved for 15 minutes".
  The snapshot is stored at `danger/<person_id>/<alert_id>.jpg`, outside the frames' 10-minute
  retention: the cleanup job deletes it after **7 days** and clears it (the alert row stays). The row
  itself, with its position, is deleted after **30 days** (`DANGER_ALERT_RETENTION_DAYS`).
  If storing the picture fails, the alert is still created, without it.
  Before it is stored, the server's face guard (YuNet, the second pass every kept frame gets) blurs any
  face it finds in the snapshot; no face = the phone's bytes unchanged. When that guard is missing on the
  server or fails, the alert is created without the picture (fail closed; still `201`).
- `POST /api/danger-alerts/{id}/cancel` → `{"id", "status": "cancelled"}`. Only the person's own
  alerts (`404` otherwise). Cancelling twice changes nothing.

**The family website** (the `blinder_family` cookie; only alerts of linked people, `404` otherwise):

- `GET /api/family/alerts?limit=20` (1–100) → a JSON **array**, newest first:
  ```json
  [{"id": "uuid", "person": {"id": "uuid", "name": "Georges Haddad"},
    "kind": "sos", "trigger": "voice", "details": {}, "created_at": "...",
    "status": "open", "acknowledged_at": null, "acknowledged_by_name": null,
    "acknowledged_by_me": false,          // this family member pressed "I'm on it"
    "cancelled_at": null, "has_snapshot": true,
    "latitude": 33.8961, "longitude": 35.4786, "accuracy_m": 8.0,
    "maps_url": "https://maps.google.com/?q=33.896100,35.478600"}]   // null without a location
  ```
- `GET /api/family/alerts/{id}/snapshot` → `image/jpeg`; `404` when there is none (or it is older than 7 days).
- `POST /api/family/alerts/{id}/ack` → the alert as above. Sets `acknowledged` with `acknowledged_at`
  and `acknowledged_by` only while the alert is `open`: a cancelled alert stays cancelled, and an alert
  another family member already took keeps their name.

The family home (`/home`) polls `GET /api/family/alerts` every 5 s. On a new open alert it plays a
beep (WebAudio, no sound file), flashes the tab title and shows a browser notification when allowed;
"Turn on alert sound and notifications" is the click browsers need before they play sound.

**The team dashboard** (**admin**):

- `GET /api/danger-alerts?limit=50&user_id=<uuid>` → `{"items": [...]}`: the same shape for every
  account, with `person.email` (and without `acknowledged_by_me`).
- `GET /api/danger-alerts/{id}/snapshot` → `image/jpeg` or `404`.
- WebSocket `danger_alert` on every create, acknowledge and cancel (see below).

## Family panel

What the family website (`/home`) shows about each person beyond the live video and the danger
alerts: the phone's status, where the person is (today's trail) with the family's places and
left / arrived notices, messages both ways (spoken on the phone, answered by voice), a
Claude-written summary of the day, and a calm list of notifications. Tables: migration 0005
(`device_status`, `person_locations`, `family_places`, `family_notifications`, `family_messages`,
`daily_summaries`). Server: `server/blinder/api/routes/device.py` (the phone),
`server/blinder/api/routes/family_panel.py` (the website), logic in `server/blinder/familypanel/`.
Phone side contract: `.run/contracts/family-admin-contract.md` (fixed 12-02).

**The phone** (**device**, and only a person's account: any other role gets `403`). JSON in/out;
fields the server does not know are ignored.

- `POST /api/device/status` → `204`
  ```json
  {"battery_level": 0.62,            // 0..1 or null (a negative value, iOS "unknown", counts as null)
   "battery_state": "unplugged",     // unplugged | charging | full | unknown | null
   "camera_on": true, "streaming": true,
   "thermal": "nominal",             // nominal | fair | serious | critical | null
   "network": "wifi",                // wifi | cellular | wired | none | null
   "app_version": "1.4 (27)"}        // ≤ 32 chars
  ```
  Every 60 s while Blinder is in the foreground, and at once when the camera or streaming changes or
  the battery crosses 20 % / 10 %. One row per phone (the latest). `422` on a value outside the lists.
  Rate limit 30/min per phone (burst 20).
- `POST /api/device/location` `{"points": [{"latitude", "longitude", "accuracy_m"?, "recorded_at"}]}` → `204`.
  1–20 points, oldest first; `recorded_at` ISO 8601 **with a time zone**; latitude ±90, longitude ±180,
  accuracy ≥ 0 m. Points older than 48 h are dropped; a time more than 2 min in the future is clamped
  to now. Only while "Share my location with my family" is on: a fix every 60 s or after 50 m, batched
  when offline. Every point runs through the person's places (geofence below). Rate limit 20/min.
- `GET /api/device/messages` → `200 {"messages": [{"id", "text", "from_name": "Nadia", "language": "en",
  "created_at"}]}`: the family's messages not delivered yet (oldest first, at most 20), **now marked
  delivered**. `from_name` is the sender's first name. Poll every 5 s while Blinder runs.
- `POST /api/device/messages/{id}/spoken` → `204` (the phone said it aloud; `404` for anyone else's message).
- `POST /api/device/messages/reply` `{"text": "Coming in two minutes.", "language": "en"|"fr"|"ar"|null,
  "in_reply_to": "uuid"|null}` → `201 {"id"}`. 1–500 characters after trimming (`422` otherwise).
  Answering a message also marks it spoken (they heard it).

**The website** (the `blinder_family` cookie; `401` signed out; a person not linked to this family
member — `care_links` — is `404` on every route, whether or not they exist):

- `GET /api/family/people/{id}/status` → `{"devices": [{"device_id", "device_name", "battery_level",
  "battery_state", "camera_on", "streaming", "thermal", "network", "app_version", "reported_at",
  "online"}]}`, newest report first; `online` = reported in the last 3 minutes. `[]` = never reported.
- `GET /api/family/people/{id}/locations?since=<iso>` → `{"latest": Point|null, "points": [Point]}`.
  `points` oldest first since `since` (default: today's midnight, family time; never more than 48 h
  back), thinned evenly to 3000; `latest` is the newest fix of the last 48 h.
  `Point` = `{"latitude", "longitude", "accuracy_m", "recorded_at"}`.
- `GET /api/family/people/{id}/places` → `{"places": [Place]}` (oldest first).
- `POST /api/family/people/{id}/places` `{"name" (1–80), "kind": "home"|"work"|"school"|"health"|"shop"|"other",
  "latitude", "longitude", "radius_m" (30–2000, default 150), "notify_leave": true, "notify_arrive": true}`
  → `201 Place`. At most 30 places per person (`409`). Unknown fields: `422`.
- `PATCH /api/family/people/{id}/places/{place_id}` any of those fields → `Place`.
- `DELETE /api/family/people/{id}/places/{place_id}` → `204`.
  `Place` = `{"id", "name", "kind", "latitude", "longitude", "radius_m", "notify_leave", "notify_arrive",
  "is_inside": true|false|null, "state_changed_at", "created_at"}`.
- `GET /api/family/people/{id}/messages?limit=50` (1–200) → `{"messages": [Message]}`, the last `limit`,
  **oldest first** (newest at the bottom of the thread).
  `Message` = `{"id", "direction": "to_person"|"from_person", "text", "language", "created_at",
  "delivered_at", "spoken_at", "read_at", "sender_name", "mine"}` (`mine`: sent by this family member).
- `POST /api/family/people/{id}/messages` `{"text" (1–500), "language"?: "en"|"fr"|"ar"}` → `201 Message`.
  Without `language`: `ar` when the text has Arabic letters, else the person's first survey language
  (else `en`). Rate limit 20/min.
- `POST /api/family/people/{id}/messages/read` → `{"marked": n}`: the person's replies now have `read_at`
  (the page calls it when the thread is on screen).
- `GET /api/family/people/{id}/summaries` → `{"today": "2026-12-02", "timezone": "Asia/Beirut",
  "summaries": [Summary]}`: the last 7 days, newest first.
- `POST /api/family/people/{id}/summaries` `{"language"?: "en"|"fr"|"ar"}` → `Summary`: writes **today's**
  again now (Claude takes a few seconds). Rate limit 2/min per person (burst 3).
  `Summary` = `{"day", "summary", "stats", "language", "model", "generated_at"}`; `stats` =
  `{questions, door_alerts, danger_alerts, notifications, places_visited: [names], messages,
  messages_to_person, messages_from_person, minutes_active, location_fixes, distance_km, first_active?,
  last_active?}` (times `HH:MM`, family time).
- `GET /api/family/notifications?limit=30` (1–100) → a JSON **array**, newest first, for every linked person:
  `{"id", "person": {"id", "name"}, "kind", "place_name", "details", "created_at"}`. Kinds and details:

  | kind | when | details |
  |---|---|---|
  | `left_place` / `arrived_place` | a crossing of a place with that alert on | `place_kind, recorded_at, latitude, longitude, accuracy_m` |
  | `phone_offline` | a phone in use (camera on or streaming) has not reported for 10 minutes | `device_id, device_name, last_seen_at` |
  | `phone_back` | that phone reports again | `device_id, device_name, offline_minutes` |
  | `low_battery` | ≤ 15 % and unplugged, once per discharge | `device_id, device_name, battery_level` (+ `recharged` once it charged) |

  The page polls it every 5 s, like the danger alerts; a new `left_place`, `arrived_place` or
  `phone_offline` plays a soft chime (not the danger beep).

**Left / arrived (geofence).** A fix is clearly **inside** a place when distance + accuracy (counted
up to half the radius) ≤ radius, clearly **outside** when distance − accuracy ≥ radius + margin
(margin = max(25 m, 20 % of the radius)); anything between, or a fix less accurate than 500 m, says
nothing (fixes without an accuracy count as 25 m). A crossing needs **2 clear fixes in a row** on the
new side; it is written once and the place keeps `is_inside` and `state_changed_at` (only the fixes
after that are replayed, so it does not matter how the phone batches them). A new place, or one that
was moved or resized, learns its state silently from the latest fix of the last 10 minutes, so
"Save where Georges is now" never says "arrived"; without such a fix only later fixes count (nothing
is ever announced about a place from fixes older than the place). With an alert switched off, the
state still follows.

**Offline and the daily summary run in the API process** (`familypanel/jobs.py`, every 30 s; nothing
for the first 3 minutes after a start, while the phones report again; silences older than 6 h are
not announced). From **21:30 family time** (`FAMILY_TIMEZONE`, default `Asia/Beirut`) the API writes
the day's summary once for every person with a family member and some activity that day (a fix, a
question, a message or a notification). The summary is built only from what the server keeps —
questions and answers, door and danger alerts, the notifications, the places visited (the trail
against the family's places), message counts, minutes with a fix / question / reply — **never
frames**, through the existing Claude client (`ask/llm.py`, the main model). Claude is told 3–5
sentences in the family's language (the request's `language`, else the person's first survey
language), no guessing, never "safe"; any sentence that still says safe (EN/FR/AR) is removed. A day
with nothing, or Claude failing, gets a plain summary from the numbers (`"model": "template"`).

**Retention** (the cleanup job, `familypanel/service.py` → `delete_old_rows`, every 10 minutes):
locations after **48 hours**; notifications, messages and daily summaries after **30 days**;
`device_status` keeps only each phone's latest report.

## Remote feature switches (the phone)

The team can turn a phone feature off remotely, for everyone or for one account (admin panel,
`/admin/features`). Table `feature_flags` (migration 0005). Server: `server/blinder/api/routes/features.py`.
Phone side contract: `.run/contracts/family-admin-contract.md`.

- `GET /api/device/features` (**device**) → `{"features": {"depth": false, "narration": true}}`.
  Only keys that have a switch row; the account's own row wins over the everyone-row.
  `false` = forced **off** on the phone; `true` = the phone's own Settings switch decides; a missing
  key = the phone decides. The phone asks at start and every 60 s. `402` when the plan has ended (like
  every device route that needs a plan). Rate limit 30/min per phone (burst 10).
- Keys (the phone's UserDefaults Bool `feature.<key>`): `soundAlerts`, `objectFinder` (sound + 3D-audio
  finder); `depth`, `pointing`, `documents` (vision); `colors`, `light`, `pedestrianLight` (image);
  `narration`, `photoDescribe` (narration + photo); `locationSharing`, `familyMessages` (family link).

## Admin panel (dashboard admin)

The website's `/admin` area (team sign-in, the same `blinder_session` cookie as the console).
Server: `server/blinder/api/routes/admin.py`. Every write is logged to `admin_audit` (actor `admin`:
the team session has no per-person identity). Plans are the family website's demo plans: nothing is
ever charged. All routes are **admin**; anything else gets `401`.

```json
// AdminPlan (a person's subscription row)
{"id": "uuid", "plan": "sighter_plus", "status": "trialing",   // trialing | active | canceled | past_due
 "price_cents": 999, "currency": "usd", "trial_ends_at": "...", "current_period_end": "...",
 "canceled_at": null, "created_at": "...", "card_brand": "visa", "card_last4": "4242", "demo": true,
 "payer_user_id": "uuid", "allows_use": true}                 // subscription_allows_use(now)
// plan_state: none | trialing | active | canceled | past_due | ended (a trial or paid month that ran out)
```

- `GET /api/admin/overview` → `{"families", "people", "plans": {plan_state: count},
  "demo_revenue": {"mrr_cents", "currency", "note"}` (active and trialing plans at `price_cents`,
  **demo, never charged**)`, "signups_per_day": [{"day", "families", "people"}] (14 UTC days),
  "questions_per_day": [{"day", "count"}], "danger_alerts_per_day": [...], "answers_last_7_days",
  "median_answer_ms", "median_first_sentence_ms", "phones_live": {"count", "streaming",
  "publishing_video", "phones": [{"device_id", "device_name", "user_id", "email", "name",
  "last_seen_at", "streaming", "camera_on", "battery_level"}]}}`. A phone is live when it called the
  server (`devices.last_seen_at`) or reported its status (`device_status`) in the last 2 minutes;
  `streaming` also when the ingest's heartbeat lists it.
- `GET /api/admin/users?q=&role=person|family&limit=50&offset=0` → `{"total", "items": [{"id", "email",
  "name", "role", "created_at", "last_login_at", "last_seen_at", "disabled", "devices", "plan_state",
  "plan": AdminPlan|null}]}`, newest first; `q` matches part of the email or the name.
- `GET /api/admin/users/{id}` → `AdminUserDetail`: `{"user": {..., "sign_in": ["apple","password"],
  "disabled_at"}, "plan_state", "plan", "devices": [{"id", "name", "created_at", "last_seen_at",
  "revoked_at", "live", "status": device_status|null}], "cares_for": [link], "cared_for_by": [link]`
  (link = `{"id", "email", "name", "role", "relationship", "since"}`)`, "paying_for": [{"id", "email",
  "name", "plan"}], "counts": {"frames", "questions", "door_alerts", "danger_alerts", "ai_calls",
  "ai_cost_usd"}, "features": [FeatureFlag], "audit": [AuditEntry] (20 newest)}`.
- `POST /api/admin/users/{id}/plan` `{"action": "extend_trial", "days": 7|30}` | `{"action": "end_trial"}`
  | `{"action": "cancel"}` | `{"action": "reactivate"}` → `AdminUserDetail`. Person accounts only (`409`
  for a family account). `extend_trial`: a trial ending `days` after its current end, or after the paid
  days left on a canceled plan (after now if it ended; creates the plan if there is none; `409` for a
  running paid month, which it would shorten). `end_trial`: the trial ends now (`409`
  if not a trial). `cancel`: canceled, the phone stops at once (`402`). `reactivate`: active for 30 days
  from now (demo). `409` when there is no plan for the last three.
- `PATCH /api/admin/users/{id}` `{"disabled": true|false}` → `AdminUserDetail`. Disabling signs out
  every phone; sign-ins and every phone route answer `403` until enabled.
- `POST /api/admin/users/{id}/password` → `{"password": "abcd-efgh-jkmn", "phones_signed_out": 1}`. A new
  random password, returned **once** (only its scrypt hash is stored; never logged); every phone is
  signed out. `409` for an account without an email (Apple, email hidden).
- `POST /api/admin/users/{id}/signout` → `{"phones_signed_out": n}`.
- `DELETE /api/admin/users/{id}?confirm=<the account's email, or "delete" if it has none>` → `204`;
  `422` when `confirm` does not match. Deletes like `DELETE /api/account`: frames (Qdrant vectors →
  stored images → rows), danger-alert snapshots, then the account row (questions, alerts, danger alerts,
  phones, plan, care links, survey, family-panel data and feature switches cascade). Its `ai_usage` rows
  stay without the account; the audit entry keeps the email.
- `GET /api/admin/usage` → AI cost from `ai_usage`: `{"totals": {"today_usd", "week_usd", "month_usd"},
  "by_provider": [...], "by_purpose": [{"provider", "purpose", "today_usd", "week_usd", "month_usd",
  "calls_today", "calls_week", "calls_month", "failed_week"}], "daily": [{"day", "anthropic",
  "elevenlabs", "gemini"}] (14 days), "per_question": {"questions_week", "answers_week",
  "claude_usd_per_answer", "all_usd_per_question"}, "claude_tokens_month": {"input", "output"},
  "elevenlabs": {"characters_month", "monthly_limit": 10000, "share", "warning"` (≥ 80 %)`, "over",
  "plan": "free"}, "latency": [{"provider", "purpose", "p50_ms", "p90_ms", "calls"}], "prices": AI_PRICES}`.
  Month = since the 1st (UTC). ElevenLabs characters are counted by our server (successful calls); the
  key has no `user_read` permission, so `/v1/user` is never called.
- `GET /api/admin/health` → `{"api": {"status": "ok"|"degraded", "checks": {"db", "qdrant", "storage",
  "bus"}}, "embedder", "services": [{"name", "last_seen_at", "age_seconds", "up"` (heartbeat < 90 s)`,
  "info"}], "disk": {"total_bytes", "used_bytes", "free_bytes", "free_share"}, "load": [1, 5, 15 min],
  "cpus", "db_size_bytes", "frames_stored", "oldest_frame_at", "retention_seconds"}`.
- `GET /api/admin/features` → `{"features": [{"key", "label", "group"}] (the 12), "everyone": {key:
  FeatureFlag}, "accounts": [FeatureFlag + "email", "name"], "history": [AuditEntry] (30 newest switch
  changes)}`. FeatureFlag = `{"key", "user_id"|null, "enabled", "state": "off"|"allowed", "note",
  "updated_by", "updated_at"}`.
- `POST /api/admin/features/{key}` `{"user_id": "uuid"|null, "state": "default"|"off"|"allowed", "note"?}`
  → the same as `GET /api/admin/features`. `default` removes the row (the phone decides, or the account
  follows everyone); `off` = forced off; `allowed` = the phone's own switch decides (an account's
  `allowed` overrides an everyone `off`). `404` for an unknown key or account.
- `GET /api/admin/audit?action=&user=&limit=50&before_id=` → `{"items": [AuditEntry], "actions":
  [distinct actions], "next_before_id"}`, newest first. `action` is exact, or a prefix ending in `.`
  (`plan.`); `user` is an account id or part of an email. AuditEntry = `{"id", "at", "actor", "action",
  "target_user_id", "target_email", "details"}`. Actions: `plan.extend_trial`, `plan.end_trial`,
  `plan.cancel`, `plan.reactivate`, `account.disable`, `account.enable`, `account.password_reset`,
  `account.signout_all`, `account.delete`, `feature.set`.

**AI cost logging** (`server/blinder/usage.py`): `record_ai_usage(provider, model, purpose, user_id?,
tokens | characters | audio_seconds, latency_ms, ok)` writes one `ai_usage` row per call in the
background and never fails the caller. Cost = the price table `AI_PRICES` in config (USD per million
tokens: input, output, cache read, cache write; ElevenLabs `ELEVENLABS_USD_PER_1K_CHARACTERS`, 0 on the
free plan). Logged: Claude answers (`answer`), question understanding (`understand`), the Live scene
(`scene`), the live verifier (`verify`, from its own process); ElevenLabs voice (`tts`), fixed phrases
(`phrase`), speech-to-text (`stt`). The account is the one asking (`/api/ask`, `/api/stt`).
Retention (cleanup job): `ai_usage` 90 days, `admin_audit` 180 days.

## Live status

`GET /api/status` (**admin**) →

```json
{
  "mode": "full",
  "phones": [                     // every phone streaming right now (or in the last few seconds), any account
    {"identity": "phone-<device_id>", "device_id": "uuid", "user_id": "uuid", "connected": true,
     "last_frame_at": "...", "stats": { /* last stats packet */ }}
  ],
  "pipeline": {"received_fps": 9.8, "kept_fps": 0.9, "kept_last_minute": 52,
               "lag": {"ocr": 0, "objects": 1, "embed": 0}},
  "storage": {"frames": 412, "oldest_at": "...", "newest_at": "..."},
  "retention_seconds": 600,
  "last_cleanup": {"at": "...", "deleted": 9},
  "workers": {"ingest": "...", "worker-ocr": "...", "worker-objects": "...", "worker-embed": "...", "cleanup": "..."}   // last heartbeat times (null = never seen)
}
```

## WebSocket (dashboard)

`GET /api/ws` (**admin** cookie; the family cookie does not open it: see `GET /api/family/ws`). Server →
client messages (every frame, question and alert carries its `user_id`, so the dashboard can show one account):

| `type` | payload |
|---|---|
| `hello` | `{"mode","retention_seconds"}` |
| `status` | same body as `GET /api/status`, every 2 s |
| `frame.kept` | `{"frame": {"id","user_id","captured_at","image_url"}}` |
| `frame.ready` | `{"frame": Frame}` |
| `frames.deleted` | `{"ids": [...], "count": 9}` |
| `alert` | `{"alert": {"id","user_id","kind","confidence","box","at"}}` |
| `danger_alert` | `{"alert": {"event": "created"\|"acknowledged"\|"cancelled", "id", "person_user_id", "kind", "status", "at"}}` |
| `question` | `{"question": Question}` |

Client → server: `{"type":"ping"}` → `{"type":"pong"}`.

## Item detection (for the family dashboard)

Three parts work together:

1. **The phone** (Apple-native, Neural Engine, offline): Apple's **YOLOv3** Core ML model (from
   huggingface.co/apple/coreml-YOLOv3) finds the 80 everyday objects as boxes about 5 times a second;
   Apple's **MobileCLIP-S0** image encoder (huggingface.co/apple/coreml-mobileclip) scores the whole
   frame and a 3x3 grid of regions about twice a second against the text embeddings of the
   items in `shared/vocabulary.json` (precomputed into the app, so the phone needs no tokenizer),
   giving names YOLO does not know (door, stairs, pharmacy…) with a region box.
   Since 2026-11-30 YOLO11m replaces YOLOv3, and **YOLOE-Blinder** (YOLOE-11m, 1,360 object names,
   models/apple-detection) runs next to it about twice a second, boxing what YOLO11 cannot name
   (door handle, handrail, phone charger…), sent with `src: "open"`.
   Since 2026-12-01 the **Everyday** detector (models/everyday: YOLOv8m from Open Images V7, fine-tuned
   on 80 everyday classes from Open Images V7 + LVIS: person, door, door handle, stairs, wallet, key,
   headphones, sculpture, traffic sign…) runs too when the app bundles it (`Everyday.mlpackage` +
   `everyday_labels.json`): YOLO11 on every detection frame, Everyday and YOLOE on the slower frames
   (about twice a second). Each of Everyday's 80 classes has one **owner**, the model with the best
   AP50 on held-out val photos (`ios-app/Blinder/Resources/detector_routing.json`, written by
   `models/everyday/routing.py`, scores in `models/everyday/results/routing.md`: YOLO11 owns people and
   phones, Everyday doors and stairs, YOLOE wallets and keys…); for those classes only the owner's
   boxes are kept.
2. **Claude** (server, Claude Haiku, every 5 s per account, **only while a dashboard watches that
   account**, needs ANTHROPIC_API_KEY): looks at the newest kept frame plus the phone's latest
   detections and writes a short "what's around" list in the phone's language, and picks which
   vocabulary items the phone should focus on. Text passes the same "safe" filter; it never
   identifies people.
3. **The dashboard** draws the phone's boxes over the live video (straight from LiveKit, in sync)
   and shows the live item list and Claude's card.

Items are identified by the `id`s of `shared/vocabulary.json` (150 items, EN/FR/AR names; Everyday's 80
labels map to them by `models/apple-detection/export/everyday_labels.json`, YOLO11's by the `coco` label). Detections are labels and boxes only: no identities, nothing stored.

**Phone → LiveKit data packet, topic `detections`** (lossy, at most 5 per second):
```json
{"t": 1761055387123,                 // capture time of the frame, ms since epoch (to sync with the video)
 "lang": "fr",                        // the phone's language
 "items": [
   {"id": "chair", "conf": 0.82, "box": [0.10, 0.50, 0.40, 0.90], "src": "yolo"},
   {"id": "door_handle", "conf": 0.61, "box": [0.62, 0.41, 0.68, 0.47], "src": "open"},
   {"id": "exit_sign", "conf": 0.5, "box": [0.11, 0.40, 0.71, 0.48], "src": "vision", "text": "EXIT"},
   {"id": "supermarket", "conf": 0.51, "box": null, "src": "vision"},
   {"id": "stairs", "conf": 0.74, "box": null, "src": "clip"}
 ]}
```
`box` is normalized `[x1, y1, x2, y2]` on the portrait frame the phone publishes, or null for a
whole-scene name. `src`: `yolo` = a YOLO11 or Everyday box. It stays `yolo` for both, the value the
server and the dashboard already handle (the dashboard's item list calls any other value a "scene
match"), so a packet does not say which of the two boxed it; `open` = YOLOE-Blinder box, for a class it
owns or something the other two cannot name: its `id` is a `shared/vocabulary.json` id when the label is the same
thing, else a stable snake_case id of the English label (`door_handle`, `bow_weapon`), named in EN/FR/AR
by `ios-app/Blinder/Resources/open_vocabulary.json`. Merging (`ItemDetector.routedBoxes`): for
Everyday's 80 classes, and the ids YOLO11 or YOLOE send for them under another name (YOLOE's `armchair`
is a chair: the table's `_aliases`), only the owner's boxes stay, each from score 0.4. Outside them, as
before: YOLO11's boxes for its COCO items, and YOLOE's long tail: for each YOLO11 or Everyday box, the
YOLOE boxes on the same object (IoU ≥ 0.5) are taken out, and if the best of them has a long-tail name
with a score ≥ 0.3, the item goes out with YOLOE's `id` and score on that box and `src: "open"`; YOLOE
boxes left alone need a score ≥ 0.4. Then, best first, a box overlapping a kept one with IoU ≥ 0.7 is
dropped when the two come from different models (or both from YOLOE), and at most 12 boxes go out.
Everyday's and YOLOE's boxes are reused for 0.7 s after their run. Without Everyday's boxes (not bundled,
or switched off by heat) the phone merges YOLO11 and YOLOE exactly as before Everyday (YOLOE's "wallet"
0.35 replaces YOLO11's wrong "cell_phone" 0.83 on its box); without detector_routing.json every model
keeps its boxes, then the same dedupe. A warm phone switches Everyday off first (thermal `fair`), then
YOLOE (`serious`; docs/STREAMING.md, heat ladder); `vision` = Apple's built-in Vision models (a
scene label with no box, or a sign it read, with its box and the words in `text`); `clip` =
MobileCLIP focus item named for the whole scene (since 2026-11-30 its 3x3 grid cell is no longer sent
as a box: a cell is not where the thing is). `text` appears only on signs. The ingest forwards one packet per phone
per second to Kafka topic `detections` (`{"user_id","device_id", ...packet}`) for Claude's context.

**`GET /api/vocabulary`** (**device**) → `{"focus": ["door", "stairs", ...], "updated_at": "..."|null}`:
the items the phone should score now (Claude's latest focus for this account, else
`default_focus`). The phone asks every 10 s.

**WebSocket** additions:
- Client → server `{"type": "watch", "user_id": "<account>"|null}`: the dashboard says which account it
  shows; Claude's scene check runs only for watched accounts.
- Server → client `scene`: `{"scene": {"user_id", "at", "language", "summary": "A door ahead, a chair on your left.",
  "items": [{"id": "door"|null, "name": "door", "where": "ahead"}], "focus": ["door", ...], "model": "claude-haiku-5-5"}}`.

Kafka topics added: `detections` (ingest) and `scene` (API, so every API process can tell its dashboards).

### Claude's verified labels (live verifier, topic `verified`)

YOLO11 knows 80 COCO classes and forces anything else into the nearest one, often with high
confidence (a leather wallet as "cell phone 83%", a bird statue as "bowl 100%"). The server's
**live verifier** (`blinder verify`, `server/blinder/verify/`, started by `scripts/dev.sh` as
`verify`) checks the phone's boxes with Claude:

- It joins each person's LiveKit room (`person-<account id>`) as the hidden participant `blinder-verify`, reads every signed-in
  phone's `camera` track and its `detections` packets.
- About every `VERIFY_INTERVAL_SECONDS` (2 s) per phone, right after a packet arrives, it draws that
  packet's boxes with numbers on the newest video frame (downscaled to ≤ 1024 px; faces are already
  blurred by the phone) and makes **one** Claude call (`VERIFY_MODEL`, default `claude-haiku-5-5`,
  structured JSON output): for each numbered box what it really is and whether the phone's name was
  right, plus up to 5 clearly visible objects no box covers. People are only ever "person".
- Only phones that are streaming (sending packets) are checked; with `VERIFY_WATCHED_ONLY=1` only
  while someone watches that person's room (a team dashboard or a family member; family viewers are
  hidden, so they are counted from the server's participant list). Spend is capped: `VERIFY_MAX_USD_PER_HOUR` (default 2.00) over
  the last hour, from each response's token usage. While the API refuses (e.g. its usage limit),
  the verifier pauses and tries one tiny call every 3 minutes.
- Every verdict is also appended to `models/claude-teacher/data/live_corrections/<date>.jsonl`
  (gitignored; one line per box / missed object: box, padded crop box, phone id and score, Claude's
  label and confidence, correct) as fine-tuning data. `VERIFY_SAVE_FRAMES=1` also keeps the crops of
  the wrong and missed ones as JPEGs (off by default: camera images are otherwise deleted after
  `RETENTION_SECONDS`). The cleanup job deletes these files (`<date>.jsonl` and `crops/`) after 7 days.

**Server → LiveKit data packet, topic `verified`** (reliable; published into that phone's own person
room, so it reaches the phone, the team dashboards and the family watching that person, and nobody
else; about 1–2 s after the packet it checks):
```json
{"t": 1761055387123,                  // the `t` of the detections packet Claude checked
 "at": 1761055388410,                 // when the verdict was sent, ms since epoch
 "phone": "phone-<device_id>",        // whose boxes these are (the sender is hidden)
 "model": "claude-haiku-5-5",
 "items": [
   {"box": [0.10, 0.50, 0.30, 0.60], "label": "wallet", "conf": 0.9, "was": "phone", "src": "yolo", "correct": false},
   {"box": [0.55, 0.20, 0.95, 0.45], "label": "laptop", "conf": 0.95, "was": "laptop", "src": "yolo", "correct": true},
   {"box": [0.52, 0.59, 0.78, 0.74], "label": "headphones", "conf": 0.8, "was": null, "src": null, "correct": null}
 ]}
```
- `was` = the phone's `id` for the box Claude judged (its `box` is the phone's box, unchanged); `null`
  = an object the phone did not box (`box` is where Claude saw it, approximate).
- `label`: Claude's short plain English noun; `"nothing"` = no clear object in that box.
- `correct`: whether the phone's name fits (`null` for missed objects). `conf`: Claude's confidence, 0–1.

**Using it on the phone** (not wired yet): match each item with `was` to the box of the same `id`
in the newest packets (IoU ≥ 0.5; the user may have moved, so drop a verdict that matches nothing)
and, for about 6 s, speak/show Claude's `label` when `correct` is false (`"nothing"`: drop or hedge
the box); `was: null` items can be announced as "Claude also sees …". The phone's LiveKit token
(`can_subscribe: false`) already receives these packets.

**Dashboard** (`/live`): a box Claude checked shows `wallet ✓` (Claude's word when the phone was
wrong, the phone's name with ✓ when it was right, `name ?` for "nothing") while the box keeps its
tracking; missed objects are dashed boxes with Claude's label. YOLOE (`src: "open"`) boxes are orange.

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
| `frames.kept` | ingest | `{"frame_id","user_id","session_id","captured_at","image_key","width","height"}` |
| `frames.ready` | last worker to finish a frame | `{"frame_id"}` |
| `frames.deleted` | cleanup job, account deletion | `{"ids":[...]}` |
| `alerts` | API (`POST /api/alerts`) | `{"id","user_id","kind","confidence","box","at","device_id"}` |
| `danger` | API (danger alerts: create, ack, cancel) | `{"event","id","person_user_id","kind","status","at"}` |
| `qa` | API (after each answer) | `{"question_id"}` |
| `detections` | ingest (1 per phone per second) | `{"user_id","device_id","t","lang","items"}` |
| `scene` | API (Claude's scene check) | the WebSocket `scene` payload |

Images never travel through Kafka; workers read them from MinIO by `image_key`
(`u-<user_id>/<session_id>/<yyyymmdd>/<frame_id>.jpg`).

Every topic keeps its messages only as long as the frames (`RETENTION_SECONDS`, 10 minutes):
`retention.ms` = that, `segment.ms` = 60 s (a broker only deletes closed segments). The services set
it on every topic, new or existing, at each start (`server/blinder/bus/kafka.py`); `redpanda-init`
does the same and lowers Redpanda's `log_segment_ms_min` (10 minutes by default) to 60 s; on AWS the
MSK broker defaults match (`infra/aws/data.tf`).

## Voice (ElevenLabs)

Answers are spoken by ElevenLabs (`ELEVENLABS_VOICE_ID`, model `ELEVENLABS_MODEL_ID`, PCM s16le 22050 Hz mono in the
NDJSON `audio` events) with the voice style in `ELEVENLABS_STABILITY` (0.45), `ELEVENLABS_SIMILARITY` (0.8),
`ELEVENLABS_STYLE` (0.25), `ELEVENLABS_SPEED` (1.0) and `ELEVENLABS_SPEAKER_BOOST` (true). The style is part of the
fixed-phrase cache key, so changing it re-records "I'm not sure" and the other cached phrases. Without a key, no audio
events are sent and the phone speaks with its best installed voice.
