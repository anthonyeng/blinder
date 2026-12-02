# On-device features on real media — results (2026-12-02)

Harness: `tools/native-eval` (the app's own Swift files on macOS 26.6, same Apple frameworks). "Before" = the code at
`feat/sighter-dashboard` f808b0d; "after" = this branch. Media: `MEDIA.md` (sources, authors, licences).

## 1. Sound alerts (SoundAnalysis `.version1` + `SoundAlertPolicy`, the app's thresholds and windows)

SOUND_TABLE

- Clips: ESC-50 (5 s, CC BY-NC), freesound previews found through Openverse (CC0/CC BY/CC BY-NC), Wikimedia Commons
  (rate-limited, only some arrived), LibriSpeech readings and CC music (librosa data). Each clip is streamed like the
  microphone (8192-frame buffers, 1.5 s windows, 50 % overlap) with 2 s of silence before and after.
- **Fix 1 (a7f87f0)**: a baby crying needs 2 windows, not 3: a cry comes in bursts with breaths between them
  (traces like 0.92, 0.75, 0.18, 0.17, 0.99, 0.84). Sweep over all clips: 0.6 × 3 → 15/20, 0.6 × 2 → 18/20, and no
  other clip alerts "baby" with either rule (`sound-sweep-*.md`).
- **Fix 2 (a7f87f0)**: a strong sound that stops before enough windows in a row (one knock heard in one window, a siren
  for two) was invisible: no alert *and* no log entry, so "What did I just hear?" said nothing. It is now logged as a
  weak hint (never told), and the answer starts "I'm not sure…". Silent misses (no alert, no hint) went from SILENT_BEFORE
  to SILENT_AFTER positives; on the negatives the hints went from 6 to 12 files (only heard when asked, always "I'm not sure").
- Not changed (evidence says leave it): siren 0.5 × 3, horn 0.5 × 2, glass 0.6 × 2, knock 0.6 × 2, dog 0.6 × 2 — the
  sweep gains nothing without adding false alerts, or the misses are the classifier's (glass heard as coins, hammer,
  insects; horns heard as music).
- Hot phone (no overlap, half the windows): SOUND_HOT.

## 2. Traffic and pedestrian lights (`TrafficLightReader` + 3-frame `TrafficLightTracker`)

45 photos from 20 countries; the labelled housing box stands in for YOLO's box, 3 frames with the box shifted/resized a little.

| | n | correct colour before → after | "not sure" | wrong colour before → after | said green when not green |
|---|---|---|---|---|---|
| red | 15 | 14 → 14 | 1 | 0 → 0 | 0 |
| amber | 8 | **0 → 4** | 3 → 2 | 5 → 2 (said red) | 0 |
| green | 17 | 13 → 13 | 4 | 0 → 0 | 0 |
| unlit / not a light | 5 | 2 → 3 | — | 3 → 2 | 1 (a green neon "OPEN" sign boxed by hand) |
| all | 45 | **29 → 34** | 8 → 7 | 8 → 4 | 1 → 1 |

- **Fix 3 (e468069, tests a704c05)**: real amber lamps light up at 10–30° hue, red ones at 340–10° (histograms of 7 amber
  and 12 red lamps), but red started below 20°, so every amber lamp's orange pixels outvoted it to "red". Red now ends at 10°.
- **Fix 4 (e468069)**: an unlit Japanese signal said "red": its dim red lens gave only "halo" votes and the lamp patch was
  empty. A colour with no lit lamp is now "unclear".
- Never "green" for a red or amber lamp, before or after. The unit tests' own photos read the same as before.
- Shape: the walking/standing figure is recognised in 5 of 15 correct pedestrian readings (the others say "traffic light
  shows red/green" without "figure") — the colour, the part that matters, is right. Not changed.

## 3. Light level (`LightMeter`, EV from each photo's EXIF)

| expected | n | before: bright / dim / dark | after: bright / dim / dark |
|---|---|---|---|
| bright | 9 | 9 / 0 / 0 | 9 / 0 / 0 |
| dim | 8 | 0 / 4 / 4 | 0 / **6** / 2 |
| dark | 8 | 0 / 1 / 7 | 0 / 1 / 7 |

- Every lit room/street measured ≥ EV 6.3 and every dim/dark scene ≤ 4.5: the 5.5 "bright" line is right.
- **Fix 5 (e468069)**: restaurants, a bar and a corridor with their lamps on measured EV 1.6–4.4, and "dark" says "the
  lights seem to be off": "dark" now starts below EV 1.5 (≈ 7 lux) instead of 2.5. The labels come from looking at
  auto-exposed photos, so this needs the phone's own "Light now" (Settings) in a real dim room.

## 4. Colours (`ColorAnalyzer` + `ColorNames`)

35 photos (27 normal light, 6 dim, 2 strong colour casts), the frame aimed at the labelled object.

| light | n | exact or acceptable name | right colour family ("dark pink" for pink) | wrong |
|---|---|---|---|---|
| normal | 27 | 20 | 27 | 0 |
| dim | 6 | 5 | 6 | 0 |
| cast | 2 | 1 | 1 | 1 (snow under orange sodium light → "Brown and orange") |
| all | 35 | 26 | 34 | 1 |

- No change made. Dark reds (red cars in shade or at night) are called "burgundy"; mid-lightness colours often get
  "light"/"dark" ("light teal", "dark yellow"). Strong casts are left alone by design (only chroma 6–20 is corrected).
- The test photos have no EXIF, so the "I'm not sure, too dim" path (EV < 3) was not exercised here.
