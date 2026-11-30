"""Loading photos (JPEG/PNG/HEIC), resizing for Claude, base64, and crops for verification."""

from __future__ import annotations

import base64
import io
import shutil
import subprocess
import tempfile
from pathlib import Path

from PIL import Image, ImageOps

IMAGE_EXTS = {".jpg", ".jpeg", ".png", ".webp", ".bmp", ".heic", ".heif"}
HEIC_EXTS = {".heic", ".heif"}
MAX_SIDE = 1568  # Claude downsizes anything larger anyway; sending less saves tokens
CROP_SIDE = 224  # verification crops: ~70 tokens, ~6 KB each (uploads are the slow part of a batch run)

try:  # pillow-heif lets Pillow open iPhone HEIC photos directly
    from pillow_heif import register_heif_opener

    register_heif_opener()
    HAVE_PILLOW_HEIF = True
except ImportError:  # fall back to macOS `sips`
    HAVE_PILLOW_HEIF = False


def list_images(folder: Path) -> list[Path]:
    return sorted(
        p for p in folder.iterdir() if p.is_file() and p.suffix.lower() in IMAGE_EXTS and not p.name.startswith(".")
    )


def _open_heic_with_sips(path: Path) -> Image.Image:
    if shutil.which("sips") is None:
        raise RuntimeError(f"cannot open {path.name}: install pillow-heif (or run on macOS for `sips`)")
    with tempfile.TemporaryDirectory() as tmp:
        out = Path(tmp) / (path.stem + ".jpg")
        subprocess.run(
            ["sips", "-s", "format", "jpeg", str(path), "--out", str(out)],
            check=True,
            capture_output=True,
        )
        with Image.open(out) as im:
            im.load()
            return im.copy()


def load_image(path: Path, max_side: int = MAX_SIDE) -> Image.Image:
    """RGB image, EXIF orientation applied, long side <= max_side."""
    if path.suffix.lower() in HEIC_EXTS and not HAVE_PILLOW_HEIF:
        im = _open_heic_with_sips(path)
    else:
        with Image.open(path) as raw:
            raw.load()
            im = raw.copy()
    im = ImageOps.exif_transpose(im).convert("RGB")
    return resize_long_side(im, max_side)


def resize_long_side(im: Image.Image, max_side: int) -> Image.Image:
    w, h = im.size
    if max(w, h) <= max_side:
        return im
    scale = max_side / max(w, h)
    return im.resize((max(1, round(w * scale)), max(1, round(h * scale))), Image.Resampling.LANCZOS)


def jpeg_bytes(im: Image.Image, quality: int = 88) -> bytes:
    buf = io.BytesIO()
    im.save(buf, format="JPEG", quality=quality)
    return buf.getvalue()


def to_b64(im: Image.Image, quality: int = 75) -> str:
    return base64.standard_b64encode(jpeg_bytes(im, quality)).decode("ascii")


def crop_with_context(
    im: Image.Image, xyxy: tuple[float, float, float, float], pad: float = 0.12, side: int = CROP_SIDE
) -> Image.Image:
    """The box plus a little surrounding context (helps Claude judge what it is)."""
    x1, y1, x2, y2 = xyxy
    bw, bh = x2 - x1, y2 - y1
    px, py = bw * pad, bh * pad
    # Very thin boxes (a lane marking, a cable) get more context on their short side, so the crop
    # is at most 4:1; the API rejects images only a few pixels high.
    if bh < bw / 4:
        py = max(py, (bw / 4 - bh) / 2)
    if bw < bh / 4:
        px = max(px, (bh / 4 - bw) / 2)
    w, h = im.size
    box = (
        max(0, int(x1 - px)),
        max(0, int(y1 - py)),
        min(w, int(round(x2 + px))),
        min(h, int(round(y2 + py))),
    )
    crop = im.crop(box)
    if max(crop.size) < 64:  # upscale tiny crops a little so they are legible
        scale = 64 / max(crop.size)
        crop = crop.resize((max(1, round(crop.width * scale)), max(1, round(crop.height * scale))))
    crop = resize_long_side(crop, side)
    if min(crop.size) < 16:  # still thin (box at the image edge): pad onto a grey canvas
        canvas = Image.new("RGB", (max(16, crop.width), max(16, crop.height)), (128, 128, 128))
        canvas.paste(crop, ((canvas.width - crop.width) // 2, (canvas.height - crop.height) // 2))
        crop = canvas
    return crop
