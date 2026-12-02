"""Real models on real images (slow; `make test-models`). Skipped automatically in CI.

Images: Ultralytics' own sample photos (bus.jpg, zidane.jpg) and text we render ourselves.
"""

from __future__ import annotations

from pathlib import Path

import numpy as np
import pytest

pytestmark = pytest.mark.models


@pytest.fixture(scope="module")
def samples() -> dict[str, np.ndarray]:
    cv2 = pytest.importorskip("cv2")
    ultralytics = pytest.importorskip("ultralytics")
    assets = Path(ultralytics.__file__).parent / "assets"
    return {name: cv2.imread(str(assets / f"{name}.jpg")) for name in ("bus", "zidane")}


def render(text: str, size: int = 90) -> np.ndarray:
    """Black text on a light sign, like a photo of a door sign (Arabic shaped for display)."""
    from PIL import Image, ImageDraw, ImageFont

    arabic = any("\u0600" <= ch <= "\u06ff" for ch in text)
    if arabic:
        arabic_reshaper = pytest.importorskip("arabic_reshaper")
        bidi = pytest.importorskip("bidi")
        text = bidi.get_display(arabic_reshaper.reshape(text))
        font_path = "/System/Library/Fonts/Supplemental/Arial Unicode.ttf"
    else:
        font_path = "/System/Library/Fonts/Supplemental/Arial Bold.ttf"
    if not Path(font_path).exists():
        pytest.skip("macOS fonts not available")
    font = ImageFont.truetype(font_path, size)
    left, top, right, bottom = font.getbbox(text)
    image = Image.new("RGB", (right - left + 160, bottom - top + 120), (235, 232, 220))
    ImageDraw.Draw(image).text((80 - left, 60 - top), text, font=font, fill=(20, 20, 20))
    return np.asarray(image)[:, :, ::-1].copy()


def test_yolo_finds_the_bus_and_people(samples: dict[str, np.ndarray], tmp_path: Path) -> None:
    from blinder.config import get_settings
    from blinder.vision.yolo import ObjectDetector, ensure_weights

    settings = get_settings()
    weights = ensure_weights(settings.yolo_model, settings.models_dir / "yolo")
    detector = ObjectDetector(weights, settings.door_model, "auto", False, 0.35)
    labels = {o["label"] for o in detector.detect(samples["bus"])}
    assert {"bus", "person"} <= labels
    for obj in detector.detect(samples["bus"]):
        assert all(0.0 <= v <= 1.0 for v in obj["box"])


def test_face_guard_blurs_real_faces(samples: dict[str, np.ndarray]) -> None:
    from blinder.vision.faces import FaceBlurrer

    guard = FaceBlurrer()
    faces = guard.detect(samples["zidane"])
    assert len(faces) >= 1
    blurred, count = guard.blur(samples["zidane"])
    x, y, w, h = faces[0]
    assert count == len(faces)
    assert (
        np.abs(
            blurred[y : y + h, x : x + w].astype(int) - samples["zidane"][y : y + h, x : x + w].astype(int)
        ).mean()
        > 5
    )
    assert guard.detect(blurred) == [] or len(guard.detect(blurred)) < len(faces)


def test_siglip_matches_meaning(samples: dict[str, np.ndarray]) -> None:
    from blinder.config import get_settings
    from blinder.vision.siglip import SiglipEmbedder

    settings = get_settings()
    embedder = SiglipEmbedder(settings.siglip_model, "auto", settings.models_dir / "hf")
    image = embedder.embed_image(samples["bus"][:, :, ::-1].copy())

    def prob(text: str) -> float:
        return embedder.match_probability(float(np.dot(image, embedder.embed_text(text))))

    assert prob("a photo of a bus") > prob("a photo of an elephant") * 5
    assert prob("une photo d'un bus") > prob("une photo d'un éléphant")  # multilingual


@pytest.mark.parametrize(
    ("text", "expected"),
    [("EXIT 214", "EXIT"), ("PHARMACIE", "PHARMACIE"), ("صيدلية", "صيدليه")],
)
def test_paddleocr_reads_en_fr_ar(text: str, expected: str) -> None:
    pytest.importorskip("paddleocr")
    from blinder.ask.textnorm import normalize_arabic
    from blinder.vision.ocr import OcrEngine

    engine = _engine(OcrEngine)
    result = engine.read(render(text))
    assert result.lines, "no text found"
    assert expected in normalize_arabic(result.text.upper()), result.text
    assert result.confidence is not None and result.confidence > 0.6


_ENGINE: dict[str, object] = {}


def _engine(cls: type) -> object:
    if "ocr" not in _ENGINE:
        _ENGINE["ocr"] = cls()
    return _ENGINE["ocr"]


def test_the_face_guard_leaves_the_test_set_dog_alone(samples: dict[str, np.ndarray]) -> None:
    """The last wrong answer of tests/report/results.md: YuNet blurred the dog of proxy-08-ar, so
    nothing could name it. With the animal check (real YOLO11n) the dog stays visible, and a real
    person's face is still blurred."""
    import time

    cv2 = pytest.importorskip("cv2")
    pytest.importorskip("ultralytics")
    from blinder.config import get_settings
    from blinder.vision.faces import FaceBlurrer

    guard = FaceBlurrer.for_server(get_settings())
    assert guard.animals is not None
    dog = cv2.imread(str(Path(__file__).parent / "assets" / "proxy-08-ar-dog.jpg"))
    assert len(guard.detect(dog)) == 1
    guard.blur(dog)  # loads the model
    started = time.perf_counter()
    out, count = guard.blur(dog)
    blur_ms = (time.perf_counter() - started) * 1000
    assert count == 0 and np.array_equal(out, dog)
    started = time.perf_counter()
    guard.detect(dog)
    yunet_ms = (time.perf_counter() - started) * 1000
    print(f"face guard on the dog frame: YuNet {yunet_ms:.0f} ms, with the animal check {blur_ms:.0f} ms")
    assert blur_ms < 500
    people = samples["zidane"]  # two men: every face is still blurred
    assert guard.blur(people)[1] == len(guard.detect(people)) >= 1
