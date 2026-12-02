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
camera 30 fps (AVFoundation, 1080x1920 portrait, BGRA, shutter ≤ 1/60 s)   Camera/CameraController.swift
  → Metal quick filter: sharpness, brightness, "is this new"     Filters/QuickFilter.metal
  → Vision face detection — if it fails, the frame is dropped      Privacy/FaceBlurrer.swift (rule 4)
  → Core Image: brighten dark frames, sharpen soft ones, blur faces
  → render into a fresh buffer (the raw camera buffer never leaves)
  → LiveKit buffer track "camera": EVERY frame, 30 fps (15 when hot),
    one 1080p layer, H.264 4–8 Mbps                                Streaming/LiveKitPublisher.swift (D1)
    or POST /api/frames once a second in lite mode
  → keep policy (blurry / repeated frames skip ANALYSIS only)      Filters/FrameScores.swift (D2)
  → walk recorder (VideoToolbox HEVC .mov, test mode)             Recording/WalkRecorder.swift
  → door detector (Core ML on the Neural Engine, 5 checks/s)       Warnings/
  → item detector, on its own queue (skips frames while busy)      Detection/
      YOLO11m (8-bit) ~5/s → COCO items with boxes
      slow frames ~2/s: Everyday (80 classes) + YOLOE-Blinder (1,360 names),
        each class kept from its owner model (detector_routing.json)
      Apple Vision scene labels + signs, MobileCLIP-S0 focus items ~2/s
  → danger monitor: fall, vehicle closing in, stairs, not moving, SOS   Safety/
      → LiveKit data packet "detections" + boxes on the camera card
```

## Item detection (Detection/)

Core ML models from models/apple-detection and models/everyday (READMEs there: licences, sizes, results).
Three box detectors, each kept for the classes it does best (`DetectorRouting`, `Resources/detector_routing.json`,
chosen on validation photos by models/everyday/routing.py: YOLO11 owns 28 of the 80 everyday classes, Everyday 38,
YOLOE 14): **YOLO11m** (COCO, every detection frame), **Everyday** (YOLOv8m pre-trained on Open Images, cut to 80
everyday classes: doors, stairs, windows…) and **YOLOE-Blinder** (1,360 names for the long tail) on the slower frames.
A YOLOE name for a class it owns also renames the same object's box from another model ("wallet" over YOLO11's
"cell phone"). Apple Vision adds scene labels and reads signs; **MobileCLIP-S0** compares the whole frame with the
precomputed text embeddings of the current **focus** items (`VocabularyEmbeddings.bin` — the phone never tokenizes).
The focus list comes from `GET /api/vocabulary` every 10 s while streaming, or `default_focus` of the bundled
`shared/vocabulary.json`. Each result goes out as a LiveKit data packet on topic `detections` (≤ 5/s, the contract's
exact JSON) and is drawn on the phone's camera card. Heat ladder: a warm phone ("fair") switches Everyday off, then
("serious") YOLOE too; YOLO11, MobileCLIP and the door warnings keep running. Settings → Status shows the measured rates. MobileCLIP's licence is research-only:
replace it before any commercial use.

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

### Offline descriptions (Ask/Offline/)

When the server can't be reached, the phone answers by itself: Apple's **FastVLM-0.5B**
(CVPR 2025) describes the latest analysed camera frame (faces already blurred) on the GPU with
**MLX Swift** (`mlx-swift-lm` 3.33.0, whose MLXVLM has FastVLM built in; `swift-transformers`
for the tokenizer). `OfflineFallback` decides when: no network or "Always describe on the phone"
→ straight to the phone; `URLError` "can't connect / timed out / offline", a 502–504 from a
tunnel, or the server's `llm_unavailable` error → the phone answers instead of the apology.
Refused tokens and an ended plan keep their own messages. The weights (1.25 GB, the MLX
conversion `mlx-community/FastVLM-0.5B-bf16`, pinned revision) are not bundled: Settings →
Offline descriptions downloads them once into Application Support (excluded from backups).
FastVLM answers in English; for French and Arabic the phone translates with Apple's on-device
Translation framework when the language is installed (button in the same section), otherwise
it says so and speaks the English. The answer passes the SafetyFilter like any other. MLX needs
a real GPU: in the simulator the section says "Not available".

At load the language model is quantized to 8 bits (the vision encoder stays bf16): same
descriptions as bf16 on our test photos, 0.8 GB resident instead of 1.25 GB, 1.8 GB peak while
encoding an image. Measured on a MacBook (M5) with the same Swift code, one 720x1280 frame:
first word 0.26–0.30 s, whole answer (30–50 tokens) 0.47–0.57 s, loading 0.9 s; the very first
run compiles the GPU kernels (about 6 s), so the phone warms the model up as soon as it goes
offline. An iPhone 15 (A16) should be several times slower.

## Family link and remote switches (Family/)

The phone's side of the family panel and of Blinder support's remote switches
(contract: `.run/contracts/family-admin-contract.md`, the `/api/device/*` routes, device token).
It runs only while Blinder is signed in and in the foreground (`AppModel.startSession` /
`stopSession`); one 1-second tick in `FamilyLink` drives everything below.

| What | How |
|---|---|
| **Status** (`DeviceStatusReporter`) | `POST /api/device/status` every 60 s, and within a second when the camera or the live video starts/stops or the battery crosses 20 % / 10 % (either way). Battery (`UIDevice` monitoring, `null` when unknown), `ProcessInfo` thermal state, `NWPathMonitor` (wifi / cellular / wired / none; behind a VPN the interfaces it can use decide), app version `"1.0 (1)"`. `camera_on` = the stream runs; `streaming` = live video over LiveKit (false in lite mode). |
| **Location** (`LocationSharer`, `LocationOutbox`) | Only with Settings → Family → "Share my location with my family" on (`feature.locationSharing`, default **off**). CoreLocation When In Use, never in the background; a fix every 60 s or after 50 m, whichever first (`LocationThrottle`; standing still, the updates are restarted once a minute for a fresh fix), fixes worse than 150 m dropped. `POST /api/device/location` with every point waiting, oldest first; up to 20 kept while offline (the oldest go first); turning the switch off forgets what was not sent. |
| **Asked once** | At the first session after this update a full-screen question, "Share your location with your family?", top half = share, bottom half = not now, said aloud (VoiceOver reads it instead). It waits until the danger alerts' own permission question is done and Blinder has been quiet for 3 s. |
| **Messages** (`FamilyMessenger`) | `GET /api/device/messages` every 5 s while `feature.familyMessages` is on (default **on**). Each message: a chime (a WAV made in code), "Message from Nadia:" in Blinder's language, the text in the voice of the language it was written in, then `POST …/{id}/spoken`; after the last one, "To answer, tap Ask and say: reply, then your message." |
| **Who speaks first** | Messages have their own `LocalVoice` instance (same voice, speed and "safe" filter). One starts only after 1.5 s without an answer/question (`AskCoordinator.phase`), an SOS or "Are you OK?" (`DangerMonitor.phase`) or anything on the main voice (door, car, stairs warnings). If one of those starts mid-message, the message stops within 0.1 s and is read again from the start later. Sentences the "safe" filter removes are not read (the text stays on screen, and Blinder says some words were left out). |
| **Reply** (`ReplyIntent`, `FamilyReplyFlow`) | Through the Ask button: an utterance that *starts* with "Reply / Respond", "Réponds / Répondre", "رد / أجب" within an hour of a family message is intercepted after the SOS check (`AskCoordinator.intercept`), like an SOS, and never reaches Claude ("how do I reply?" still does). "Reply, I'm coming" sends at once; "Reply" alone (or the Reply button on the Family messages screen) says "Say your reply." and records with the Ask button's speech-to-text, ending 2 s after the words stop (or Send). Then "Sending: …" and `POST /api/device/messages/reply` with `in_reply_to`, retried on a lost connection. The person's words are sent as said; only the read-back passes the "safe" filter. |
| **Family messages screen** | Settings → Family → Family messages, and a "Messages / New: 2" button under the status on the main screen once the family has written. Newest first, one VoiceOver element per message with a "Read aloud" action, a 60 pt Reply button. Kept on the phone (last 30), forgotten at sign-out. |
| **Remote switches** (`RemoteSwitches`, `FeatureSwitchBoard`) | `GET /api/device/features` at start and every 60 s. For a key the server says `false`: `feature.<key>` is forced to `false` and the person's own value is kept in `feature.<key>.ownValue` (absent if they never chose); when the server says `true` or leaves the key out, the own value comes back (or the key is removed, so the feature's default applies). The forced list is `featureSwitches.forcedBySupport`. A `true` written while forced is forced back at once (`UserDefaults.didChangeNotification`) and becomes the own value. Works for any key, also features not in this build. |

**For every feature switch:** read `UserDefaults` Bool `feature.<key>` (the contract's keys), and in
Settings use `FeatureToggle(key: "depth", defaultOn: true) { Text("…") }` (Family/FamilyViews.swift):
it shows a forced switch off and disabled with "Turned off by Blinder support". Settings also lists
every forced feature without a switch of its own under "Turned off by Blinder support".

Strings: `Family/Family.xcstrings` (EN/FR/AR), its own table so the feature never touches
`Localizable.xcstrings`; views use `Text("…", tableName: "Family")`, code uses `FamilyText.string`.
The location permission text (Info.plist, EN/FR/AR) now names both uses.

## Apple Watch (BlinderWatch/, BlinderWatchWidgets/, Shared/, Watch/)

The watch is a remote for the phone, not a second client: it has no camera, no account and
never talks to the server. The two apps speak WatchConnectivity (`Shared/WatchMessages.swift`,
compiled into both).

| On the watch | What happens |
|---|---|
| Tap the big **Ask** button (or the magic tap, Double Tap on Series 9 / Ultra 2 and newer, or an AssistiveTouch clench), speak, tap again | The watch records AAC 16 kHz mono (max 12 s) and sends it to the phone as message data (file transfer if it is long or the phone is asleep). The phone transcribes it with the same three engines as live listening (`Speech/RecordedQuestion.swift`), asks as usual, and **speaks the answer on the phone / AirPods**. The watch taps the wrist when the answer starts and shows its text. |
| "Hey Siri, ask Blinder" on the watch | Siri asks "What's your question?", the text goes to the phone, the answer comes back and Siri reads it on the watch; the phone stays quiet. |
| Door ahead | The phone forwards its door warning (a centred door estimated within 2 m, from the door model or the item detectors' "door" boxes; the phone says "Door, 2 meters ahead."): three strong taps on the wrist and a yellow "Door ahead" screen. An extended runtime session keeps this working for up to an hour with the wrist down. |
| Quick questions | Three buttons under Ask: "What's in front of me?", "What does the sign say?", "What have I just passed?" (worded so the server's time words read them right in EN/FR/AR). One tap, no speaking; the phone speaks the answer. |
| What's around | Turn the Digital Crown through what the camera detects right now ("person, ahead, close"), a tick per item; VoiceOver reads each one (swipe up/down with VoiceOver on). The phone sends the list from its detection packets (`Watch/ObjectAlertPolicy.swift` → `AroundList`), names already through the "safe" filter. |
| Wrist alerts | Besides doors: people, vehicles, bikes and scooters, steps and stairs, poles, obstacles, near and centred in 3 packets in a row (8 s cooldown each). Near is the estimated distance where the real size is known (`Detection/Distance.swift`, pinhole: vehicles 4 m, bikes and scooters 2.5 m, people 2 m) and the box size for the rest, each with its own tap pattern and a banner. Chosen in the watch's Settings; people are off at first (a busy street would tap all the time). The phone doesn't speak these, the watch announces them to VoiceOver. |
| Settings | Repeat the last answer (on the phone), language and door warnings (changed on the phone), wrist alerts, the iPhone's battery. |
| Complication | Camera live / starting / off / stopped, or "No news from your iPhone" after 2 minutes of silence. Tapping it opens the Ask button. |

The phone side is `Watch/WatchLink.swift`: it sends the phone's status every time it changes
(and every 30 s), takes questions from the watch and forwards door warnings. Every watch
sentence is in `Shared/WatchText.swift` (EN/FR/AR, following the phone's language) and is
checked against the "safe" word lists in `BlinderTests/WatchTests.swift`; answers arrive
already filtered by the phone.

Bundle IDs: the watch app is `$(BLINDER_BUNDLE_ID).watchkitapp`, the complication
`.watchkitapp.complications`; both share the App Group `group.$(BLINDER_BUNDLE_ID)`.
The watch app is built and embedded with the phone app; installing the phone app on an
iPhone paired with a watch (Developer Mode on) installs it on the watch too.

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
| `Ask/` | API client and contract types, NDJSON parsing, `AskCoordinator`, `AnswerPlayback`; `Offline/`: FastVLM on the phone when the server is unreachable |
| `Safety/` | `SafetyFilter` — same word lists and test cases as the server (`shared/`) |
| `Warnings/` | `DoorDetector` (Core ML), `DoorAlertPolicy` (within 2 m by the box against a door's real size, centred, 3 frames in a row, 10 s cooldown), haptics |
| `Detection/` | Item detection: `ItemDetector` (YOLO11 + Everyday + YOLOE with `DetectorRouting`, Apple Vision, MobileCLIP), vocabulary, text embeddings, `ClipMatcher`, the `detections` packet |
| `Safety/` | Danger alerts to the family (`DangerMonitor`: SOS, fall, vehicle closing in, not moving; outbox with retries), spoken car / stairs warnings |
| `Watch/` | `WatchLink`: the phone's side of the Apple Watch app (status, questions from the wrist, door warnings) |
| `Family/` | The family panel's phone side: status, location sharing, family messages read aloud and the voice reply, Blinder support's remote switches (`FeatureToggle`), its own string catalog |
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
- `ItemDetectionTests`: vocabulary + embeddings agree, YOLO label mapping, focus fallback, the
  packet's exact JSON (`box: null` kept), grid and Vision-region math, the aspect-fill overlay,
  MobileCLIP matching and selection, and the real models on a real room photo (chairs + a door).
- `CameraCardTests`: the camera card's badge and its translations.
- `FamilyLinkTests`: the status payload (exact keys, `null` battery) and when it is sent (60 s, camera/live video,
  20 % / 10 %, 15 s after a failure, 5 min after a 404), location thresholds (60 s / 50 m), batching (20 newest,
  oldest first, kept offline, dropped when refused or switched off), every `/api/device/*` call through the stubbed
  network, and the remote switches (force, own value kept, restore on true or missing, absent stays absent,
  `true` written while forced, odd keys, survives a restart).
- `FamilyMessageTests`: the queue and the 1.5 s quiet gate, messages read in order with the chime and the hint,
  waiting over a warning, cut off and read again, the message's own voice, filtered words; "Reply …" in EN/FR/AR
  and the questions that must still reach Claude; the reply flow (read back, `in_reply_to`, silence, Send, nothing
  heard, retries, the person's words sent as said); the reply window; the Family catalog (fr + ar, never "safe",
  every literal in it) and the location permission text.
- UI tests: the notice is the first screen, mentions the white cane, has a ≥ 60 pt button, and
  follows the language setting; then a signed-out phone gets Sign in with Apple and the email
  form, and a bad email is caught on the phone.

Lint: `swiftlint --strict` from this folder.

## Only on a real device

Camera capture, the Metal 4 code path, Vision face detection on real faces, LiveKit/WebRTC
streaming, on-device speech recognition per language (Arabic availability included), the
door model on the Neural Engine, haptics, Siri, Sign in with Apple (needs an Apple ID on the
phone), the Apple Watch link (watch recording, wrist haptics, the complication), location sharing
(real fixes, the 50 m trigger), family messages heard over a running camera and the voice reply,
and the latency numbers.
