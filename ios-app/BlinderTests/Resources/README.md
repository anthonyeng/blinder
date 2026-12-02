# Test images

| File | Source | License |
|---|---|---|
| `door-sample.jpg` | Open Images V7 validation image `7bf9d8a6cab7c3da` by Keng Susumpow (held out from door-model training) | [CC BY 2.0](https://creativecommons.org/licenses/by/2.0/) |
| `room-sample.jpg` | Open Images V7 validation image `3030fcc2b2c9e66c` by flippinyank (a room with chairs and doors; used by the item-detection tests) | [CC BY 2.0](https://creativecommons.org/licenses/by/2.0/) |
| `room-depth-130x98.f16`, `door-depth-130x98.f16` | Depth Anything V2 Small (the app's `DepthAnything.mlpackage`) on the 9:16 middle of `room-sample.jpg` / `door-sample.jpg`, stretched to 518 x 392 like the app, resized to 130 x 98, Float16 little-endian, row-major (models/apple-detection/depth_anything.py's model, 2026-12-02) | as the photos |
| `menu-sample.jpg` | Made for these tests (2026-12-02): a café menu drawn with the system font — title, paragraph with a phone number, a 3-item list, a 4 x 3 price table, a date | ours |
| `sign-sample.jpg` | Copy of the app's `Blinder/Resources/DemoScene.jpg` (a supermarket test-set frame with a "WAIT HERE" sign; used by the Apple Vision sign test) | as DemoScene.jpg |
| `traffic-red-figure.jpg`, `traffic-dark-housing.jpg`, `color-sky.jpg` | Crops of Wikimedia Commons [*The red man*](https://commons.wikimedia.org/wiki/File:The_red_man_-_geograph.org.uk_-_4657464.jpg) by William Starkey (the lit upper lamp's housing, the unlit lamp beside it, the sky; used by `LightAndTrafficTests` / `NativeVisionTests`) | [CC BY-SA 2.0](https://creativecommons.org/licenses/by-sa/2.0/) |
| `traffic-green-figures.jpg`, `color-trees.jpg` | Crops of Wikimedia Commons [*Traffic light, Vienna, Austria*](https://commons.wikimedia.org/wiki/File:Traffic_light,_Vienna,_Austria.jpg) by John Samuel (the pedestrian light, the trees) | [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/) |
| `traffic-red-overexposed.jpg` | Crop of Wikimedia Commons [*Stanmore, red man and green light*](https://commons.wikimedia.org/wiki/File:Stanmore,_red_man_and_green_light_-_geograph.org.uk_-_2984108.jpg) by Chris Downer (an over-exposed red figure, orange in the middle) | [CC BY-SA 2.0](https://creativecommons.org/licenses/by-sa/2.0/) |
| `traffic-green-small.jpg` | Crop of Wikimedia Commons [*Green man uk*](https://commons.wikimedia.org/wiki/File:Green_man_uk.jpg) by C.Ford (41 x 79 px: a pedestrian light across the street) | [CC BY-SA 3.0](https://creativecommons.org/licenses/by-sa/3.0/) |
