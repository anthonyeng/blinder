# Blinder — iPhone app

Native iOS 26 app (Swift 6, SwiftUI, strict concurrency). It films, filters and anonymises
frames **on the phone**, streams them to the Blinder server, listens to the user's question,
and speaks the answer.

## Run it

| | Simulator | Real iPhone |
|---|---|---|
| Build & tests | `./scripts/test.sh` (unit + UI tests) | — |
| App | `./scripts/build.sh`, then run from Xcode | needs a team ID (below) |
| Camera, LiveKit stream, speech, door model | no camera in the simulator | yes |

Requirements: Xcode 26+ (built and tested with Xcode 27.0), `brew install xcodegen swiftlint`,
and the Metal toolchain (`xcodebuild -downloadComponent MetalToolchain`, asked for on first build).

### On a real iPhone

1. `cp Config/Local.xcconfig.example Config/Local.xcconfig` and fill in your Apple team ID
   (Xcode → Settings → Accounts), a bundle ID that is yours (`BLINDER_BUNDLE_ID`), and the
   server's address on your Wi-Fi (`BLINDER_SERVER_URL`, the Mac's LAN IP and port 8000).
   Sign in with Apple only works when the server's `APPLE_AUDIENCE` is that same bundle ID.
2. `xcodegen generate`, open `Blinder.xcodeproj`, pick your iPhone, Run.
3. The iPhone and the Mac running the server must be on the **same Wi-Fi** (or both on Tailscale).
4. The app shows the safety notice, then asks you to **sign in**: Sign in with Apple, or an
   email and password (Sign in, or Create an account). Each account only ever hears answers
   from its own camera. If the Mac's address changed, type the new one under **Advanced →
   Server address** on that screen (or later in Settings) — no rebuild needed.
5. Then the big **Ask** button. Tap, ask, tap again — or hold while you speak. With
   VoiceOver, double-tap the button or use the two-finger double tap (magic tap) anywhere.
6. Settings → **Account** shows who is signed in, **Sign out**, and **Delete account**
   (deletes the account's frames, questions and phones on the server — Apple requires it).

`scripts/build.sh --device` compiles for a real iPhone without signing. It is the only way to
compile-check the Metal 4 code: the simulator SDK does not contain the Metal 4 API.

## What happens to a camera frame (Pipeline/FramePipeline.swift)

```
camera 30 fps (AVFoundation, 720x1280 portrait, BGRA)
  → Metal quick filter: sharpness, brightness, "is this new"     Filters/QuickFilter.metal
  → keep policy: drop blurry + repeated, ≥ 5 fps, ≤ 15 fps         Filters/FrameScores.swift (D2)
  → Vision face detection — if it fails, the frame is dropped      Privacy/FaceBlurrer.swift (rule 4)
  → Core Image: brighten dark frames, sharpen soft ones, blur faces
  → render into a fresh buffer (the raw camera buffer never leaves)
  → LiveKit buffer track "camera" (WebRTC, hardware H.264)        Streaming/LiveKitPublisher.swift (D1)
    or POST /api/frames once a second in lite mode
  → walk recorder (VideoToolbox HEVC .mov, test mode)             Recording/WalkRecorder.swift
  → door detector (Core ML on the Neural Engine, 5 checks/s)       Warnings/
```

## Asking (Ask/, Speech/)

1. **Speech to text, on the phone** (D7): iOS 26 `SpeechAnalyzer` + `SpeechTranscriber`; else
   `SFSpeechRecognizer` with on-device recognition required; only if the phone cannot
   transcribe the language, the recorded question goes to `POST /api/stt`.
2. `POST /api/ask` streams NDJSON events (`docs/API.md`): `meta`, `text`, `audio`,
   `tts_unavailable`, `error`, `done`.
3. **Speaking** (`AnswerPlayback`): ElevenLabs PCM from the server is played as it arrives. The
   phone's own voice (AVSpeechSynthesizer) takes over when the server has no voice
   (`meta.tts == false`), when no audio arrives within 1.2 s, or after `tts_unavailable`
   (it waits for the audio already received to finish, then speaks the remaining sentences).
4. Every sentence the phone speaks passes the **SafetyFilter** again (rule 1). If everything is
   removed, it says "I'm not sure" instead of nothing.
5. The phone reports `speech_end_to_first_audio_ms` to `POST /api/questions/{id}/client-timing`
   for the latency report.

## Folders (who explains what in the oral exam)

| Folder | What it does |
|---|---|
| `App/` | Entry point, `AppModel` (composition root, sign-in state), settings (UserDefaults), account token (Keychain), languages, fixed phrases |
| `Camera/` | `CameraController`: the capture session, on its own queue |
| `Filters/` | `QuickFilter.metal` kernels, `MetalQuickFilter` (Metal 4 encoder + Metal 3 fallback), `KeepPolicy`, `ImageEnhancer` |
| `Privacy/` | `FaceBlurrer`: Vision face **rectangles** only → pixellate + blur; fail closed |
| `Pipeline/` | `FramePipeline` actor (runs on the camera's queue), `StreamController` (start/stop, outputs) |
| `Streaming/` | LiveKit publishing and the once-per-second `stats` packet |
| `Recording/` | Test-set recorder: VideoToolbox HEVC + sidecar JSON with per-frame timestamps and scores |
| `Speech/` | Microphone, the three speech-to-text engines, PCM player, the offline voice |
| `Ask/` | API client and contract types, NDJSON parsing, `AskCoordinator`, `AnswerPlayback` |
| `Safety/` | `SafetyFilter` — same word lists and test cases as the server (`shared/`) |
| `Warnings/` | `DoorDetector` (Core ML), `DoorAlertPolicy` (4 frames in a row, centred, close, 10 s cooldown), haptics |
| `Intents/` | Siri: "Open Blinder", "Ask Blinder" (Siri then asks "What's your question?" — D6) |
| `Account/` | Sign in with Apple (nonce + SHA-256), the email form's checks and messages, the phone's model name |
| `UI/` | SwiftUI screens: disclaimer, sign in / create account, main (Ask button), settings |
| `Resources/` | String catalogs (en/fr/ar), assets, and the door model `DoorYOLO.mlpackage` once added |

The phrases ("I'm not sure", "Door ahead", the disclaimer) and the "safe" word lists are not
copied into the app: `project.yml` bundles `../shared/phrases.json` and
`../shared/safety_terms.json`, the same files the server reads.

## Design rules we kept

- **Accessibility first**: the main screen is three elements for VoiceOver; every control has
  a label and hint; Dynamic Type everywhere (no fixed text sizes); touch targets ≥ 60 pt; high
  contrast (black on yellow, ~13:1); Arabic switches the layout to right-to-left.
- **Privacy**: faces blurred before any frame leaves the phone (stream, upload, recording); no
  face recognition anywhere; the app holds no Anthropic or ElevenLabs key — only its own
  revocable token for its account, from signing in (kept in the Keychain). A refused token
  (signed out from the dashboard, password reset, account deleted or disabled) brings the
  app back to its sign-in screen and says why.
- **Concurrency**: the app module is main-actor by default; the camera pipeline is an actor
  whose executor *is* the camera's dispatch queue, so frames enter it synchronously.

## Tests

`./scripts/test.sh` runs XCTest on a simulator (it picks one that is not already booted):

- `SafetyFilterTests`: every case in `shared/safety_cases.json` (shared with the server), the
  fixed phrases are never blocked, French accents, Arabic normalisation, `\w` word boundaries.
- `KeepPolicyTests`: 5 fps floor on a static scene, 15 fps cap, thermal throttle.
- `MetalQuickFilterTests`: the real kernels on synthetic images (flat, checkerboard, ramp, novelty).
- `AskStreamTests`: NDJSON events incl. `tts_unavailable`, chunked delivery through a stubbed
  `URLProtocol`, retry before streaming, server error details, multipart bodies.
- `AnswerPlaybackTests`: server audio vs phone voice, the mid-answer handover, the 1.2 s
  fallback, blocked sentences → "not sure", silent mode for Siri.
- `PCM16DecoderTests`, `DoorAlertPolicyTests`, `FaceBlurrerTests`, `StreamStatsCollectorTests`,
  `LocalizationTests` (every catalog entry and every UI literal has fr + ar).
- `AccountTests`: the Apple nonce and its SHA-256, the email form's checks and messages (en/fr/ar),
  the model name, and every account call through the stubbed network (paths, JSON bodies, no token
  on sign-in, 401/403/409; a wrong password never signs anyone out).
- `AccountFlowTests`: signed out → signed in → signed out, sign-out without a server, deletion
  (and a failed deletion staying signed in), a refused or disabled token, the server address setting.
- UI tests: the notice is the first screen, mentions the white cane, has a ≥ 60 pt button, and
  follows the language setting; then a signed-out phone gets Sign in with Apple and the email
  form, and a bad email is caught on the phone.

Lint: `swiftlint --strict` from this folder.

## Only on a real device

Camera capture, the Metal 4 code path, Vision face detection on real faces, LiveKit/WebRTC
streaming, on-device speech recognition per language (Arabic availability included), the
door model on the Neural Engine, haptics, Siri, Sign in with Apple (needs an Apple ID on the
phone), and the latency numbers.
