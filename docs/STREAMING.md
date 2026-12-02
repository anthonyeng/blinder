# Live video: how it streams and why

The family member's live view must be **real time**: a helper watching what a blind person's
camera sees, while they walk. This page explains the streaming stack, the protocol choices
(WebRTC vs HLS vs LL-HLS), and the measurements behind every setting. Measured on 2026-11-30
with the iPhone 15 (iOS 26) on the same Wi-Fi as the Mac running the stack.

## Architecture

```mermaid
flowchart LR
  subgraph Phone["iPhone 15"]
    CAM["Camera 1920x1080 @ 30 fps"] --> PIPE["FramePipeline<br/>face blur on the GPU (every frame)"]
    PIPE --> ENC["VideoToolbox H.264<br/>1080x1920, 4–8 Mbps, 4 Mbps floor"]
    PIPE --> DET["Item detector (YOLO11m)<br/>≤ 5 / s"]
  end
  ENC -- "WebRTC (UDP 7882, TCP 7881 fallback)" --> SFU["LiveKit SFU (on the Mac)<br/>room person-&lt;account&gt;"]
  DET -- "data packets: detections, stats, stream" --> SFU
  SFU -- "WebRTC" --> DASH["Dashboard /live<br/>video + detection boxes"]
  SFU -- "WebRTC (that person's room only)" --> FAM["Family /home<br/>video + detection boxes"]
  SFU -- "WebRTC" --> ING["Ingest (≤ 1 fps)<br/>search / OCR"]
  SFU -- "WebRTC" --> BR["HLS bridge<br/>(≤ 15 fps, Mac H.264)"]
  BR -- "RTSP 127.0.0.1:8554" --> MTX["MediaMTX<br/>LL-HLS, 60 s window"]
  MTX -- "127.0.0.1:8888" --> API["API /api/live/hls/&lt;account&gt;/… (team)<br/>/api/family/people/&lt;id&gt;/hls/… (linked family)"]
  API -- "LL-HLS (hls.js)" --> DASH
  API -- "LL-HLS (hls.js)" --> FAM
```

| Path | Protocol | Latency (LAN) | Used for |
|---|---|---|---|
| Phone → LiveKit → dashboard | **WebRTC** (SFU, like video calls: Meet, Zoom, FaceTime) | ~0.1–0.3 s | The live helper view |
| Phone → LiveKit → ingest | WebRTC | — | ≤ 1 frame/s kept for search and OCR |
| LiveKit → bridge → MediaMTX → API → dashboard | **LL-HLS** (Apple Low-Latency HLS) | ~1–3 s | "Replay last minute", and the backup player when WebRTC can't connect |
| (not used) classic HLS / DASH (Twitch, YouTube Live) | HTTP segments | 6–30 s | Many viewers, recordings: too slow for a helper |

**Why WebRTC for live.** A helper who says "stop, there's a step" needs sub-second delay. WebRTC
sends each frame as soon as it is encoded over UDP, with NACK/PLI repair and congestion control;
HLS has to cut the video into segments first (classic HLS 6 s+, LL-HLS still ~1–3 s). This is the
split the big platforms use too: calls are WebRTC, broadcast and replay are HLS.

**Why LL-HLS as a second output.** It survives networks where WebRTC can't connect (plain HTTP),
it can rewind (a 60-second window), and any number of viewers can watch it without loading the
phone. The phone still sends one stream; the Mac re-packages it.

**Why we kept LiveKit.** The measurements below put the problems on the phone (heat, the
uplink bandwidth estimate, auto-lock) and in the client code (no reconnect), not in the SFU: the
browser → SFU round trip is 0–1 ms on the Mac and the SFU adds no measurable delay (receive →
display 30 ms p50 in the final build). MediaMTX WHIP/WHEP or direct WebRTC would
use the same libwebrtc encoder and bandwidth estimator, and would have meant rebuilding the
detection data channel, the ingest subscriber and the per-account token checks the night before
the deadline. LiveKit already gives data packets, reconnection and per-participant grants (simulcast was
tried and measured, see round 2: on this Wi-Fi it hid the 1080p layer, so the final build sends
one layer).

**Per-account privacy: one room per person** (see the section below). Phones get publish-only
LiveKit tokens for their own account's room; the team dashboard gets a subscribe token for the one
account it watches, a family member one for the person they look after. The HLS bridge packages a
phone only if it is signed in to that room's account, which may use Blinder and whose plan has not
ended (the ingest's check, rechecked every 15 s), under that account's own path `live/<user_id>`.
MediaMTX listens on 127.0.0.1 only; the ways in are `GET /api/live/hls/<user_id>/<file>` (team
session) and `GET /api/family/people/<id>/hls/<file>` (a family member linked to that person),
with strict file names. Every frame is face-blurred on the phone before it is encoded.

## Cloud mode with LiveKit Cloud (Render, 2026-12-02)

On Render's free plan (0.5 CPU, 512 MB, no UDP) there is no LiveKit server, ingest, verifier or HLS
bridge. With `LIVEKIT_URL=wss://<project>.livekit.cloud`, `LIVEKIT_API_KEY` and `LIVEKIT_API_SECRET`
set, `/api/config` says `"stream": "livekit+http"` (docs/API.md): the phone publishes the same
`camera` track and `detections`/`stats` packets into `person-<account>` **on LiveKit Cloud**, and at the
same time uploads its kept frames to `POST /api/frames`, which is what Claude answers from. The API
only signs the three kinds of token above with the cloud key (PyJWT, the same claims; it never imports
the LiveKit SDK or joins a room), so the room isolation is the same: enforced by LiveKit Cloud's SFU.
No `verified` packets (no verifier), no LL-HLS replay or backup player (`"hls": false` in the token
responses; the HLS routes answer 404). Without the three variables cloud mode stays `"stream": "http"`.

## One room per person (2026-12-02)

The family website shows the person's camera live, the same view as the team's Live page. Until
then every phone published into one room, `blinder`: a viewer token could subscribe to every
phone's video and receive every phone's data packets (and the "verified" packets went to every
dashboard). Hiding the other phones in the browser would not have been privacy. Now:

| Who | Token | Room | May |
|---|---|---|---|
| A phone | `POST /api/livekit/token` (its Bearer token) | `person-<its account>` | publish video + data; not subscribe |
| The team dashboard | `POST /api/livekit/token` `{user_id}` (admin cookie) | `person-<user_id>` | subscribe |
| A family member | `POST /api/family/people/<id>/live-token` (family cookie, linked person only) | `person-<id>` | subscribe; hidden; 15 min to join |
| Ingest, verifier, HLS bridge | minted by the process itself | each `person-*` room with a phone publishing | subscribe (the verifier also sends data); hidden |

- **The SFU enforces it.** A LiveKit token is signed by the server and names one room; the
  browser cannot ask for another. Everything in `person-<id>` is that person's: their phone's
  camera and `detections`, and Claude's `verified` packets (the verifier publishes into the
  phone's own room, no longer to "every dashboard"). The readers also refuse a phone whose account
  is not the room's, so even a mistake elsewhere would not record one person's camera under
  another's account.
- **No iPhone change.** The app already joins the room named in its token (`grant.room` in
  `Streaming/LiveKitPublisher.swift`) and reconnects with a fresh token; the server now puts the
  account's room in it. (`App/DemoMode.swift` shows the text "blinder" in its DEBUG demo state
  only; it connects to nothing.)
- **Readers follow the rooms.** Ingest, the Claude verifier and the HLS bridge
  (`server/blinder/ingest/rooms.py`, `RoomFollower`) ask LiveKit every second which person rooms
  exist (`ListRooms`) and which have a phone with a track (`ListParticipants`, only for rooms they
  are not in yet: `ListRooms`' own publisher count lags ~5 s), join those as hidden participants,
  and leave 15 s after the last phone left, so LiveKit can close the room. Measured on the Mac with
  the simulator: all three readers were in a new room ~1 s after the phone published, left 15 s
  after it went away, and joined again when it came back. LiveKit logs each `ListRooms` call at
  `info` (~2 MB/hour in `.run/livekit.log`).
- **Plans.** The readers now also check the person's plan (`subscription_allows_use`, the phone's
  402 rule): a phone whose plan ended stops being recorded, packaged and sent to Claude within 15 s,
  although its LiveKit token would stay valid for up to 6 h. The family token returns 402 too.
- **Events.** The family page gets Claude's "what's around" and danger-alert changes over
  `GET /api/family/ws`; the server's `EventHub` keeps a scope per socket and sends a family socket
  only those two event types, only about its own people (no status, frames or questions).
- **Tested** against a real `livekit-server` (`server/tests/test_live_rooms_sfu.py`, own ports and
  key): family A receives A's camera and packets and nothing of B's, the team watching B gets B only,
  the family viewer is hidden from the phone and cannot send into the room, and the room follower
  finds both rooms and leaves the one whose phone left. On the running stack (two simulated phones,
  two families, headless Chrome): each family's `/home` played its own person's video with the
  tracked boxes and Claude's verdicts; asking for the other person's token or HLS gave 404, the
  team's token and HLS routes 401.

## What was wrong (measured before any change)

Method: a Playwright script joins the real `/live` page in Chrome 158 and reads WebRTC
`getStats()` every 5 s for 60 s (received fps, resolution, bitrate, freezes, jitter buffer, loss,
NACK/PLI, RTT), `requestVideoFrameCallback` for frame gaps, and every LiveKit data packet with its
arrival time (detections, the phone's `stats`, and after the fix the phone's `stream` packet).
`.run/livekit.log` for joins, leaves and ICE.

1. **The phone was hot.** Thermal state `serious` for the whole minute, so the existing rule
   halved the live video to **15 fps** (frame gap p50 67 ms, p99 150 ms, max 233 ms) and switched
   item detection off (**0 detection packets**: no boxes on the video). On top of YOLO11m, door
   detection and Vision, the pipeline ran the Metal quick filter on **every** live frame (30/s)
   although the keep policy can only take 15/s.
2. **Soft / blocky picture: the bitrate never climbed.** 720x1280 arrived at **~114 kbps**
   (2.5 Mbps allowed). WebRTC's bandwidth estimate only grows to ~1.5x what is actually sent
   (libwebrtc `aimd_rate_control`): with a still scene it settled at **~285 kbps**
   (`availableIncomingBitrate`), so the first seconds of motion are encoded at a few hundred kbps
   = blocks. The LiveKit Swift SDK has no min-bitrate setting; one layer had no way to adapt.
3. **Delay crept up.** The jitter buffer grew from **6 to 89 ms** during the minute (avg 41 ms,
   target 65 ms), receive→display p95 126 ms: bursty frames from a hot, busy phone.
4. **"No connection" sometimes.** Two client bugs: if the phone's first LiveKit connect failed
   once, the whole session fell back to HTTP uploads (no live video at all until restart); and the
   phone had no room delegate, so after any drop the SDK's quick retries ran out and it **never
   reconnected** (its state still said "connected"). The dashboard waited 4–8 s before retrying.
5. 2 freezes (0.5 s) per minute, 7 NACKs (Wi-Fi retransmissions), 0 packets lost after repair,
   time to first frame 1.25 s. RTT browser↔SFU 0–1 ms (same Mac).

## Round 2: "the phone is HD but the PC isn't"

After the 1080p simulcast build, a viewer that joined with the phone lying still got **360x640
for the whole minute**. The phone's own `stream` packet showed why: uplink bandwidth estimate
**84–970 kbps**, `qualityLimitationReason = bandwidth`, the 1080p and 720p layers **0x0 (off)**,
only 360p sent at ~40 kbps, uplink RTT **24–515 ms**, thermal `serious`. WebRTC switches a
simulcast layer on only when its estimate covers it; a still scene sends almost nothing, the
estimate can only grow to ~1.5x what is sent, and Wi-Fi power save (little traffic → the radio
dozes → RTT spikes) pushes it down further. The browser and the SFU were fine: they showed what
arrived.

Fixes: **one 1080p layer** (no layer gate; one hardware encoder instead of three, less heat)
with a **2 Mbps floor** on the WebRTC sender (`minBitrateBps`; libwebrtc's estimator does not go
below the streams' minimum — the LiveKit Swift SDK has no option for it, so it is set with KVC on
the sender, found by reflection, and logged). Under real congestion WebRTC still lowers the
resolution (720p) rather than the frame rate.

The same round found a second "no connection" cause: the app never disabled **iOS auto-lock**,
so the phone locked itself, the app went to the background, and that stops the camera and
leaves the room (clean leaves 8–70 s after starting, nobody touching the phone). Like a video
call, the screen now stays on while live.

## Round 3: the network moves under the stack

- **The Mac's address changed three times in one evening** (192.168.20.175 → .10.36 → .10.53).
  LiveKit advertised the old address and the phone and the dashboard lost the server silently.
  Fixed (commit 0ebba57): `scripts/dev.sh` takes the Mac's current Wi-Fi address for LiveKit at
  every start and phones reach the Mac by its Bonjour name (`Ms-MacBook-Pro-2.local`), so an
  address change needs a restart, not a new app build; `dev.sh status` warns when the address
  in `.env` is stale. Since 12-02 the same lookup covers every start: `PUBLIC_HOST=auto` (the
  default in `.env.example`), or a fixed address the Mac no longer has, becomes the current one
  in `dev.sh`, in the Makefile's Docker Compose and `make lite` commands (`scripts/public-host.sh`)
  and in the server's own settings when it is started by hand; the API logs `api.public_host`
  (a warning when the configured address was stale) with the LiveKit URL it hands to phones.
- **A LiveKit restart could leave the server down.** `dev.sh stop-one livekit` sent one SIGTERM,
  on which LiveKit only *drains* (keeps its ports until every room is empty); the immediate
  `start-one` failed with "address already in use" and the phone could not rejoin the draining
  server (23:17, measured). Fixed (42d94ad): stop-one sends the second signal and waits for the
  process to exit. `start-one` keeps the previous log as `<name>.prev.log`.
- **The phone reconnects by itself** after a Wi-Fi drop: at 23:15:13 the media path broke
  (ICE pair switch), at 23:16:04 the connection was declared dead, and the phone's own reconnect
  loop rejoined at 23:16:32 with no help (attempts at 23:16:06, :16 and :27 failed while the link
  was down). Mac→phone ping on this Wi-Fi was 15–98 ms at the time.
- **The Bonjour name can resolve to the USB cable link.** With the iPhone plugged into the Mac,
  `Ms-MacBook-Pro-2.local` also answers with the cable interface's 169.254 address (`en9`). When
  that interface disappeared (~23:15) the phone stopped reaching the API and LiveKit, although
  the Mac could still ping it on Wi-Fi. Keep the cable plugged in or unplugged for a whole
  session, or give the phone the Mac's Wi-Fi address.

## What changed, and why

| Change | Where | Why |
|---|---|---|
| **One 1080x1920 layer**, hardware H.264, 4–8 Mbps (2–6 until 12-01), **4 Mbps floor** (`minBitrateBps`), `maintainFramerate`; shutter capped at 1/60 s (`activeMaxExposureDuration`) | `Streaming/LiveKitPublisher.swift` | Round 2: simulcast kept the 1080p layer off on this Wi-Fi (see above). Congestion lowers resolution, not fps. |
| No auto-lock while live (`isIdleTimerDisabled`) | same | Auto-lock backgrounded the app and stopped the stream. |
| Camera **1920x1080** (was 1280x720) | `Camera/CameraController.swift` | Full HD live view. Vision / Core ML downscale internally; the Metal quick filter samples every 3rd pixel at 1080p so its sharpness thresholds keep their 720p calibration. |
| Connect retries 3x (0.5 s, 1 s); on an unexpected disconnect: **reconnect with a fresh token**, back-off 0.25 s → 5 s, republish the same track | `LiveKitPublisher.swift` | Fixes "no connection" after a Wi-Fi blip or a server restart. |
| A `stream` data packet each second: each layer's size, fps, kbps, target; `qualityLimitationReason`; encoder; uplink RTT; bandwidth estimate | `Streaming/UplinkStats.swift` | The phone's side was invisible; now "bandwidth or CPU?" is measurable. |
| Metal quick filter only as often as the keep policy can use it (15/s, 8 hot) | `Pipeline/FramePipeline.swift` | Halves that GPU work; the live frames in between reuse the last scores. Face blur still runs on every frame (privacy, fail-closed). |
| Hot phone still drops to 15 fps (`serious`) | unchanged | Smooth beats sharp when the phone must cool down. |
| Dashboard asks for the **HIGH layer**; no `adaptiveStream` | `components/live/live-video.tsx` | adaptiveStream picked the layer from the player's CSS size (it gave this stage the 360p layer on a 1x screen) and paused background tabs (a keyframe wait on return). |
| Measurements of the final build include **both item detectors** (YOLO11 + YOLOE-Blinder, commit 6cf742b) | — | Thermal numbers are for the real app load. |
| Dashboard retries after 1 s (was 4–8 s); a health chip: resolution, fps, browser delay | same | Faster recovery; the user can see the stream's state. |
| `playoutDelay 0` kept | same | It is a hint (no extra minimum), not "no smoothing": Chrome's adaptive buffer still absorbs Wi-Fi jitter. |
| LiveKit: `congestion_control.allow_pause: false`, PLI throttle 300 ms (was 0.5–1 s) | `infra/livekit/livekit.yaml` | Never pause a viewer's video (drop a layer instead); recover from a lost packet faster. |
| LL-HLS second output: MediaMTX + bridge + admin-only API route + hls.js | `infra/mediamtx/`, `server/blinder/ingest/hls_bridge.py`, `api/routes/streaming.py`, `components/live/hls-player.tsx` | Replay of the last minute; backup player when WebRTC fails. |

## Before / after

Same method each time (60 s, real `/live` page, phone streaming from the Blinder main screen).
Glass-to-glass is an estimate: one camera frame (33 ms) + the phone's encode time (from the
`stream` packet) + half the uplink RTT + the browser's jitter buffer + decode + one display frame.
Chrome did not expose `estimatedPlayoutTimestamp` for this stream and LiveKit does not forward
the abs-capture-time header, so a true camera-to-screen number needs a clock filmed by the phone.
The detection packets give an upper-bound check: they reach the browser ~154 ms after capture
*including* YOLO inference, so the video (no inference) arrives sooner.

| | Before (1 layer 720p) | 720p simulcast | 1080p simulcast | **Final: one 1080p layer + 2 Mbps floor** |
|---|---|---|---|---|
| Phone thermal state | serious | fair | nominal → fair | nominal |
| Received resolution (share of seconds at 1080x1920) | 720x1280 | 720x1280 | 1080p from ~20 s; a fresh viewer on a still scene: **360p all minute** | **1080x1920, 100 %** from the first second |
| Received fps | 14.9 | 29.8 | 28.0 | **30.0** |
| Bitrate received | 114 kbps | 1.57 Mbps | 1.95 Mbps | **4.2 Mbps** |
| Freezes in 60 s | 2 (0.5 s) | 2 (0.8 s) | 2 (0.4 s) at layer switches | **0** |
| Frame gap p50 / p95 / p99 | 67 / 83 / 150 ms | 33 / – / – | 33 / 66 / 100 ms | 33 / 50 / 67 ms |
| Jitter buffer | 41 ms avg, growing 6 → 89 | 24 ms | 60 ms, 113 → 45 | **13–24 ms, flat** |
| Receive → display p50 / p95 | 53 / 126 ms | – | 76 / 128 ms | **30 / 51 ms** |
| Packet loss after repair | 0 % | 0 % | 0 % | 0 % |
| Phone: why quality is limited | – | – | `bandwidth` for ~12 s, estimate 1.5 → 9 Mbps | **`none`**, estimate 6.9–8.2 Mbps |
| Phone: encode time per frame | – | – | 20.7 ms (3 encoders) | **14 ms** (1 encoder) |
| Detection packets | 0 / s (off: hot) | 4.5 / s | 4.3 / s | 3.8 / s (YOLO11 + YOLOE) |
| Detection: capture → on the dashboard | – | ~150 ms | ~150 ms | ~154 ms |
| Glass-to-glass (estimate) | ~130 ms + pipeline | ~120 ms | ~160 ms | **~100 ms** |
| Time to first frame | 1.25 s | 1.16 s | 1.64 s | 1.45 s |
| Reconnect after a drop | never | automatic | automatic | automatic |

Notes on the 1080p run:
- Phone side (the new `stream` packet): the 1080p layer is encoded at 29.7 fps, ~2.5 Mbps, in
  **20.7 ms per frame** on VideoToolbox (720p: 10 ms, 360p: 5 ms). Uplink RTT p50 55 ms, p95 239 ms
  (Wi-Fi); `qualityLimitationReason` was `bandwidth` only during the first ~12 s ramp, then `none`.
- All three layers stayed on: another viewer (a dashboard tab that had not reloaded yet) still
  asked for a smaller layer. With every viewer on the new page and the ingest asking for the top
  layer, dynacast pauses the two lower ones.
- The ~20 s climb to 1080p is WebRTC's bandwidth estimator probing up from its start rate; the
  picture is never frozen meanwhile (it shows the 360p, then the 720p layer).
- The clock offset between phone and Mac (~150 ms, from the `stats` packets) is removed from the
  detection delay.

LL-HLS (test pattern through the real API path, hls.js in Chrome): plays 720x1280, 0.76 s behind
the playlist's live edge, rewind window filling to 60 s, 0 errors.

## 10-minute soak: status

Targets: ≥ 95 % of seconds at 1080x1920, 29–30 fps, frame-gap p99 ≤ 50 ms, 0 freezes after 2 s,
glass-to-glass ≤ 150 ms with a flat jitter buffer, thermal nominal/fair for 10 minutes with both
item detectors (YOLO11 + YOLOE-Blinder) running, recovery within ~3 s, boxes in sync.

- Final build, 60 s (22:15, both detectors running): 1080p 100 %, 30.0 fps, 0 freezes, buffer
  13–24 ms flat, loss 0, thermal nominal, ~100 ms glass-to-glass estimate. Frame-gap p99 is
  67 ms (p95 50 ms): with 30 fps content on a 60 Hz display a frame that arrives one vsync late
  shows as a 50 or 67 ms gap; a 40–50 ms jitter-buffer target would smooth that at the cost of
  the same amount of delay.
- Soak attempt 1 (22:15): 1080p 100 % and 30 fps for 2.5 minutes, then Blinder left the screen
  on the phone (clean leave) and streaming stopped.
- Soak attempt 2 (22:21): the Wi-Fi degraded from the start (packet loss, a 720p moment,
  freezes), and at **22:36 the Mac moved to another Wi-Fi network** (192.168.20.175 →
  192.168.10.36, router 192.168.10.1). LiveKit, the phone's server address and every token
  still point at the old address, so the phone, the dashboard and the HLS bridge all lost the
  server. `scripts/dev.sh status` now warns about this. The soak has to be re-run with both
  devices on the same network.
- Boxes vs video: boxes reach the browser ~154 ms after capture, the video ~100 ms, so boxes
  trail by ~50 ms plus the 70 ms glide; the same at 720p and 1080p (YOLO runs on its own
  downscaled input).

## How to test

1. Open Blinder on the phone (main screen streams). On the laptop, open
   http://localhost:3000/live and pick the phone's account (each account has its own room; with
   "All accounts" the page shows the first streaming phone's). The chip at the bottom right shows
   e.g. `Full HD 1080p · 30 fps · 20 ms`. A family member linked to that person sees the same
   camera on http://localhost:3000/home ("Live from <name>'s iPhone").
   No phone? `PHONE_EMAIL=<person> PHONE_PASSWORD=<password> LOOP=1 scripts/simulate-phone.sh`
   publishes a test walk with YOLO11 boxes as that person's phone.
2. Walk around: the picture should stay fluid; on bad Wi-Fi WebRTC lowers the resolution for a
   moment rather than the frame rate. Keep the Mac and the phone on the same Wi-Fi network.
3. "Replay last minute" (top right of the stage) plays the last 60 s from LL-HLS; "Back to
   live" returns to WebRTC.
4. Restart LiveKit (`scripts/dev.sh stop-one livekit` twice to force, then `start-one livekit`):
   the phone and the dashboard reconnect on their own within a few seconds.
5. If the phone gets hot (thermal `serious` in the status panel), the live view drops to 15 fps
   and item detection pauses until it cools: by design.

Services: `scripts/dev.sh start-one mediamtx` and `start-one hls` (both need `brew install
mediamtx ffmpeg`; `make dev` starts them when installed).

## Sources

- libwebrtc bandwidth estimation, increase capped near 1.5x the sent rate:
  https://webrtc.googlesource.com/src/+/HEAD/modules/remote_bitrate_estimator/aimd_rate_control.cc
- `RTCRtpEncodingParameters` (min bitrate exists in libwebrtc, not exposed by the LiveKit Swift SDK):
  https://webrtc.googlesource.com/src/+/HEAD/sdk/objc/api/peerconnection/RTCRtpEncodingParameters.h
- LiveKit server config (congestion control, PLI throttle, ports): https://github.com/livekit/livekit/blob/master/config-sample.yaml,
  https://docs.livekit.io/home/self-hosting/ports-firewall/
- LiveKit playout delay and adaptive stream: https://docs.livekit.io/robotics/media/performance/low-latency/playout-delay/,
  https://docs.livekit.io/reference/client-sdk-js/types/AdaptiveStreamSettings.html
- iOS hardware H.264 in libwebrtc: https://webrtc.googlesource.com/src.git/+/HEAD/sdk/objc/components/video_codec/RTCVideoEncoderH264.mm
- WebRTC stats (freezeCount, jitterBufferDelay, qualityLimitationReason): https://w3c.github.io/webrtc-stats/
- Apple: camera pixel formats and thermal / system pressure:
  https://developer.apple.com/documentation/technotes/tn3121-selecting-a-pixel-format-for-an-avcapturevideodataoutput,
  https://developer.apple.com/documentation/avfoundation/avcapturedevice/systempressurestate-swift.property
- MediaMTX (LL-HLS): https://mediamtx.org ; hls.js: https://github.com/video-dev/hls.js

## Round 4 (2026-12-01): sharper picture

The family's view was real 1080p but soft. Measured in the dashboard's browser (WebRTC `getStats`): 1080x1920
decoded, 26-30 fps, 3.3-3.7 Mbps; the camera captures 1920x1080 (`.hd1920x1080`), so nothing was upscaled.
Two causes: the encoder settled near the old 2 Mbps floor and dropped fine detail (indoor sensor noise eats
bits), and indoor auto exposure went up to 1/30 s, so a moving hand smeared each frame. Now: 4-8 Mbps with a
4 Mbps floor, and the shutter is capped at 1/60 s (more ISO grain, less motion blur).
