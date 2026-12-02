# native-eval — the phone's own AI features on real media, on a Mac

The on-device features added to `ios-app/Blinder/` on 12-02 (sound alerts, colours, light, traffic lights,
"Read this", barcodes, pointing) had only synthetic unit tests. This harness runs the app's **own source files**
(referenced in place by `build.sh`, nothing copied) on real public recordings and photos, using the same
Apple frameworks macOS 26 has (SoundAnalysis `.version1`, Vision `RecognizeDocumentsRequest`,
`DetectBarcodesRequest`, `DetectHumanHandPoseRequest`, `RecognizeTextRequest`).

What is the app's code and what is a macOS adapter:

| measured (app files, unchanged) | adapter (Sources/) |
|---|---|
| `Sound/SoundCatalog.swift`, `Sound/SoundAlertPolicy.swift` | `SoundEval.swift`: the file streamed through `SNAudioStreamAnalyzer` in 8192-frame buffers with the app's 1.5 s windows at 50 % overlap and classes ≥ 0.05 (as `SoundListener`), 2 s of silence before and after each clip (the microphone runs all the time, so a clip's first knock is still in two windows) |
| `NativeVision/ColorAnalyzer, ColorNames, ColorScience, PixelImage, NativeVisionText` | `VisionEvals.swift` `ColorEval`: the photo as the raw frame, the labelled object box as the detection box |
| `NativeVision/LightMeter.swift` | `LightEval`: the photo's own EXIF (ISO, shutter, f-number) as the camera's exposure |
| `NativeVision/TrafficLightReader.swift` (reader + 3-frame tracker) | `TrafficEval`: the labelled housing box as YOLO's box, 3 "frames" with the box shifted/resized a little |
| `Documents/DocumentRecognizer, DocumentScript, ProductLookup` | `DocumentEval.swift`, `BarcodeEval`: the photo as a 1080×1920-class BGRA camera frame |
| `Pointing/PointingFinder, PointingGeometry` | `PointingEval`: same frame, no detection boxes |
| `App/AppLanguage, Log`, `Detection/DetectionPacket, Vocabulary, OpenVocabulary`, `Safety/SafetyFilter` | `Shims.swift`: `SharpFrame` and `JSONDecoder.api` (their app files also hold iPhone-only code) |

## Run

```sh
./build.sh                                   # → .build/native-eval (Swift 6, main-actor default, like the app)
python3 -I scripts/fetch_esc50.py .          # audio: ESC-50 clips (GitHub)
python3 -I scripts/fetch_librosa.py .        # audio: speech + music negatives
python3 -I scripts/fetch_audio.py .          # audio: Wikimedia Commons clips listed in audio-list.tsv (slow: rate-limited)
.build/native-eval sound media --out results/sound.md --json results/sound.json   # [--hot]: no window overlap
.build/native-eval sweep media               # every threshold × windows rule per kind
.build/native-eval documents media           # [--app-language en|fr|ar]
.build/native-eval colors|light|traffic|barcodes|pointing media
.build/native-eval dump <photo> en           # what the document reader returns and what would be said
APP_DIR=<old checkout>/ios-app/Blinder OUT=/tmp/base ./build.sh   # the same harness on older app code (before/after)
```

The photos were collected from Wikimedia Commons by hand and labelled by looking at them
(`media/images/manifest-*.json`: object boxes, expected colour, light level, lamp colour/shape, page phrases,
barcode digits, pointed word). `MEDIA.md` lists every file with its source page, author and licence
(`python3 -I scripts/media_list.py .`). `media/` itself is not committed.

Results: `results/RESULTS.md` (summary, fixes, before/after) and one table per feature in `results/`.
