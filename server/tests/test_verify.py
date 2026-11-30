"""Claude live verifier (blinder/verify): box math and drawing, Claude's JSON, the hourly budget,
the back-off while the API refuses, and the "verified" packet / training log. Claude is mocked."""

from __future__ import annotations

import base64
import io
import json
import uuid
from types import SimpleNamespace
from typing import Any

import anthropic
import httpx
import pytest
from PIL import Image

from blinder.config import Settings
from blinder.verify.boxes import (
    clean_box,
    crop_box,
    draw_numbered,
    fit_size,
    iou,
    pixel_to_normalized,
    to_pixels,
)
from blinder.verify.claude import (
    PROBE_SECONDS,
    SCHEMA,
    Budget,
    ClaudeVerifier,
    Gate,
    Numbered,
    parse_verdict,
    price_of,
    user_text,
)
from blinder.verify.service import (
    VerifyService,
    english_name,
    log_records,
    number_items,
    verified_packet,
)

PHONE = Numbered(1, "phone", "cell phone", 0.83, "yolo", [0.1, 0.5, 0.3, 0.6])
BOWL = Numbered(2, "bowl", "bowl", 1.0, "yolo", [0.6, 0.2, 0.8, 0.4])


class Clock:
    def __init__(self) -> None:
        self.now = 1000.0

    def __call__(self) -> float:
        return self.now


# ---------------------------------------------------------------------- boxes
def test_iou() -> None:
    assert iou([0, 0, 1, 1], [0, 0, 1, 1]) == 1.0
    assert iou([0, 0, 0.5, 1], [0.5, 0, 1, 1]) == 0.0
    assert iou([0, 0, 0.5, 0.5], [0.25, 0.25, 0.75, 0.75]) == pytest.approx(0.0625 / 0.4375)
    assert iou(None, [0, 0, 1, 1]) == 0.0


def test_clean_box_clamps_and_rejects() -> None:
    assert clean_box([-0.1, 0.2, 0.5, 1.3]) == [0.0, 0.2, 0.5, 1.0]
    assert clean_box([0.5, 0.2, 0.4, 0.9]) is None  # x2 < x1
    assert clean_box([0.1, 0.1, 0.11, 0.11]) is None  # too small
    assert clean_box([0.1, 0.1, 0.2]) is None
    assert clean_box("0.1,0.1,0.2,0.2") is None
    assert clean_box([0.1, "a", 0.2, 0.2]) is None


def test_fit_size_downscales_the_long_side_only() -> None:
    assert fit_size(1080, 1920) == (576, 1024)
    assert fit_size(1920, 1080) == (1024, 576)
    assert fit_size(640, 480) == (640, 480)  # never enlarged


def test_missed_boxes_from_pixels_or_fractions() -> None:
    assert pixel_to_normalized([57.6, 102.4, 288, 512], 576, 1024) == [0.1, 0.1, 0.5, 0.5]
    assert pixel_to_normalized([0.1, 0.1, 0.5, 0.5], 576, 1024) == [0.1, 0.1, 0.5, 0.5]
    assert pixel_to_normalized([0, 0, 2000, 3000], 576, 1024) == [0.0, 0.0, 1.0, 1.0]
    assert pixel_to_normalized([10, 10], 576, 1024) is None


def test_crop_box_pads_and_clamps() -> None:
    assert crop_box([0.2, 0.2, 0.4, 0.6]) == [0.18, 0.16, 0.42, 0.64]
    assert crop_box([0.0, 0.0, 1.0, 1.0]) == [0.0, 0.0, 1.0, 1.0]
    assert to_pixels([0.1, 0.1, 0.5, 0.5], 576, 1024) == (58, 102, 288, 512)
    assert to_pixels([0.5, 0.5, 0.5001, 0.5001], 100, 100) == (50, 50, 51, 51)  # at least 1 px


def test_numbered_boxes_are_drawn_where_the_box_is() -> None:
    image = Image.new("RGB", (576, 1024), "gray")
    drawn = draw_numbered(image, [(1, [0.1, 0.5, 0.3, 0.6]), (2, [0.0, 0.0, 0.2, 0.1])])
    assert drawn.size == image.size and image.getpixel((57, 600)) == (128, 128, 128)  # original untouched
    left, top, right, bottom = to_pixels([0.1, 0.5, 0.3, 0.6], 576, 1024)
    assert drawn.getpixel((left, (top + bottom) // 2)) != (128, 128, 128)  # the left edge is drawn
    assert drawn.getpixel(((left + right) // 2, (top + bottom) // 2)) == (128, 128, 128)  # inside is not
    # a box at the very top still gets its tag inside the image
    assert drawn.getpixel((3, 3)) != (128, 128, 128)


# ---------------------------------------------------------------------- Claude's JSON
def test_user_text_lists_the_detector_names() -> None:
    text = user_text([PHONE, BOWL], 576, 1024)
    assert "576x1024" in text and "1. cell phone (83%)" in text and "2. bowl (100%)" in text
    assert "no boxes" in user_text([], 576, 1024)


def test_schema_is_strict() -> None:
    assert SCHEMA["additionalProperties"] is False
    for key in ("boxes", "missed"):
        assert SCHEMA["properties"][key]["items"]["additionalProperties"] is False


def test_parse_keeps_only_well_formed_answers() -> None:
    data = {
        "boxes": [
            {"n": 1, "label": "Wallet.", "correct": False, "confidence": 0.9},
            {"n": 1, "label": "again", "correct": True, "confidence": 0.9},  # duplicate number
            {"n": 7, "label": "ghost", "correct": True, "confidence": 0.9},  # not a box we sent
            {"n": 2, "label": "bird_statue", "correct": False, "confidence": 1.7},
        ],
        "missed": [
            {"label": "Headphones", "box": [300, 600, 450, 760], "confidence": 0.8},
            {"label": "nothing", "box": [0, 0, 100, 100], "confidence": 0.8},
            {"label": "bad box", "box": [1, 2], "confidence": 0.8},
        ]
        + [{"label": f"thing {i}", "box": [0, 0, 100, 100], "confidence": 0.5} for i in range(9)],
    }
    verdict = parse_verdict(data, [PHONE, BOWL], 576, 1024)
    assert verdict is not None
    assert [(v.n, v.label, v.correct, v.confidence) for v in verdict.boxes] == [
        (1, "wallet", False, 0.9),
        (2, "bird statue", False, 1.0),
    ]
    assert verdict.missed[0].label == "headphones"
    assert verdict.missed[0].box == pytest.approx([300 / 576, 600 / 1024, 450 / 576, 760 / 1024], abs=1e-4)
    assert len(verdict.missed) == 5  # at most 5
    assert parse_verdict(["not", "a", "dict"], [PHONE], 576, 1024) is None


def test_parse_drops_labels_the_safety_filter_blocks() -> None:
    from blinder.ask.safety import default_filter

    data = {"boxes": [{"n": 1, "label": "safe path", "correct": False, "confidence": 0.9}], "missed": []}
    verdict = parse_verdict(data, [PHONE], 576, 1024, default_filter())
    assert verdict is not None and verdict.boxes == []


# ---------------------------------------------------------------------- money
def test_price_per_model() -> None:
    usage = {"input": 1_000_000, "output": 1_000_000}
    assert price_of("claude-haiku-5-5", usage) == pytest.approx(0.60)
    assert price_of("claude-sonnet-5-5", usage) == pytest.approx(12.0)
    assert price_of("claude-unknown", usage) == pytest.approx(24.0)  # unknown: priced like Opus
    assert price_of("claude-haiku-5-5", {"cache_read": 1_000_000}) == pytest.approx(0.01)


def test_budget_is_a_rolling_hour() -> None:
    clock = Clock()
    budget = Budget(2.0, clock)
    budget.add(1.5)
    assert budget.allowed()
    clock.now += 1800
    budget.add(0.6)
    assert not budget.allowed() and budget.last_hour() == pytest.approx(2.1)
    clock.now += 1801  # the first 1.5 is now older than an hour
    assert budget.allowed() and budget.last_hour() == pytest.approx(0.6)
    assert budget.total_usd == pytest.approx(2.1) and budget.calls == 2


# ---------------------------------------------------------------------- the mocked API
def _bad_request(message: str) -> anthropic.BadRequestError:
    request = httpx.Request("POST", "https://api.anthropic.com/v1/messages")
    response = httpx.Response(400, request=request, json={"error": {"message": message}})
    return anthropic.BadRequestError(message, response=response, body=None)


class FakeMessages:
    def __init__(self) -> None:
        self.calls: list[dict[str, Any]] = []
        self.error: BaseException | None = None
        self.answer: dict[str, Any] = {"boxes": [], "missed": []}
        self.stop_reason = "end_turn"

    async def create(self, **params: Any) -> Any:
        self.calls.append(params)
        if self.error is not None:
            raise self.error
        return SimpleNamespace(
            model=params["model"],
            stop_reason=self.stop_reason,
            content=[SimpleNamespace(type="text", text=json.dumps(self.answer))],
            usage=SimpleNamespace(
                input_tokens=1500, output_tokens=200, cache_read_input_tokens=0, cache_creation_input_tokens=0
            ),
        )


def _verifier(clock: Clock, **settings: Any) -> tuple[ClaudeVerifier, FakeMessages]:
    messages = FakeMessages()
    client = SimpleNamespace(messages=messages, beta=SimpleNamespace(messages=messages))
    verifier = ClaudeVerifier(Settings(_env_file=None, **settings), client=client, clock=clock)  # type: ignore[call-arg]
    return verifier, messages


async def test_check_sends_one_structured_haiku_call() -> None:
    clock = Clock()
    verifier, messages = _verifier(clock)
    messages.answer = {
        "boxes": [{"n": 1, "label": "wallet", "correct": False, "confidence": 0.9}],
        "missed": [],
    }
    result = await verifier.check("aGk=", 576, 1024, [PHONE])
    assert result is not None and result.verdict is not None and result.verdict.boxes[0].label == "wallet"
    (params,) = messages.calls
    assert params["model"] == "claude-haiku-5-5"
    assert params["output_config"]["format"] == {"type": "json_schema", "schema": SCHEMA}
    assert params["output_config"]["effort"] == "low"
    assert "temperature" not in params and "budget_tokens" not in json.dumps(params.get("thinking", {}))
    assert params["messages"][-1]["role"] == "user"  # no assistant prefill
    content = params["messages"][0]["content"]
    assert content[0]["type"] == "image" and "1. cell phone (83%)" in content[1]["text"]
    assert result.usd == pytest.approx((1500 * 0.10 + 200 * 0.50) / 1e6)


async def test_sonnet_gets_the_refusal_fallback() -> None:
    verifier, messages = _verifier(Clock(), verify_model="claude-sonnet-5-5")
    await verifier.check("aGk=", 576, 1024, [PHONE])
    assert messages.calls[0]["fallbacks"] == "default" and messages.calls[0]["thinking"] == {
        "type": "between_tools"
    }


async def test_refusal_or_truncation_gives_no_verdict_but_is_paid_for() -> None:
    verifier, messages = _verifier(Clock())
    messages.stop_reason = "refusal"
    result = await verifier.check("aGk=", 576, 1024, [PHONE])
    assert result is not None and result.verdict is None and verifier.budget.calls == 1


async def test_over_budget_skips_the_call() -> None:
    verifier, messages = _verifier(Clock(), verify_max_usd_per_hour=0.0001)
    assert await verifier.check("aGk=", 576, 1024, [PHONE]) is not None  # 0.00025 USD: now over
    assert await verifier.check("aGk=", 576, 1024, [PHONE]) is None
    assert len(messages.calls) == 1


async def test_usage_limit_backs_off_quietly_and_probes() -> None:
    clock = Clock()
    verifier, messages = _verifier(clock)
    messages.error = _bad_request("You have reached your specified API usage limits.")
    assert await verifier.check("aGk=", 576, 1024, [PHONE]) is None
    assert verifier.gate.reason == "usage limit reached"
    for _ in range(50):  # every 2 s for 100 s: no more calls
        clock.now += 2
        assert await verifier.check("aGk=", 576, 1024, [PHONE]) is None
    assert len(messages.calls) == 1
    clock.now += PROBE_SECONDS  # probe time: one tiny call, still refused
    assert await verifier.check("aGk=", 576, 1024, [PHONE]) is None
    assert (
        len(messages.calls) == 2
        and messages.calls[1]["max_tokens"] == 8
        and "system" not in messages.calls[1]
    )
    messages.error = None  # the limit is lifted
    clock.now += PROBE_SECONDS
    result = await verifier.check("aGk=", 576, 1024, [PHONE])
    assert result is not None and verifier.gate.open
    assert [c["max_tokens"] for c in messages.calls[2:]] == [8, 900]  # probe, then the real check


def test_other_errors_back_off_exponentially() -> None:
    clock = Clock()
    gate = Gate(clock)
    gate.failed(anthropic.APIConnectionError(request=httpx.Request("POST", "https://x")))
    assert not gate.due() and not gate.needs_probe
    clock.now += 5
    assert gate.due()
    gate.failed(anthropic.APIConnectionError(request=httpx.Request("POST", "https://x")))
    clock.now += 5
    assert not gate.due()  # 10 s now
    gate.succeeded()
    assert gate.open


# ---------------------------------------------------------------------- packets and the log
def test_number_items_takes_boxed_items_in_order() -> None:
    items = [
        {"id": "phone", "conf": 0.83, "box": [0.1, 0.5, 0.3, 0.6], "src": "yolo"},
        {"id": "kitchen", "conf": 0.9, "box": None, "src": "vision"},
        {"id": "door_handle", "conf": 0.5, "box": [0.4, 0.4, 0.5, 0.5], "src": "open"},
        {"id": "exit_sign", "conf": 0.7, "box": [0.4, 0.1, 0.6, 0.2], "src": "vision", "text": "EXIT"},
        {"conf": 0.9, "box": [0, 0, 1, 1]},
    ]
    numbered = number_items(items)
    assert [(b.n, b.name, b.src) for b in numbered] == [
        (1, english_name("phone"), "yolo"),
        (2, "door handle", "open"),
        (3, 'sign "EXIT"', "vision"),
    ]
    assert number_items([{"id": "x", "conf": 1, "box": [0, 0, 0.5, 0.5]}] * 20)[-1].n == 12


def _result() -> Any:
    from blinder.verify.claude import BoxVerdict, CallResult, Missed, Verdict

    verdict = Verdict(
        boxes=[BoxVerdict(1, "wallet", False, 0.9), BoxVerdict(2, "bowl", True, 0.8)],
        missed=[Missed("headphones", [0.5, 0.6, 0.8, 0.75], 0.7)],
    )
    return CallResult(verdict, 0.0003, 900.0, {}, "end_turn", "claude-haiku-5-5")


def test_verified_packet_and_log_records() -> None:
    packet = verified_packet(1764540000000, "phone-abc", [PHONE, BOWL], _result())
    assert packet["t"] == 1764540000000 and packet["phone"] == "phone-abc"
    assert packet["items"] == [
        {"box": PHONE.box, "label": "wallet", "conf": 0.9, "was": "phone", "src": "yolo", "correct": False},
        {"box": BOWL.box, "label": "bowl", "conf": 0.8, "was": "bowl", "src": "yolo", "correct": True},
        {
            "box": [0.5, 0.6, 0.8, 0.75],
            "label": "headphones",
            "conf": 0.7,
            "was": None,
            "src": None,
            "correct": None,
        },
    ]
    assert len(json.dumps(packet)) < 15_000  # fits one LiveKit data packet
    device = uuid.uuid4()
    records = log_records({"t": 1}, [PHONE, BOWL], _result(), device)
    assert [(r["kind"], r["original"], r["claude"], r["correct"]) for r in records] == [
        ("box", "phone", "wallet", False),
        ("box", "bowl", "bowl", True),
        ("missed", None, "headphones", None),
    ]
    assert records[0]["crop"] == crop_box(PHONE.box) and records[0]["device"] == str(device)


def test_training_log_writes_jsonl_and_hard_crops(tmp_path: Any) -> None:
    settings = Settings(_env_file=None, verify_save_frames=True)  # type: ignore[call-arg]
    verifier, _ = _verifier(Clock())
    service = VerifyService(settings, None, verifier, log_dir=tmp_path)
    records = log_records({"t": 1}, [PHONE, BOWL], _result(), None)
    service._write_log(records, Image.new("RGB", (1080, 1920), "white"))
    (log_file,) = tmp_path.glob("*.jsonl")
    lines = [json.loads(line) for line in log_file.read_text().splitlines()]
    assert len(lines) == 3
    crops = sorted(p.name for p in (tmp_path / "crops").iterdir())
    assert len(crops) == 2  # the wrong name and the missed object, not the correct bowl
    assert "image" not in lines[1] and lines[0]["image"].startswith("crops/")
    crop = Image.open(tmp_path / lines[0]["image"])
    left, top, right, bottom = to_pixels(crop_box(PHONE.box), 1080, 1920)
    assert crop.size == (right - left, bottom - top)


def test_frames_are_not_kept_by_default(tmp_path: Any) -> None:
    verifier, _ = _verifier(Clock())
    service = VerifyService(Settings(_env_file=None), None, verifier, log_dir=tmp_path)  # type: ignore[call-arg]
    service._write_log(log_records({"t": 1}, [PHONE, BOWL], _result(), None), Image.new("RGB", (10, 10)))
    assert not (tmp_path / "crops").exists() and len(list(tmp_path.glob("*.jsonl"))) == 1


def test_prepared_image_is_small_and_numbered() -> None:
    from blinder.verify.service import prepare_image

    class Frame:
        def convert(self, _kind: Any) -> Any:
            rgb = Image.new("RGB", (1080, 1920), "gray").tobytes()
            return SimpleNamespace(data=rgb, width=1080, height=1920)

    rtc = SimpleNamespace(VideoBufferType=SimpleNamespace(RGB24=1))
    image_b64, width, height, full = prepare_image(rtc, Frame(), None, [PHONE])
    assert (width, height) == (576, 1024) and full.size == (1080, 1920)
    sent = Image.open(io.BytesIO(base64.b64decode(image_b64)))
    assert sent.size == (576, 1024) and sent.format == "JPEG"
