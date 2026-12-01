"""Step 1: what do the ready-made detectors say on a few real photos?

Runs YOLO11m (COCO, the phone's current model) and the Ultralytics YOLOv8 s/m models pretrained on
Open Images V7 (600 classes) on the repo's test photos and a few held-out door-dataset photos, at the
phone's confidence (0.4). Writes export/baseline_photos.md.

    uv run --project ../door-yolo python baseline_photos.py
"""

from __future__ import annotations

from pathlib import Path

from ultralytics import YOLO

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
W = HERE.parent / "weights" / "yolo"
OUT = HERE / "results" / "baseline_photos.md"
CONF = 0.4

MODELS = {
    "YOLO11m (COCO, phone today)": W / "yolo11m.pt",
    "YOLOv8s-oiv7": W / "yolov8s-oiv7.pt",
    "YOLOv8m-oiv7": W / "yolov8m-oiv7.pt",
}


def photos() -> list[Path]:
    res = sorted((ROOT / "ios-app" / "BlinderTests" / "Resources").glob("*.jpg"))
    val = sorted((HERE.parent / "door-yolo" / "data" / "images" / "val").glob("*.jpg"))[:12:2]
    return res + val


def main() -> None:
    pics = photos()
    rows: dict[str, dict[str, str]] = {p.name: {} for p in pics}
    for title, w in MODELS.items():
        m = YOLO(str(w))
        for p in pics:
            r = m.predict(str(p), conf=CONF, imgsz=640, verbose=False, device="mps")[0]
            found = sorted(((float(b.conf), m.names[int(b.cls)]) for b in r.boxes), reverse=True)
            rows[p.name][title] = ", ".join(f"{n} {c:.0%}" for c, n in found[:12]) or "-"
    OUT.parent.mkdir(parents=True, exist_ok=True)
    lines = [f"# Ready-made detectors on real photos (conf >= {CONF})", ""]
    for name, by in rows.items():
        lines.append(f"## {name}")
        lines += [f"- **{t}**: {v}" for t, v in by.items()]
        lines.append("")
    OUT.write_text("\n".join(lines))
    print("\n".join(lines))


if __name__ == "__main__":
    main()
