"""Publish a walk into LiveKit the way the iPhone app does (used by scripts/simulate-phone.sh).

One video track named "camera" (each walk frame stays on screen for one second of walk time,
repeated at --fps), and, like the app's item detector, a `detections` data packet about five
times a second with YOLO11's boxes on the frame shown (docs/API.md, "Item detection"; ids from
shared/vocabulary.json). The token comes from POST /api/livekit/token as a signed-in phone, so
the room is the one the server chose: the account's own room, `person-<account id>`.

    uv run --project server python scripts/simulate_phone.py --url ws://localhost:7880 \
        --token <jwt> --frames tests/testset/synthetic/build/walks/proxy-00-en/frames [--loop]
"""

from __future__ import annotations

import argparse
import asyncio
import json
import signal
import time
from pathlib import Path
from typing import Any

import cv2
import numpy as np
from livekit import rtc

REPO = Path(__file__).resolve().parents[1]
VOCABULARY = json.loads((REPO / "shared" / "vocabulary.json").read_text(encoding="utf-8"))
COCO_TO_ID = {item["coco"]: item["id"] for item in VOCABULARY["items"] if item.get("coco")}
WIDTH, HEIGHT = 960, 720  # the walks' frames
DETECTIONS_PER_SECOND = 5
MIN_CONFIDENCE = 0.35


class Detector:
    """YOLO11n on each walk frame (once per frame; the frame repeats for a second)."""

    def __init__(self, weights: Path) -> None:
        self.model: Any = None
        try:
            from ultralytics import YOLO

            self.model = YOLO(str(weights))
        except Exception as exc:  # no ultralytics or no weights: video only, like a hot phone
            print(f"no detections ({exc.__class__.__name__}: {str(exc)[:80]})")
        self.cache: dict[int, list[dict[str, Any]]] = {}

    def items(self, index: int, bgr: np.ndarray) -> list[dict[str, Any]]:
        if self.model is None:
            return []
        if index not in self.cache:
            result = self.model.predict(bgr, conf=MIN_CONFIDENCE, verbose=False)[0]
            names = result.names
            items = []
            found = result.boxes
            rows = zip(found.xyxyn.tolist(), found.conf.tolist(), found.cls.tolist(), strict=True)
            for box, conf, cls in rows:
                label = names[int(cls)]
                items.append(
                    {
                        "id": COCO_TO_ID.get(label, label.replace(" ", "_")),
                        "conf": round(float(conf), 3),
                        "box": [round(float(v), 4) for v in box],
                        "src": "yolo",
                    }
                )
            self.cache[index] = sorted(items, key=lambda i: -i["conf"])[:12]
        return self.cache[index]


def load(path: Path) -> tuple[np.ndarray, rtc.VideoFrame]:
    bgr = cv2.imread(str(path))
    if bgr is None:
        raise SystemExit(f"cannot read {path}")
    bgr = cv2.resize(bgr, (WIDTH, HEIGHT), interpolation=cv2.INTER_AREA)
    rgba = cv2.cvtColor(bgr, cv2.COLOR_BGR2RGBA)
    return bgr, rtc.VideoFrame(WIDTH, HEIGHT, rtc.VideoBufferType.RGBA, rgba.tobytes())


async def main() -> None:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--url", required=True)
    parser.add_argument("--token", required=True)
    parser.add_argument("--frames", required=True, type=Path)
    parser.add_argument("--fps", type=float, default=10.0)
    parser.add_argument("--loop", action="store_true", help="play the walk again and again until stopped")
    parser.add_argument("--weights", type=Path, default=REPO / "models" / "weights" / "yolo" / "yolo11n.pt")
    args = parser.parse_args()

    files = sorted(args.frames.glob("*.jpg"))
    if not files:
        raise SystemExit(f"no frames in {args.frames}")
    detector = Detector(args.weights)

    room = rtc.Room()
    stop = asyncio.Event()
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGINT, signal.SIGTERM):
        loop.add_signal_handler(sig, stop.set)
    room.on("disconnected", lambda *_: stop.set())
    await room.connect(args.url, args.token, options=rtc.RoomOptions(auto_subscribe=False))
    source = rtc.VideoSource(WIDTH, HEIGHT)
    track = rtc.LocalVideoTrack.create_video_track("camera", source)
    await room.local_participant.publish_track(
        track, rtc.TrackPublishOptions(source=rtc.TrackSource.SOURCE_CAMERA, simulcast=False)
    )
    print(f"publishing {len(files)} s of walk into room {room.name} as {room.local_participant.identity}")

    per_frame = max(1, round(args.fps))
    every = max(1, round(args.fps / DETECTIONS_PER_SECOND))
    tick = 1.0 / args.fps
    n = 0
    try:
        while not stop.is_set():
            for index, path in enumerate(files):
                bgr, frame = load(path)
                items = await asyncio.to_thread(detector.items, index, bgr)
                for _ in range(per_frame):
                    if stop.is_set():
                        break
                    started = time.monotonic()
                    source.capture_frame(frame)
                    if n % every == 0:
                        packet = {"t": int(time.time() * 1000), "lang": "en", "items": items}
                        await room.local_participant.publish_data(
                            json.dumps(packet, separators=(",", ":")), reliable=False, topic="detections"
                        )
                    n += 1
                    await asyncio.sleep(max(0.0, tick - (time.monotonic() - started)))
                if stop.is_set():
                    break
            if not args.loop:
                break
    finally:
        await room.disconnect()


if __name__ == "__main__":
    asyncio.run(main())
