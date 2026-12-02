# Test images

| File | Source | License |
|---|---|---|
| `door-sample.jpg` | Open Images V7 validation image `7bf9d8a6cab7c3da` by Keng Susumpow (held out from door-model training) | [CC BY 2.0](https://creativecommons.org/licenses/by/2.0/) |
| `room-sample.jpg` | Open Images V7 validation image `3030fcc2b2c9e66c` by flippinyank (a room with chairs and doors; used by the item-detection tests) | [CC BY 2.0](https://creativecommons.org/licenses/by/2.0/) |
| `room-depth-130x98.f16`, `door-depth-130x98.f16` | Depth Anything V2 Small (the app's `DepthAnything.mlpackage`) on the 9:16 middle of `room-sample.jpg` / `door-sample.jpg`, stretched to 518 x 392 like the app, resized to 130 x 98, Float16 little-endian, row-major (models/apple-detection/depth_anything.py's model, 2026-12-02) | as the photos |
| `menu-sample.jpg` | Made for these tests (2026-12-02): a café menu drawn with the system font — title, paragraph with a phone number, a 3-item list, a 4 x 3 price table, a date | ours |
| `sign-sample.jpg` | Copy of the app's `Blinder/Resources/DemoScene.jpg` (a supermarket test-set frame with a "WAIT HERE" sign; used by the Apple Vision sign test) | as DemoScene.jpg |
