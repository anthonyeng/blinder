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
    PIPE --> ENC["VideoToolbox H.264<br/>simulcast 1080p / 720p / 360p"]
    PIPE --> DET["Item detector (YOLO11m)<br/>≤ 5 / s"]
  end
  ENC -- "WebRTC (UDP 7882, TCP 7881 fallback)" --> SFU["LiveKit SFU<br/>(on the Mac)"]
  DET -- "data packets: detections, stats, stream" --> SFU
  SFU -- "WebRTC, top layer" --> DASH["Dashboard /live<br/>video + detection boxes"]
  SFU -- "WebRTC" --> ING["Ingest (≤ 1 fps)<br/>search / OCR"]
  SFU -- "WebRTC" --> BR["HLS bridge<br/>(≤ 15 fps, Mac H.264)"]
  BR -- "RTSP 127.0.0.1:8554" --> MTX["MediaMTX<br/>LL-HLS, 60 s window"]
  MTX -- "127.0.0.1:8888" --> API["API /api/live/hls/&lt;account&gt;/…<br/>(admin only)"]
  API -- "LL-HLS (hls.js)" --> DASH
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

**Why we kept LiveKit.** The measurements below put the problems on the phone (heat, encoder
rate) and in the client code (no reconnect), not in the SFU: the browser → SFU round trip is 0–1
ms on the Mac and the SFU adds no measurable delay. MediaMTX WHIP/WHEP or direct WebRTC would
use the same libwebrtc encoder and bandwidth estimator, and would have meant rebuilding the
detection data channel, the ingest subscriber and the per-account token checks the night before
the deadline. LiveKit already gives simulcast, dynacast and data packets.

**Per-account privacy is unchanged.** Phones get publish-only LiveKit tokens; only the dashboard
(admin session) gets a subscribe token. The HLS bridge packages a phone only if it is signed in to
an account that may use Blinder (the ingest's check, rechecked every 15 s), under that account's
own path `live/<user_id>`. MediaMTX listens on 127.0.0.1 only; the one way in is
`GET /api/live/hls/<user_id>/<file>`, admin only (phones get 401), with strict file names. Every
frame is face-blurred on the phone before it is encoded.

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

## What changed, and why

| Change | Where | Why |
|---|---|---|
| **One 1080x1920 layer**, hardware H.264, 2–6 Mbps, **2 Mbps floor** (`minBitrateBps`), `maintainFramerate` | `Streaming/LiveKitPublisher.swift` | Round 2: simulcast kept the 1080p layer off on this Wi-Fi (see above). Congestion lowers resolution, not fps. |
| No auto-lock while live (`isIdleTimerDisabled`) | same | Auto-lock backgrounded the app and stopped the stream. |
| Camera **1920x1080** (was 1280x720) | `Camera/CameraController.swift` | Full HD live view. Vision / Core ML downscale internally; the Metal quick filter samples every 3rd pixel at 1080p so its sharpness thresholds keep their 720p calibration. |
| Connect retries 3x (0.5 s, 1 s); on an unexpected disconnect: **reconnect with a fresh token**, back-off 0.25 s → 5 s, republish the same track | `LiveKitPublisher.swift` | Fixes "no connection" after a Wi-Fi blip or a server restart. |
| A `stream` data packet each second: each layer's size, fps, kbps, target; `qualityLimitationReason`; encoder; uplink RTT; bandwidth estimate | `Streaming/UplinkStats.swift` | The phone's side was invisible; now "bandwidth or CPU?" is measurable. |
| Metal quick filter only as often as the keep policy can use it (15/s, 8 hot) | `Pipeline/FramePipeline.swift` | Halves that GPU work; the live frames in between reuse the last scores. Face blur still runs on every frame (privacy, fail-closed). |
| Hot phone still drops to 15 fps (`serious`) | unchanged | Smooth beats sharp when the phone must cool down. |
| Dashboard asks for the **HIGH layer**; no `adaptiveStream` | `components/live/live-video.tsx` | adaptiveStream picked the layer from the player's CSS size (it gave this stage the 360p layer on a 1x screen) and paused background tabs (a keyframe wait on return). The SFU's congestion control still drops to a lower layer on a bad link. |
| Dashboard retries after 1 s (was 4–8 s); a health chip: resolution, fps, browser delay | same | Faster recovery; the user can see the stream's state. |
| `playoutDelay 0` kept | same | It is a hint (no extra minimum), not "no smoothing": Chrome's adaptive buffer still absorbs Wi-Fi jitter. |
| LiveKit: `congestion_control.allow_pause: false`, PLI throttle 300 ms (was 0.5–1 s) | `infra/livekit/livekit.yaml` | Never pause a viewer's video (drop a layer instead); recover from a lost packet faster. |
| LL-HLS second output: MediaMTX + bridge + admin-only API route + hls.js | `infra/mediamtx/`, `server/blinder/ingest/hls_bridge.py`, `api/routes/streaming.py`, `components/live/hls-player.tsx` | Replay of the last minute; backup player when WebRTC fails. |

## Before / after

Same method each time (60 s, real `/live` page, phone streaming from the Blinder main screen).
"Delay" = the browser's jitter buffer + decode; the glass-to-glass estimate adds one camera frame,
the phone's encode time, half the uplink RTT and one display frame.

| | Before (1 layer 720p) | After, 720p top layer | After, **1080p** top layer |
|---|---|---|---|
| Phone thermal state | serious | fair | nominal → fair |
| Received resolution | 720x1280 | 720x1280 | **1080x1920** (from ~20 s; 360p → 720p while the bandwidth estimate ramps) |
| Received fps | 14.9 | 29.8 | 28.0 (29.5 from 25 s on) |
| Bitrate received | 114 kbps | 1.57 Mbps | 1.95 Mbps avg, 2.5 Mbps steady, climbing (estimate reached 9 Mbps) |
| Freezes / minute (total) | 2 (0.5 s) | 2 (0.8 s), one while joining, one at a layer switch | 2 (0.4 s), both while stepping up to 1080p; 0 after 35 s |
| Frame gap p50 / p99 | 67 / 150 ms | 33 / – ms | 33 / 100 ms |
| Jitter buffer (avg) | 41 ms, growing 6 → 89 | 24 ms, flat ~30 | 60 ms (113 → 45, falling) |
| Packet loss after repair | 0 % | 0 % | 0 % |
| Detection packets | 0 / s (off: hot) | 4.5 / s | 4.3 / s |
| Detection: capture → on the dashboard | – | ~150 ms (incl. YOLO) | ~150 ms (incl. YOLO) |
| Glass-to-glass estimate | ~130 ms + phone pipeline | ~120 ms | ~160 ms |
| Time to first frame | 1.25 s | 1.16 s | 1.64 s |
| Reconnect after a LiveKit restart | never (manual restart) | automatic | automatic |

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

## How to test

1. Open Blinder on the phone (main screen streams). On the laptop, open
   http://localhost:3000/live. The chip at the bottom right shows e.g.
   `Full HD 1080p · 30 fps · 40 ms`.
2. Walk around: the picture should stay fluid; on bad Wi-Fi it may drop to 720p/360p for a
   moment instead of freezing.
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
