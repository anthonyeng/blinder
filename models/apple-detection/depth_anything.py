"""Depth Anything V2 Small (Apple's Core ML conversion) for the iPhone's "real distance" and drop-off warnings.

    uv run python depth_anything.py fetch    # the variants from Hugging Face -> weights/depth/ (gitignored)
    uv run python depth_anything.py bench    # ms per inference (CPU_AND_NE and ALL) + error vs F32 -> export/depth_bench.json
    uv run python depth_anything.py export --pick DepthAnythingV2SmallF16P8   # -> export/DepthAnything.mlpackage

Source: huggingface.co/apple/coreml-depth-anything-v2-small (pinned revision below). Licence: Apache-2.0 on
the model card (Depth Anything V2 *Small* is Apache-2.0 upstream too; Base/Large/Giant are CC-BY-NC-4.0 and
must not be used here).

The phone feeds portrait 1080x1920 frames. The model's input is fixed (518 x 392, landscape); `padding`
compares letterboxing (black bars, or the edge pixels repeated) with stretching, and the app stretches
(ios-app/Blinder/Depth/DepthEstimator.swift). `bench` times a 9:16 portrait photo letterboxed with black bars:
the time does not depend on the fill, and every variant gets the same inputs for the error.

Error vs F32: the variant's output against the F32 model's on the same input (both relative inverse depth),
mean |a - b| / |b| over the picture (abs-rel, as on the model card), after a least-squares scale+shift
alignment, so a constant offset does not count (the app only uses depth up to scale and shift).
"""

from __future__ import annotations

import argparse
import json
import platform
import shutil
import statistics
import sys
import time
from pathlib import Path

import coremltools as ct
import numpy as np
from huggingface_hub import snapshot_download
from PIL import Image

HERE = Path(__file__).resolve().parent
WEIGHTS = HERE / "weights" / "depth"
EXPORT = HERE / "export"
REPO = "apple/coreml-depth-anything-v2-small"
REVISION = "cfef6f6f2a70783dedc0bfae40cecbc2052285d3"
VARIANTS = [
    "DepthAnythingV2SmallF16",
    "DepthAnythingV2SmallF16P8",
    "DepthAnythingV2SmallF16INT8",
    "DepthAnythingV2SmallF16P6",
    "DepthAnythingV2SmallF32",
]
REFERENCE = "DepthAnythingV2SmallF32"
# Real photos already in the repository (the app's test photos and the demo scene), plus any in --images.
PHOTOS = [
    HERE.parents[1] / "ios-app/BlinderTests/Resources/door-sample.jpg",
    HERE.parents[1] / "ios-app/BlinderTests/Resources/room-sample.jpg",
    HERE.parents[1] / "ios-app/BlinderTests/Resources/sign-sample.jpg",
    HERE.parents[1] / "ios-app/Blinder/Resources/DemoScene.jpg",
]


def fetch() -> None:
    WEIGHTS.mkdir(parents=True, exist_ok=True)
    snapshot_download(REPO, revision=REVISION, local_dir=WEIGHTS,
                      allow_patterns=[f"{v}.mlpackage/*" for v in VARIANTS] + ["README.md"])
    for variant in VARIANTS:
        print(f"{variant:32s} {size_mb(WEIGHTS / f'{variant}.mlpackage'):7.1f} MB")


def size_mb(path: Path) -> float:
    return sum(p.stat().st_size for p in path.rglob("*") if p.is_file()) / 1e6


def portrait_letterboxed(path: Path, width: int, height: int) -> Image.Image:
    """The photo cut to 9:16 portrait (the phone's frame), then letterboxed into the model's input."""
    image = Image.open(path).convert("RGB")
    w, h = image.size
    if w / h > 9 / 16:  # too wide: keep the middle
        cw = round(h * 9 / 16)
        image = image.crop(((w - cw) // 2, 0, (w - cw) // 2 + cw, h))
    else:
        ch = round(w * 16 / 9)
        image = image.crop((0, (h - ch) // 2, w, (h - ch) // 2 + ch))
    scale = min(width / image.width, height / image.height)
    resized = image.resize((max(1, round(image.width * scale)), max(1, round(image.height * scale))), Image.BILINEAR)
    canvas = Image.new("RGB", (width, height), (0, 0, 0))
    canvas.paste(resized, ((width - resized.width) // 2, (height - resized.height) // 2))
    return canvas


def io_names(model: ct.models.MLModel) -> tuple[str, str, int, int]:
    spec = model.get_spec()
    image_input = spec.description.input[0]
    output = spec.description.output[0]
    return image_input.name, output.name, image_input.type.imageType.width, image_input.type.imageType.height


def aligned_abs_rel(pred: np.ndarray, ref: np.ndarray) -> float:
    """abs-rel after the least-squares scale and shift that best maps pred onto ref."""
    a = np.stack([pred.ravel(), np.ones(pred.size)], axis=1)
    (s, t), *_ = np.linalg.lstsq(a, ref.ravel(), rcond=None)
    mapped = s * pred + t
    mask = np.abs(ref) > 1e-3 * np.abs(ref).max()
    return float(np.mean(np.abs(mapped[mask] - ref[mask]) / np.abs(ref[mask])))


def bench(runs: int, warmup: int, extra: list[Path]) -> None:
    photos = [p for p in PHOTOS + extra if p.exists()]
    results: dict[str, dict] = {}
    reference_outputs: dict[str, np.ndarray] = {}
    order = [REFERENCE] + [v for v in VARIANTS if v != REFERENCE]
    for variant in order:
        path = WEIGHTS / f"{variant}.mlpackage"
        if not path.exists():
            print(f"skip {variant}: not downloaded", file=sys.stderr)
            continue
        row: dict = {"size_mb": round(size_mb(path), 1)}
        for units_name, units in [("CPU_AND_NE", ct.ComputeUnit.CPU_AND_NE), ("ALL", ct.ComputeUnit.ALL)]:
            started = time.perf_counter()
            model = ct.models.MLModel(str(path), compute_units=units)
            load_ms = (time.perf_counter() - started) * 1000
            in_name, out_name, width, height = io_names(model)
            inputs = [portrait_letterboxed(p, width, height) for p in photos]
            for i in range(warmup):
                model.predict({in_name: inputs[i % len(inputs)]})
            times = []
            outputs = []
            for i in range(runs):
                feed = {in_name: inputs[i % len(inputs)]}
                t0 = time.perf_counter()
                out = model.predict(feed)[out_name]
                times.append((time.perf_counter() - t0) * 1000)
                if i < len(inputs):
                    outputs.append(np.array(out, dtype=np.float32).squeeze())
            row[units_name] = {
                "load_ms": round(load_ms),
                "mean_ms": round(statistics.mean(times), 2),
                "median_ms": round(statistics.median(times), 2),
                "p90_ms": round(sorted(times)[int(0.9 * (len(times) - 1))], 2),
            }
            if units_name == "CPU_AND_NE":
                row["input"] = f"{in_name} {width}x{height}"
                row["output"] = f"{out_name} {list(outputs[0].shape)}"
                if variant == REFERENCE:
                    reference_outputs = {str(p): o for p, o in zip(photos, outputs, strict=True)}
                elif reference_outputs:
                    errors = [aligned_abs_rel(o, reference_outputs[str(p)]) for p, o in zip(photos, outputs, strict=True)]
                    row["abs_rel_vs_f32"] = round(statistics.mean(errors), 4)
            del model
        results[variant] = row
        print(variant, json.dumps(row))
    report = {
        "machine": f"{platform.machine()} macOS {platform.mac_ver()[0]}",
        "coremltools": ct.__version__,
        "photos": [str(p.relative_to(HERE.parents[1])) for p in photos],
        "timing": f"MLModel.predict on one letterboxed portrait photo, {warmup} warm-up then {runs} runs "
                  "(the photos in turn); the reference for abs-rel is F32 with CPU_AND_NE",
        "variants": results,
    }
    EXPORT.mkdir(exist_ok=True)
    (EXPORT / "depth_bench.json").write_text(json.dumps(report, indent=2) + "\n")
    print(f"-> {EXPORT / 'depth_bench.json'}")


def padding(images: list[Path]) -> None:
    """How to fit the phone's portrait frame into the model's landscape input.

    Reference: the model on the WHOLE landscape photo (it sees the portrait strip's real surroundings),
    cut to the middle 9:16 strip. Then the strip alone, three ways: black bars, the strip's edge pixels
    stretched outwards (the app's choice), or stretched to the full input. Each is compared with the
    reference on the strip (aligned abs-rel, Pearson r): closer = the model saw the strip more as it is.
    """
    model = ct.models.MLModel(str(EXPORT / "DepthAnything.mlpackage"), compute_units=ct.ComputeUnit.CPU_AND_NE)
    in_name, out_name, width, height = io_names(model)
    rows: dict[str, list[tuple[float, float]]] = {"black": [], "edge": [], "stretch": []}
    for path in [p for p in PHOTOS + images if p.exists()]:
        photo = Image.open(path).convert("RGB")
        if photo.width / photo.height < 1.2:
            continue  # needs a landscape photo with room around the strip
        full = np.array(model.predict({in_name: photo.resize((width, height), Image.BILINEAR)})[out_name], dtype=np.float32)
        strip_w = photo.height * 9 / 16
        x0 = (photo.width - strip_w) / 2
        ref = full[:, int(x0 / photo.width * width):int((x0 + strip_w) / photo.width * width)]
        strip = photo.crop((round(x0), 0, round(x0 + strip_w), photo.height))
        scale = height / strip.height
        resized = strip.resize((max(1, round(strip.width * scale)), height), Image.BILINEAR)
        left = (width - resized.width) // 2
        black = Image.new("RGB", (width, height))
        black.paste(resized, (left, 0))
        arr = np.array(resized)
        edge = np.pad(arr, ((0, 0), (left, width - resized.width - left), (0, 0)), mode="edge")
        variants = {"black": black, "edge": Image.fromarray(edge), "stretch": strip.resize((width, height), Image.BILINEAR)}
        for name, image in variants.items():
            out = np.array(model.predict({in_name: image})[out_name], dtype=np.float32)
            content = out if name == "stretch" else out[:, left:left + resized.width]
            content = np.array(Image.fromarray(content).resize((ref.shape[1], ref.shape[0]), Image.BILINEAR))
            r = float(np.corrcoef(content.ravel(), ref.ravel())[0, 1])
            rows[name].append((aligned_abs_rel(content, ref), r))
        print(path.name, {k: tuple(round(x, 3) for x in v[-1]) for k, v in rows.items()})
    summary = {k: {"abs_rel": round(statistics.mean(a for a, _ in v), 4), "pearson_r": round(statistics.mean(r for _, r in v), 4),
                   "photos": len(v)} for k, v in rows.items() if v}
    print(json.dumps(summary, indent=2))
    (EXPORT / "depth_padding.json").write_text(json.dumps({"method": padding.__doc__.strip(), "result": summary}, indent=2) + "\n")


def export(pick: str) -> None:
    source = WEIGHTS / f"{pick}.mlpackage"
    target = EXPORT / "DepthAnything.mlpackage"
    if target.exists():
        shutil.rmtree(target)
    shutil.copytree(source, target)
    print(f"{pick} -> {target.relative_to(HERE)} ({size_mb(target):.1f} MB)")


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="command", required=True)
    sub.add_parser("fetch")
    b = sub.add_parser("bench")
    b.add_argument("--runs", type=int, default=60)
    b.add_argument("--warmup", type=int, default=8)
    b.add_argument("--images", type=Path, nargs="*", default=[])
    e = sub.add_parser("export")
    e.add_argument("--pick", default="DepthAnythingV2SmallF16P8")
    p = sub.add_parser("padding")
    p.add_argument("--images", type=Path, nargs="*", default=[])
    args = ap.parse_args()
    if args.command == "fetch":
        fetch()
    elif args.command == "bench":
        bench(args.runs, args.warmup, args.images)
    elif args.command == "padding":
        padding(args.images)
    else:
        export(args.pick)


if __name__ == "__main__":
    main()
