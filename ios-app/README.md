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
    or POST /api/frames once a second in lite mode; with "livekit+http" (Render + LiveKit Cloud)
    both: the video to LiveKit AND the kept frames to POST /api/frames at max_kept_fps,
    independently (LiveKit down: uploads go on, LiveKit retries)    Pipeline/StreamController.swift
  → keep policy (blurry / repeated frames skip ANALYSIS only)      Filters/FrameScores.swift (D2)
  → walk recorder (VideoToolbox HEVC .mov, test mode)             Recording/WalkRecorder.swift
  → door detector (Core ML on the Neural Engine, 5 checks/s)       Warnings/
  → item detector, on its own queue (skips frames while busy)      Detection/
      YOLO11m (8-bit) ~5/s → COCO items with boxes
      slow frames ~2/s: Everyday (80 classes) + YOLOE-Blinder (1,360 names),
        each class kept from its owner model (detector_routing.json)
      Apple Vision scene labels + signs, MobileCLIP-S0 focus items ~2/s
      Depth Anything V2 Small on the slow frames, ≤ 2.5/s, only when cool  Depth/ (feature.depth)
  → danger monitor: fall, vehicle closing in, stairs, not moving, SOS   Safety/
  → on request: the sharpest frame of a 0.5–1 s burst                   NativeVision/FrameBurst.swift
      ("Read this", "What am I pointing at?")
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

## Sound alerts (Sound/) and finding things by sound (Finder/)

Two on-device audio features, wired in one place (`App/NativeAudio.swift`). Each has its own switch in
Settings, stored as the UserDefaults Bools **`feature.soundAlerts`** and **`feature.objectFinder`** (the remote
feature switches' names) and read at every use, so turning one off applies within a quarter of a second.

**Sound alerts.** While the camera runs, Apple's built-in sound classifier (SoundAnalysis,
`SNClassifySoundRequest(classifierIdentifier: .version1)`, 303 classes, on the phone, nothing downloaded) listens
through its own AVAudioEngine tap (`SoundListener`: 1.5 s windows, half overlapping; not overlapping when the phone
is hot). `SoundCatalog` maps the classes that matter to ten kinds: **warning sounds** (siren, car horn, smoke alarm,
vehicle reversing, glass breaking, bicycle bell) and **everyday sounds** (someone knocking, doorbell, dog barking, baby
crying), each switchable; speech, singing and music are never told. `SoundAlertPolicy` alerts when a kind's
confidence reaches its threshold in 2–3 windows in a row, with a cooldown per kind (15–60 s). An alert taps the
phone and the Apple Watch at once (`WatchMessage.soundHeard`), but its words ("Siren.") wait until Blinder is not
listening, thinking, answering, in a danger check-in or saying another warning — never over an answer (a warning
sound waits up to 20 s, an everyday one 8 s). Windows heard while the phone talks or beeps on its own speaker are
thrown away, so its own voice triggers nothing.

- **The microphone**: questions always win. Every `MicrophoneCapture` (the Ask button, "I'm OK" after a fall) tells
  `MicrophoneSharing` right before its engine starts, and the listener stops synchronously; it starts again once no
  question is recorded. Siri or a route change stops the listening engine, the next check (4 per second) starts a
  fresh one. LiveKit publishes no audio and does not touch the session (`LiveKitPublisher`).
- **"What did I just hear?"** (EN/FR/AR, whole utterance like the SOS phrases, `SoundQuestion`) is answered on the
  phone from `SoundLog`: the last 10 minutes of labels, times and confidences, in memory only — never audio.
  "I heard a siren, just now. Before that, someone knocking, about 4 minutes ago." Only weak hints: "I'm not sure.
  It may have been…". Nothing: "I didn't hear anything I recognise."

**Finding a thing with 3D sound.** "Find my cup", "Trouve ma tasse", "أين الكوب" (a request word, then only fillers
and a thing's name, `FinderIntent`) start the finder for anything a box detector can name (`FinderLexicon`: the
vocabulary's EN/FR/AR names plus the server lexicon's other words, Arabic article, clitics and possessives, plurals;
detector aliases such as YOLOE's `mug` count as `cup`). Memory questions in the past tense ("Where did I leave my
keys?", "أين تركت مفاتيحي؟") don't match and still go to the server.

- **Bearing** (`FinderGeometry`): azimuth `atan((x − 0.5) · 2 · tan(hFOV/2))` from the box centre and the camera's
  field of view (`CameraOptics`), elevation the same vertically. **Distance**: the watch alerts' pinhole estimate
  (`Distance.metres`) with a real size when known (cup, bottle, phone, door…), else the box's size.
- **Sound** (`SpatialTone`): a 70 ms beep on an `AVAudioEnvironmentNode` (HRTF on headphones, `.auto` rendering),
  placed at the bearing on a 1 m sphere, every 1.2 s far away down to 0.15 s right there, a fifth higher when the thing
  is straight ahead (a cue that also works on the phone's speaker), and a haptic tick when it comes to the centre.
  AirPods in hands-free mode only play mono, so the finder asks for stereo Bluetooth (A2DP) while it runs and gives
  the session's options back once Blinder is quiet.
- **Head tracking** (`HeadTracker`): with AirPods that track the head (`CMHeadphoneMotionManager`), the phone's and
  the AirPods' rotation rates about "up" (−gravity) are integrated from the start; their difference turns the sound,
  so it stays on the thing when only the head turns. Without them: plain HRTF / stereo.
- **Rules** (`FinderStateMachine`): not seen after 3 s → "I don't see a cup yet. Turn slowly."; not seen for 10 s →
  the server's memory search ("Have you seen the cup earlier? Where was it?") and its answer is spoken; close and
  centred in 3 sightings in a row → "Cup, in front of you, close." and it stops. "Stop" / "Arrête" / "توقف", the magic
  tap or the Stop button on the main screen end it; warnings (door, car, stairs, sounds), questions and answers
  silence the tone first.
## Answers from the phone's own camera: colours, light, traffic lights (NativeVision/)

Four questions are answered on the phone by image processing alone (no model, no server), the way the
SOS phrases are caught: `AskCoordinator.intercept` gives every transcribed question to `DangerMonitor`
first, then to `NativeVision`; only a **whole-utterance** match (`NativeIntents`, EN/FR/AR incl. Levantine)
is taken, everything else ("What colour was the car I just passed?") still goes to the server.

| Question (examples) | How | Says |
|---|---|---|
| "What colour is this?" / "C'est de quelle couleur ?" / "ما لون هذا؟" (also "what colour is this shirt") | The **next raw camera frame** (before brightening; copied, analysed, dropped). Region: the detection box nearest the centre that covers it (a person's torso, not the face), else a centred square. White balance: if the brightest near-white surfaces share a warm/greenish tint (chroma 6–20, little spread), linear-light von Kries gains (80 %, 0.7–1.4) neutralise it; a blue tint is the sky, not a cast. ≤ 6,000 pixels → CIELAB, clipped highlights and near-black shadows left out (unless most of the region), **k-means k = 3** (k-means++, fixed seed). Names: a 25-entry table in EN/FR/AR (`ColorNames`): chroma < 9 → black/grey/white by L*, otherwise nearest reference with hue weighted fully and L*/C* by half; "light"/"dark" at ±14 L*. Under EV 3 (≈ 20 lux) → "I'm not sure". | "Dark blue, with some white." · "Bleu foncé, avec un peu de blanc." · "اللون أزرق داكن، مع قليل من الأبيض." |
| "Are the lights on?" / "Est-ce que la lumière est allumée ?" / "هل الضوء مضاء؟" | `LightMeter`: the frame's EXIF (ISO, shutter, f-number) → EV₁₀₀ = log₂(N²/t) − log₂(ISO/100), corrected by the picture's mean luminance (EV + log₂(linear/0.18), for when the 1/60 s cap and max ISO leave the picture dark). ≥ 5.5 bright, 2.5–5.5 dim, < 2.5 dark, < 0.5 with a black picture "very dark, or the camera is covered". ≥ 2 % clipped pixels in one third of the frame (and twice the others) → where the bright light is. Measured twice a second from the raw frame. | "The room is dim. There is some light, but not much. There is a bright light on your left." |
| "Light detector" / "Détecteur de lumière" / "كاشف الضوء", "stop" | A sine tone (`LightTone`, `AVAudioSourceNode`) from 160 Hz (EV ≤ 0) to 2,000 Hz (EV ≥ 14), exponential, following the middle of the frame 10 times a second; quiet while Blinder listens or speaks. The lightbulb button under Settings on the main screen starts/stops it too. | "Light detector on. The tone gets higher as the light gets brighter. Say stop to end." |
| "What does the light show?" / "Le feu est de quelle couleur ?" / "ما لون الإشارة؟" | YOLO11's COCO "traffic light" boxes (≈ 5/s): the biggest box is cropped from the very frame it was found on (`TrafficLightReader`): HSV lit pixels (bright, saturated or a white-hot core), hue votes red/amber/green (an over-exposed red lamp's deep-red halo votes red), one compact patch (sunlit leaves are not a lamp), red in the upper and green in the lower part of an upright housing, and the patch's shape: tall and gappy = a pedestrian **figure**, square and full = a round lamp. `TrafficLightTracker`: an answer only when **3 frames in a row** (within 2 s) agree; otherwise up to 1.5 s more, then "I'm not sure". | "The pedestrian light shows the green walking figure. Listen to the traffic before you cross." Never "safe", never "you can cross". |

Optional **"The light changed to green."** alert (red ⇄ green between two stable states of the same light,
amber skipped) — **off by default**. Settings → *Answers on the phone*: one switch each, stored as
UserDefaults Bools `feature.colors`, `feature.light`, `feature.pedestrianLight` (read when used, so a remote
switch takes effect at once; missing = on) and `nativeVision.lightChangeAlert` (off). The same section shows
**Light now** (`EV 6.2 · ISO 400 · 1/60 s`, refreshed every second), to check the light thresholds on the phone. Every sentence is in
`NativeVisionText` (EN/FR/AR) and is spoken through the phone's voice, which drops anything the "safe"
filter catches; with VoiceOver on it is announced instead. The pipeline hooks are two lines in
`FramePipeline` (`NativeVisionTap.shared.cameraFrame` / `.detections`).

## Live narration (Narration/) — walking mode

"Start narrating" / "Commence à décrire" / "ابدأ الوصف" (asked through the Ask button), or the
**Narrate** button above Ask, starts a mode that says only what **changed**, every few seconds, from
the detections that already run — **no extra model inference**:

- **New things** with their side (left / ahead / right from the box centre, or clock positions,
  11–1 o'clock being all the iPhone 15's camera sees) and a rough distance (`Detection/Distance.swift`,
  the pinhole estimate the watch alerts use, said in **steps** for people, doors, vehicles, bicycles; "close" for a
  big box of anything else): "Chair on your left, close." "Car ahead, about three steps."
- **People as counts and motion only**, never faces or who: "Two people ahead, one coming towards you."
  Coming closer = the person's box grew ≥ 1.3× within the last ~2 s (`NarrationMotion`).
- **New places** from Apple Vision's scene labels (supermarket, crosswalk, parking, elevator…), seen on
  two packets in a row: "You're entering a shop."
- **Repeats are suppressed** (`NarrationTracker`): boxes are joined into tracks from packet to packet,
  a thing must be seen twice before it is said, and a per-object memory (id + side, 15–45 s by
  verbosity) stops a thing the detector lost for a moment from being said again, unless it came two
  distance steps nearer. People have their own cooldowns, places once a minute.
- **Verbosity** (Settings → Live narration): *calm* (only what is within ~3 m, people coming towards
  you, new places; every 5 s), *normal* (every 3 s), *detailed* (far things, people moving away, signs
  read aloud; every 2 s).
- **It always gives way** (`Speech/SpeechPriority.swift`): narration is the lowest voice. It speaks
  only when nothing else does (no question being heard or answered, no danger flow, no photo being
  described: `NarrationGate`), is dropped rather than queued, and a door / car / stairs warning, an
  answer or an SOS line cuts its sentence off at once. After a warning it is quiet for 4 s and counts
  what is in view as already said.
- **Ending it**: "stop" / "arrête" / "توقف" (only while narrating; otherwise "stop" goes to the server
  as before), the button, or the magic tap (two-finger double tap) — which asks a question when
  narration is off.
- **On/off**: the `feature.narration` UserDefaults key (Settings → Live narration, and the family's
  remote switch), read at every packet: switching it off stops narration at once.

Sentences are in `NarrationText` (EN/FR/AR, Arabic dual and plural forms), not in the string
catalog, like the watch's `WatchText`; tests check all three languages and the "safe" filter.

## Describe a photo someone sent (Photos/)

Blind people get photos in WhatsApp. Three ways in, no extra app target:

1. **"Describe my last photo"** / "Décris ma dernière photo" / "صف آخر صورة": the newest image in the
   photo library (WhatsApp saves received photos there). The first time, Blinder says why it needs
   the library **before** iOS asks (full or limited access both work; read-only use;
   `NSPhotoLibraryUsageDescription` in EN/FR/AR).
2. **"Describe what I copied"** / "Décris ce que j'ai copié" / "صف ما نسخته": an image on the
   clipboard (WhatsApp → touch and hold the photo → Copy). iOS shows its "Allow Paste" prompt.
3. The **Describe a photo** button (PhotosPicker, no library permission needed). VoiceOver users also
   find "Describe my last photo" and "Describe what I copied" as actions on it.

The photo is shrunk to ≤ 1600 px and re-encoded from its pixels (`PhotoImage`: EXIF and GPS never
leave the phone), sent to `POST /api/describe` (docs/API.md), and the answer is played exactly like an
answer to a question: the route speaks `/api/ask`'s NDJSON, so `AnswerPlayback` plays the server's
voice first and the phone's voice as backup. Offline, server unreachable, a server without the
route yet (404), or Claude unavailable (`llm_unavailable` before any text): FastVLM describes it on the phone (`OfflineDescriber.describePhoto`,
the same `OfflineFallback` rules as questions). Nothing is stored on the server. On/off:
`feature.photoDescribe` (Settings → Photo descriptions, and the remote switch). A new question stops a
description being spoken (`AskCoordinator.onInterrupt`).

Both features are whole-utterance commands, intercepted after the SOS words
(`App/AppModel+WalkAndPhotos.swift`, `App/SpokenCommand.swift`): "describe my last photo of the beach"
is still a question for the server.

### Share → Blinder (stretch, NOT in the normal build)

`project-share.tmp.yml` adds a Share extension (`BlinderShare/`) on top of `project.yml`
(`xcodegen generate --spec project-share.tmp.yml`; plain `xcodegen generate` goes back). It describes
a photo right in the share sheet: same `PhotoImage`, `POST /api/describe` with `audio=false`, large
text plus the phone's voice after the "safe" filter, no FastVLM (an extension has ~120 MB). It uses the
account the app shares with it (`ShareBridge`: the token in the Keychain group
`$(AppIdentifierPrefix)$(BLINDER_BUNDLE_ID).shared`, the server address and language in the App Group
`group.$(BLINDER_BUNDLE_ID)`). Before it can be installed: a new App ID `$(BLINDER_BUNDLE_ID).share` with
the App Groups capability (that group), the same capability on the phone app's App ID, a new Ad Hoc
profile for the extension and the phone app's profile regenerated (its entitlements change).

## Family link and remote switches (Family/)

The phone's side of the family panel and of Blinder support's remote switches
(contract: `.run/contracts/family-admin-contract.md`, the `/api/device/*` routes, device token).
It runs only while Blinder is signed in and in the foreground (`AppModel.startSession` /
`stopSession`); one 1-second tick in `FamilyLink` drives everything below.

| What | How |
|---|---|
| **Status** (`DeviceStatusReporter`) | `POST /api/device/status` every 60 s, and within a second when the camera or the live video starts/stops or the battery crosses 20 % / 10 % (either way). Battery (`UIDevice` monitoring, `null` when unknown), `ProcessInfo` thermal state, `NWPathMonitor` (wifi / cellular / wired / none; behind a VPN the interfaces it can use decide), app version `"1.0 (1)"`. `camera_on` = the stream runs; `streaming` = live video over LiveKit (false in lite mode, and with "livekit+http" until LiveKit connects). |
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

## On-phone vision (NativeVision/, Documents/, Pointing/, Depth/)

Three features that look with the phone's own camera and models, no server. Each has a switch in Settings →
On-phone vision, stored as the UserDefaults Bool `feature.documents`, `feature.pointing`, `feature.depth` (the
family-admin contract: a remote layer may force one to false); each feature reads its switch at the moment it
is used, so a change works at once. Documents and pointing are on by default, depth is **off**.

**Which questions** (`VisionQuestion`, EN/FR/AR whatever the app's language): like the SOS check, the WHOLE
utterance must be one of them, with polite fillers ("please", "s'il te plaît", "من فضلك", "Blinder"):
"Read this" / "Read the letter, menu, label…" / "What does this say?" / "Lis-moi ça" / "اقرأ هذا"; "What am I
pointing at?" / "What is this?" / "Qu'est-ce que je montre ?" / "ما هذا الذي أشير إليه؟" / "شو هيدا";
"What product is this?" / "Scan the barcode"; "Continue" / "La suite" / "تابع" (only while a long text waits).
"Read the sign we passed" or "What is this street called?" stay questions for the server. `AskCoordinator`
asks `localAnswer` after the SOS `intercept`; the work runs as the question's task (a new question cancels it)
and speaks through the phone's voice, so every sentence passes the "safe" filter.

**Read this** (`Documents/`): the sharpest frame of a 1 s burst (Metal sharpness; blurry → "Hold still." and a
second burst), then iOS 26 Vision `RecognizeDocumentsRequest` + `DetectBarcodesRequest` (EAN-13/8, UPC-E; UPC-A
is EAN-13). Read in this order: the title, then paragraphs, lists ("A list of 3 items: …") and tables as they
come on the page (a table row by row, with its column names when the first row is a header: "Espresso: Small
$2.50, Large $3.20."), then the dates, phone numbers and prices Vision detected (prices not when a table read
them). Vision repeats the title, list items and table cells as paragraphs (measured on a menu): those
paragraphs are replaced by their list or table. About 70 words (30 s) per part, then "Say continue to hear
more." In the page's own voice when it is English, French or Arabic (NaturalLanguage). Framing: a text line
touching the picture's edge → "Part of the page is cut off. Move the phone back a little."; no text and blurry
→ "Hold still"; dark → "turn on a light". **Languages:** Vision's document and text readers list English,
French and Arabic on iOS/macOS 26 (checked on macOS 26.6); the phone checks its own list, and when Arabic is
missing it uploads the sharp frame (`POST /api/frames`) and asks the server, whose PaddleOCR reads Arabic.
**Barcodes:** the digits only go to Open Food Facts (`world.openfoodfacts.org/api/v2/product/<code>.json`,
User-Agent "Blinder/1.0 (course project)", no key, no account) → "<product>, <brand>."; unknown or offline →
"A barcode; I couldn't find the product." A short label (< 40 words) is read after its product name.

**What am I pointing at?** (`Pointing/`): the sharpest frame of a 0.5 s burst, Vision's hand pose (joints only,
up to 2 hands), the straightest confident index finger (PIP → tip within 40° of MCP → PIP). Its length sets the
scale: the text is read (Vision, accurate, at full resolution) in a box from 0.2 finger behind the tip to 1.4
ahead, one finger wide; the word whose centre is closest to the point a third of a finger beyond the tip is said
("The word is Exit. The line reads: …"). No text → the item detectors' box the finger points into, nearest
along the ray (never a person, rule 4). A finger but nothing found → "I'm not sure what you are pointing at…".
**No hand → the question goes to the server** unchanged.

**Depth** (`Depth/`, models/apple-detection/README.md): Apple's Core ML Depth Anything V2 Small (F16P8, 25 MB,
Apache-2.0) gives relative depth, 0…1 per frame, from the frame stretched to its 518 x 392 input (closest to
the model's upright view, measured). It runs only on the slow frames (≤ 2.5/s), after the item
detectors on the same frame, only while the phone is cool (the heat ladder's first step, "fair", turns it off,
with Everyday) and never in Low Power Mode; the model loads the first time the switch is on.
- **Metres**: things of known size in the same frame (door 2.03 × 0.85 m, person, car… `Detection/Distance.swift`)
  give their pinhole distance; with their depth that fits `d = s/Z + t` (two references) or `d = s/Z` (one).
  The watch uses the measured metres for poles, obstacles, furniture (1.5 m) and steps (2 m) instead of the box rule.
- **Tilt**: CoreMotion's gravity (`Safety/MotionWatcher` publishes it) gives every row an angle above or below the
  horizon; no motion reading or the phone sideways (> 25°) → no depth warnings.
- **"Obstacle at head height."**: in the middle 30 % of the picture, a near surface (≥ 0.7) 3°–22° above the
  horizon with a sharp lower edge (falls ≥ 0.25 within 3 % of the picture) and the rows 4°–25° below it far
  (≤ 0.55 of it). A ceiling recedes smoothly and has no such edge; a detected door ahead (its lintel) is skipped;
  with a scale, farther than 2 m is dropped.
- **"Step down ahead."**: the lowest floor rows fit a straight line (a flat floor's inverse depth is linear in the
  row, R² ≥ 0.85); going up, the depth suddenly falls below that line (≥ 0.12 and ≥ 30 % within 2 % of the
  picture) and stays below it, 15°–55° below the horizon. Stairs the detectors already see are left to "Stairs ahead".
- Distances are said in steps: "Obstacle at head height, about two steps."
- Each needs **3 depth frames in a row**, then 8 s / 10 s of rest. Same channel as the door and stairs warnings
  (three taps, the phone's voice, an answer is not interrupted); the watch taps "Obstacle ahead" (head height)
  or "Step or stairs ahead" (step down) — its existing categories, the watch app is unchanged.

**Measure depth on the phone first** (DEBUG builds): launch with `-depthBenchmark` and read the console, e.g.
`xcrun devicectl device process launch --console --terminate-existing --device <iPhone UDID> <bundle id> -- -depthBenchmark`
(the `--` keeps devicectl from reading `-depthBenchmark` as its own option). It prints
`DEPTH-BENCH` lines: load time, then the model alone and letterbox + model + read-out (mean / median / p90 over
50 runs after 10 warm-ups), for the Neural Engine (what the app uses) and for all compute units. Settings →
On-phone vision shows "Depth 2.1/s · 48 ms" while it runs.

## Apple Watch (BlinderWatch/, BlinderWatchWidgets/, Shared/, Watch/)

The watch is a remote for the phone, not a second client: it has no camera, no account and
never talks to the server. The two apps speak WatchConnectivity (`Shared/WatchMessages.swift`,
compiled into both).

| On the watch | What happens |
|---|---|
| Tap the big **Ask** button (or the magic tap, Double Tap on Series 9 / Ultra 2 and newer, or an AssistiveTouch clench), speak, tap again | The watch records AAC 16 kHz mono (max 12 s) and sends it to the phone as message data (file transfer if it is long or the phone is asleep). The phone transcribes it with the same three engines as live listening (`Speech/RecordedQuestion.swift`), asks as usual, and **speaks the answer on the phone / AirPods**. The watch taps the wrist when the answer starts and shows its text. |
| "Hey Siri, ask Blinder" on the watch | Siri asks "What's your question?", the text goes to the phone, the answer comes back and Siri reads it on the watch; the phone stays quiet. |
| Door ahead | The phone forwards its door warnings (a centred door, from the door model or the item detectors' "door" boxes): a heads-up within 2 m (the wrist only), then within 1.3 m, as the phone says "Take care, door about two steps ahead.", again: three strong taps on the wrist and a yellow "Door ahead" screen each time. An extended runtime session keeps this working for up to an hour with the wrist down; it starts whenever the watch app is in front (and when the phone reports its camera live), and a new one starts when it ends (at once if the app is in front, else on the next open). Every wrist alert goes through `WatchAlertRoute`: the watch app running → a message; not running → a notification on the phone that iOS shows and taps on the watch while the phone is locked (urgent ones), or queued (everyday sounds); each logged as `watch.alert_sent` / `watch.alert_dropped reason=…`. Settings → **Apple Watch** says "Watch app open — alerts on" or "Open Blinder on the watch to get taps". Strong taps per kind (`Shared/WatchHaptics.swift`: door 3 × notification, vehicle notification/up ×2…). |
| Quick questions | Three buttons under Ask: "What's in front of me?", "What does the sign say?", "What have I just passed?" (worded so the server's time words read them right in EN/FR/AR). One tap, no speaking; the phone speaks the answer. |
| What's around | Turn the Digital Crown through what the camera detects right now ("person, ahead, close"), a tick per item; VoiceOver reads each one (swipe up/down with VoiceOver on). The phone sends the list from its detection packets (`Watch/ObjectAlertPolicy.swift` → `AroundList`), names already through the "safe" filter. |
| Sound alerts | A siren, a horn, a knock… the phone heard (`Sound/`): its own taps (stronger for warning sounds) and a banner with the name, at once, even while the phone is still answering. |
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
| `App/` | Entry point, `AppModel` (composition root, sign-in state), settings (UserDefaults), account token (Keychain), languages, fixed phrases, `NativeAudio` (wires Sound/ and Finder/) |
| `Camera/` | `CameraController`: the capture session, on its own queue |
| `Filters/` | `QuickFilter.metal` kernels, `MetalQuickFilter` (Metal 4 encoder + Metal 3 fallback), `KeepPolicy`, `ImageEnhancer` |
| `Privacy/` | `FaceBlurrer`: Vision face **rectangles** only → pixellate + blur; fail closed |
| `Pipeline/` | `FramePipeline` actor (runs on the camera's queue), `StreamController` (start/stop, outputs) |
| `Streaming/` | LiveKit publishing and the once-per-second `stats` packet |
| `Recording/` | Test-set recorder: VideoToolbox HEVC + sidecar JSON with per-frame timestamps and scores |
| `Speech/` | Microphone, the three speech-to-text engines, PCM player, the offline voice |
| `Sound/` | Sound alerts: `SoundListener` (SoundAnalysis on the microphone), `SoundCatalog`, `SoundAlertPolicy`, `SoundLog` + "What did I just hear?", `MicrophoneSharing`, `SoundText` (EN/FR/AR) |
| `Finder/` | The 3D-audio object finder: `FinderIntent` + `FinderLexicon` (EN/FR/AR), `FinderGeometry`, `FinderStateMachine`, `SpatialTone`, `HeadTracker`, `ObjectFinder`, `FinderText` |
| `Ask/` | API client and contract types, NDJSON parsing, `AskCoordinator`, `AnswerPlayback`; `Offline/`: FastVLM on the phone when the server is unreachable |
| `Safety/` | `SafetyFilter` — same word lists and test cases as the server (`shared/`) |
| `Warnings/` | `Steps` (StepWords.swift: every distance the phone says is in steps, 1 step ≈ 0.7 m, whole steps, "a few steps" beyond four; EN/FR/AR incl. the Arabic dual: "خطوتين"), `DoorDetector` (Core ML), `DoorAlertPolicy` (by the box against a door's real size, its width once the top or bottom is cut off; conf ≥ 0.35 from the door model or Everyday's door class, centre in the middle 60 %, 2 of the last 3 frames, frames flatter than sharpness 15 ignored; every door box logged as `door.candidate conf=… dist_steps=… source=… verdict=…`: the watch's heads-up within 2 m, "Take care, door about two steps ahead." + haptics + the watch within 1.3 m; once per door until it is out of view for 3 s, 10 s cooldown), haptics |
| `Detection/` | Item detection: `ItemDetector` (YOLO11 + Everyday + YOLOE with `DetectorRouting`, Apple Vision, MobileCLIP), vocabulary, text embeddings, `ClipMatcher`, the `detections` packet |
| `Safety/` | Danger alerts to the family (`DangerMonitor`: SOS, fall, vehicle closing in, not moving; outbox with retries), spoken car / stairs warnings |
| `NativeVision/` | Colours (k-means in CIELAB, 25 names EN/FR/AR), light level and the light detector tone, traffic lights (lamp colour, position, figure shape, 3 frames in a row), the whole-utterance intents and their Settings switches |
| `Watch/` | `WatchLink`: the phone's side of the Apple Watch app (status, questions from the wrist, door warnings) |
| `Family/` | The family panel's phone side: status, location sharing, family messages read aloud and the voice reply, Blinder support's remote switches (`FeatureToggle`), its own string catalog |
| `Intents/` | Siri: "Open Blinder", "Ask Blinder" (Siri then asks "What's your question?" — D6) |
| `Narration/` | Live narration: `NarrationTracker` (tracks, per-object memory, cooldowns), `NarrationGeometry` (side, clock, distance, approach), `Narrator` + `NarrationGate`, `NarrationText` (EN/FR/AR), the start/stop commands |
| `Photos/` | Describe a photo: `PhotoDescriber`, `PhotoSources` (PhotoKit, clipboard), `PhotoImage` (shrink + strip metadata), `PhotoText`, the commands |

| `NativeVision/` | On-phone answers: `VisionQuestion` (EN/FR/AR intents), `NativeVisionAnswers` (the router), the switches (`feature.*`), the sharpest-frame burst |
| `Documents/` | "Read this": Vision's document reader, `DocumentScript` (reading order, parts, framing advice), barcodes and Open Food Facts |
| `Pointing/` | "What am I pointing at?": hand pose, `PointingGeometry` (fingertip region, word, ray into a box) |
| `Depth/` | Depth Anything V2 Small, `DepthScale` (metres), `DepthHazardPolicy` (head height, step down), the DEBUG benchmark |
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
- `SoundAwarenessTests`: every class name exists in Apple's classifier, windows in a row, cooldowns per sound,
  switched-off sounds, the phone's own sound ignored, weak hints, the hot-phone rule, the 10-minute log (labels only),
  "What did I just hear?" in EN/FR/AR (and what it must not catch), the answers, the feature switch read live,
  microphone sharing, nothing says "safe".
- `ObjectFinderTests`: "find my cup" in EN/FR/AR vs memory questions, stop words, Arabic and plural forms, detector
  aliases, bearing and distance maths, the beat, the state machine (not seen → server, lost, found, stop, time-out),
  the head-turn integration, the fallback questions, nothing says "safe".
- `NativeVisionTests`: sRGB → Lab against reference values, 27 colour patches → names, modifiers and the
  Arabic article, k-means on synthetic images ("Dark blue, with some white." in EN/FR/AR), reflections and
  shadows left out, poor light → "I'm not sure", a warm cast corrected (the sky is not a cast), real photo
  crops (sky, leaves), the region choice, the intents in EN/FR/AR (and the questions that must still go to
  the server), the `feature.*` switches, every sentence in three languages and never caught by the "safe" filter.
- `LightAndTrafficTests`: EV from ISO/shutter/f-number and from EXIF, the luminance correction, bright / dim /
  dark / very dark, the bright light's side, a BGRA camera buffer, the tone's pitch; synthetic lamps (red top,
  green bottom, amber, a green lamp in the red's place rejected, stick figures) and 5 real crops (LED red
  figure, Vienna's green figures, an over-exposed red figure, a 41 x 79 px green figure, an unlit housing),
  leaves and sky never read as a lamp, 3 frames in a row, disagreeing or slow frames → unsure, the change alert.

- `NarrationTests`: start/stop commands in EN/FR/AR (and questions that are not commands), sides,
  clock positions, distances, approach from box growth, confirmation, the per-object memory and
  cooldowns, verbosity, people counts and motion, places, a warning marking things as said, the
  sentences in three languages (Arabic plurals) through the "safe" filter, the gate, the speech
  priority, the live feature switch.
- `PhotoDescribeTests`: the photo commands in EN/FR/AR, shrinking and GPS stripping, and the whole
  path with a fake library, clipboard, server and on-phone model: permission denied / first time
  (reason said before iOS asks) / empty limited library, empty clipboard (no paste prompt), a copied
  photo sent and spoken, server unreachable and Claude down → on-phone model, no offline model, not
  a picture, switched off.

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

- `NativeVisionTests`: the EN/FR/AR questions (and the ones left to the server), the menu's reading order (as
  Vision returned it), tables with headers, data, parts and "continue", framing advice, check digits, Open Food
  Facts (only the digits, the User-Agent, unknown/offline), fingertip region, word and ray, the burst, the
  `feature.*` switches (off = server), and every new phrase through the "safe" filter.
- `DepthTests`: the letterbox, tilt from gravity, metres from one or two references and from a packet's door,
  and the warnings on ray-cast synthetic depth maps: flat floor and walls never, a step on the 3rd frame then
  the cooldown, a chair is not a drop, a sign at head height yes, a ceiling no, a doorway / sideways phone /
  no tilt no, farther than 2 m no; depth only on a cool phone.
- UI tests: the notice is the first screen, mentions the white cane, has a ≥ 60 pt button, and
  follows the language setting; then a signed-out phone gets Sign in with Apple and the email
  form, and a bad email is caught on the phone.

Lint: `swiftlint --strict` from this folder.

## Only on a real device

Live narration while walking (real detections, timing of the cooldowns, how it sounds with
VoiceOver), the photo library permission prompt and the clipboard's "Allow Paste" prompt, PhotosPicker,
FastVLM describing a photo, and: camera capture, the Metal 4 code path, Vision face detection on real faces, LiveKit/WebRTC

The on-phone vision features (document reading, hand pose, Depth Anything on the Neural Engine, the
`-depthBenchmark` numbers), camera capture, the Metal 4 code path, Vision face detection on real faces, LiveKit/WebRTC
streaming, on-device speech recognition per language (Arabic availability included), the
door model on the Neural Engine, haptics, Siri, Sign in with Apple (needs an Apple ID on the
phone), the Apple Watch link (watch recording, wrist haptics, the complication), sound alerts on
the live microphone, the finder's 3D sound and AirPods head tracking, and the latency numbers.

phone), the Apple Watch link (watch recording, wrist haptics, the complication), location sharing
(real fixes, the 50 m trigger), family messages heard over a running camera and the voice reply,
and the latency numbers.
