# Blinder dashboard

The research team's window into Blinder: each account's live camera, what the server
remembers, every question and answer, the accounts people created in the app, and the
participant feedback form.

Next.js 16 (App Router, Cache Components), TypeScript, Tailwind CSS 4, shadcn/ui (Radix),
LiveKit JS, and Playwright for end-to-end tests. Every API call follows
[`docs/API.md`](../docs/API.md).

## Pages

| Route               | Who          | What it shows                                                                                                                                                                                                                                                                                                     |
| ------------------- | ------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `/login`            | team         | Password sign-in (`DASHBOARD_PASSWORD` from the server's `.env`). Sets the API's `blinder_session` cookie.                                                                                                                                                                                                        |
| `/live`             | team         | LiveKit video of the phone's `camera` track; live status (phone, camera fps and Metal drops, pipeline fps and worker queues, memory and last cleanup); recently kept frames; door alerts; latest answers; a box to ask a test question (text only, `audio: false`).                                               |
| `/timeline`         | team         | Stored frames, newest first, with infinite scroll: OCR text, objects, pick scores, and a bar that drains until the retention job deletes the frame. New frames arrive over the WebSocket; deleted ones disappear. Click a frame to see OCR lines and object boxes drawn on the image. Search filters by OCR text. |
| `/questions`        | team         | Every question: language, answer, confidence against the "I'm not sure" threshold, which model answered (or the not-sure shortcut), frames used (or "deleted"), server latency per step, and end-of-speech to first audio measured on the phone.                                                                  |
| `/accounts`         | team         | Every account from the app (Sign in with Apple and/or email + password): sign-in methods, plan, phones signed in, frames, questions. Reset a password (the "forgot password" path until the server sends email; signs out every phone), sign out all phones, disable/enable, delete (type the email to confirm).  |
| `/feedback`         | participants | Public form in English, French and Arabic (right-to-left). Nothing is sent unless the consent box is ticked. `?lang=fr` / `?lang=ar` opens it in that language.                                                                                                                                                   |
| `/feedback/results` | team         | Averages and individual answers.                                                                                                                                                                                                                                                                                  |

The console pages share one WebSocket (`/api/ws`) with automatic reconnect; the sidebar shows
its state and Blinder's "memory" (how far back stored frames reach against the retention window).

### Accounts and the account picker

Phones no longer pair with a QR code: people sign in to an account in the app, and every
account only ever sees its own camera. The **Account** picker in the sidebar (top bar on narrow
screens) chooses what the console shows: one account, or "All accounts". Live, Timeline,
Questions and door alerts follow it (`user_id=` on the API, and WebSocket events filtered by
their `user_id`); the Live page shows that account's phone (`status.phones`, LiveKit identity
`phone-<device_id>`). The test question box needs one account, because the server only answers
from one account's camera. The choice is remembered in the browser (`localStorage`).

### Item detection (Live page)

For the chosen account's phone, the Live page listens to LiveKit data packets on topic
`detections` (docs/API.md, "Item detection") and draws the boxes on a canvas over the video,
inside the rectangle the picture occupies (`object-fit: contain`), so they line up: YOLO boxes
solid, MobileCLIP regions dashed, each item in its own calm colour, fading about a second after the
last packet. "Detected now" lists the same items (name, left/ahead/right from the box centre,
confidence; screen readers hear a polite summary at most every 4 s). Item names come from
`shared/vocabulary.json` in English, French or Arabic (toggle on the card, default English).
"What's around (Claude)" shows the latest WebSocket `scene` for the account. The page sends
`{"type":"watch","user_id":...}` on connect and whenever the account changes (`null` for all
accounts, or when leaving Live): Claude only checks watched accounts.

`shared/vocabulary.json` is copied into `src/lib/vocabulary.json` by `scripts/sync-vocabulary.mjs`
before `dev`, `build`, `typecheck` and `test:e2e`. The copy is committed because the Docker image is
built from `dashboard/` alone, where `../shared` does not exist (`node scripts/sync-vocabulary.mjs
--check` reports a stale copy).

## Run it

```bash
npm ci                      # .npmrc uses registry.yarnpkg.com (npmjs.org is blocked on our network)
npm run dev                 # http://localhost:3000, talks to http://<same host>:8000
```

Against the real server: `make up` (or `make dev`) at the repo root, then open
http://localhost:3000.

Without the server, use the mock API (all routes in `docs/API.md`, seeded data,
password `blinder-test`):

```bash
npx tsx e2e/mock-api.ts                                   # :8787
MOCK_LIVE=1 npx tsx e2e/mock-api.ts                       # also emits frames, alerts and answers
NEXT_PUBLIC_API_URL=http://localhost:8787 npm run dev
```

### Docker

The `dashboard` service in `../docker-compose.yml` builds `Dockerfile` (multi-stage,
`node:22-alpine`, Next.js standalone output, port 3000, non-root user).

```bash
docker build -t blinder-dashboard:dev .
docker run -p 3000:3000 blinder-dashboard:dev
```

### Where the dashboard finds the API

1. `BLINDER_API_URL` or `NEXT_PUBLIC_API_URL` in the container's environment at run time
   (served to the browser by `/runtime-config.js`, so one image works on any host);
2. else `NEXT_PUBLIC_API_URL` at build time (`--build-arg`);
3. else the page's own host on port 8000.

The API must allow the dashboard's origin with credentials (`DASHBOARD_ORIGINS` in the
server's `.env`). Because the cookie is sent only to the same site, open the dashboard and the
API through the same host name (both `localhost`, or both the LAN IP).

## Checks

```bash
npm run lint           # ESLint (next/core-web-vitals + TypeScript)
npm run format:check   # Prettier (+ Tailwind class order)
npm run typecheck      # next typegen + tsc --noEmit
npm run build          # production build
npm run test:e2e       # Playwright
```

### How the end-to-end tests work

`playwright.config.ts` starts two servers: `e2e/mock-api.ts` on :8787 and `next dev` on :3417
with `NEXT_PUBLIC_API_URL` pointing at the mock. The mock keeps its data in memory, accepts the
password `blinder-test`, and has test-only routes: `POST /__test/reset` restores the seed data,
`POST /__test/emit` pushes any WebSocket message to the open dashboards, and
`GET /__test/state` returns counters (for example, how many feedback forms reached it).

The mock has two accounts (`e2e/fixtures.ts`): Maya (Apple + email, her phone is streaming) and
Karim (Apple only, email hidden). The suites cover the sign-in redirect and sign-out, live status
from the socket, door alerts, the NDJSON answer stream (answered and "not sure"), the video panel
without a video server, lite mode, the timeline with `frame.kept`, `frame.ready` and
`frames.deleted`, OCR search, the frame detail view, the question table and detail, the accounts
page (list, password reset, sign out phones, disable/enable, delete with typed confirmation), the
account picker (filters, remembered, live events of other accounts ignored, ask box needs an
account), the consent rule on the feedback form, Arabic right-to-left, and the feedback summary.

Locally the tests run in the installed Google Chrome; CI installs Playwright's Chromium
(`PW_CHANNEL=` forces the bundled one, `PW_CHANNEL=chrome` forces Chrome).

## Design notes

- Type: Atkinson Hyperlegible Next and Mono, designed by the Braille Institute for low-vision
  readers; Noto Sans Arabic for Arabic. Self-hosted WOFF2, no layout shift while loading.
- Colour: braille paper, asphalt, kerb concrete; tactile-paving yellow is the only accent, and the
  red of a white cane's band is kept for alerts. Light and dark themes (toggle in the sidebar).
- Accessibility: landmarks and a skip link, labelled controls, visible focus, live regions for
  connection state, alerts and streamed answers; native radio groups for ratings (arrow keys work).
