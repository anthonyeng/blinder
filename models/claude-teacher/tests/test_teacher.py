"""Unit tests with a mocked Claude (FakeTransport / fake SDK client). No network, no key, no YOLOE."""

from __future__ import annotations

import asyncio
import json
import re
from pathlib import Path
from types import SimpleNamespace

import pytest
from PIL import Image

from teacher.claude import (
    FALLBACK_BETA,
    NAME_SCHEMA,
    VERIFY_SCHEMA,
    AnthropicTransport,
    CropQuestion,
    Refused,
    Teacher,
    Truncated,
    normalize_name,
    parse_name_json,
    parse_verify_json,
)
from teacher.config import read_api_key
from teacher.cost import CostTracker, Usage, call_cost
from teacher.dataset import DatasetWriter, split_for, yolo_line
from teacher.fake import FakeTransport
from teacher.ground import Box, iou, postprocess
from teacher.images import crop_with_context, load_image, resize_long_side, to_b64
from teacher.pipeline import Pipeline, make_jobs
from teacher.verify import apply_verdicts, chunk, make_questions
from teacher.claude import Verdict


def run(coro):
    return asyncio.run(coro)


# ---------------- A. NAME: parsing + request shape ----------------


def test_normalize_name():
    assert normalize_name("  The Door-Handle. ") == "door-handle"
    assert normalize_name("A  Phone   Charger") == "phone charger"
    assert normalize_name('"Stop sign"') == "stop sign"
    assert normalize_name("") == ""


def test_parse_name_json_dedupes_and_keeps_detail():
    text = json.dumps(
        {
            "objects": [
                {"name": "Door", "detail": "red", "where": "left"},
                {"name": "the door", "detail": "dup", "where": "right"},
                {"name": "phone charger", "detail": "", "where": "desk"},
                {"name": "  ", "detail": "", "where": ""},
            ]
        }
    )
    objs = parse_name_json(text)
    assert [o.name for o in objs] == ["door", "phone charger"]
    assert objs[0].detail == "red"


def _teacher(model="claude-opus-5-5", transport=None):
    return Teacher(transport or FakeTransport(), model, CostTracker(quiet=True))


def test_name_params_structured_output_no_prefill_no_sampling():
    t = _teacher()
    p = t.name_params(to_b64(Image.new("RGB", (64, 48))))
    assert p["output_config"]["format"] == {"type": "json_schema", "schema": NAME_SCHEMA}
    assert p["output_config"]["effort"] == "low"
    assert p["messages"][-1]["role"] == "user"  # no assistant prefill
    for banned in ("temperature", "top_p", "top_k", "thinking", "budget_tokens"):
        assert banned not in p
    assert p["messages"][0]["content"][0]["type"] == "image"
    assert p["system"][0]["cache_control"] == {"type": "ephemeral"}


def test_schemas_are_strict_objects():
    def walk(s):
        if s.get("type") == "object":
            assert s["additionalProperties"] is False
            assert set(s["required"]) == set(s["properties"])
            for v in s["properties"].values():
                walk(v)
        if s.get("type") == "array":
            walk(s["items"])

    walk(NAME_SCHEMA)
    walk(VERIFY_SCHEMA)


def test_fallback_only_on_models_that_support_it():
    ft = FakeTransport()
    run(_teacher("claude-opus-5-5", ft).name("x", to_b64(Image.new("RGB", (32, 32)))))
    run(_teacher("claude-haiku-5-5", ft).name("x", to_b64(Image.new("RGB", (32, 32)))))
    assert [s["use_fallback"] for s in ft.sent] == [True, False]


def test_refusal_raises_and_is_costed():
    ft = FakeTransport(refuse={"bad"})
    t = _teacher(transport=ft)
    with pytest.raises(Refused):
        run(t.name("bad", to_b64(Image.new("RGB", (32, 32)))))
    assert len(t.tracker.records) == 1 and t.tracker.records[0].stop_reason == "refusal"


def test_max_tokens_raises_truncated():
    t = _teacher()
    msg = SimpleNamespace(
        content=[SimpleNamespace(type="text", text='{"objects": [')],
        stop_reason="max_tokens",
        model="claude-opus-5-5",
        usage=SimpleNamespace(input_tokens=10, output_tokens=10),
    )
    with pytest.raises(Truncated):
        t.name_from_message("x", msg)


# ---------------- real transport wiring (fake SDK client) ----------------


class _FakeStream:
    def __init__(self, final):
        self.final = final

    async def __aenter__(self):
        return self

    async def __aexit__(self, *a):
        return False

    async def get_final_message(self):
        return self.final


def test_anthropic_transport_uses_beta_fallback_stream():
    tr = AnthropicTransport("sk-test-not-real")
    calls = []
    final = SimpleNamespace(content=[], stop_reason="end_turn", model="m", usage=None)

    def beta_stream(**kw):
        calls.append(("beta", kw))
        return _FakeStream(final)

    def plain_stream(**kw):
        calls.append(("plain", kw))
        return _FakeStream(final)

    tr.client = SimpleNamespace(
        beta=SimpleNamespace(messages=SimpleNamespace(stream=beta_stream)),
        messages=SimpleNamespace(stream=plain_stream),
    )
    assert run(tr.send({"model": "claude-opus-5-5"}, use_fallback=True, tag="t")) is final
    assert calls[0][0] == "beta"
    assert calls[0][1]["betas"] == [FALLBACK_BETA] and calls[0][1]["fallbacks"] == "default"
    run(tr.send({"model": "claude-haiku-5-5"}, use_fallback=False, tag="t"))
    assert calls[1][0] == "plain" and "fallbacks" not in calls[1][1]


def test_read_api_key(tmp_path, monkeypatch):
    monkeypatch.delenv("ANTHROPIC_API_KEY", raising=False)
    env = tmp_path / ".env"
    env.write_text("FOO=1\nANTHROPIC_API_KEY=\n")
    assert read_api_key(env) == ""
    env.write_text("export ANTHROPIC_API_KEY='abc123'  # comment\n")
    assert read_api_key(env) == "abc123"


# ---------------- B. GROUND glue ----------------


def test_postprocess_threshold_caps_clip_and_tiny():
    names = ["door", "cup"]
    raw = [(0, 0.9, (10, 310, 100, 470))] + [(1, 0.5 - i * 0.01, (i * 20, 0, i * 20 + 15, 15)) for i in range(8)]
    raw += [(0, 0.10, (0, 0, 50, 50)), (1, 0.8, (0, 0, 5, 50)), (0, 0.7, (-20, -5, 700, 300)), (7, 0.9, (0, 0, 9, 9))]
    boxes = postprocess(raw, names, (640, 480), conf=0.15, max_per_name=5, min_side_px=12)
    assert all(b.conf >= 0.15 for b in boxes)
    assert sum(b.name == "cup" for b in boxes) == 5  # capped
    assert not any(b.xyxy == (0, 0, 5, 50) for b in boxes)  # too thin
    clipped = [b for b in boxes if b.conf == 0.7][0]
    assert clipped.xyxy == (0.0, 0.0, 640.0, 300.0)
    assert boxes == sorted(boxes, key=lambda b: b.conf, reverse=True)


def test_postprocess_drops_same_name_duplicates_but_keeps_other_names():
    raw = [
        (0, 0.54, (385, 147, 514, 375)),  # garage door
        (0, 0.44, (363, 92, 532, 393)),  # same door with its frame: contains the first one
        (0, 0.30, (0, 120, 60, 280)),  # a different door
        (1, 0.40, (385, 147, 514, 375)),  # same box, other name: kept for Claude to judge
    ]
    boxes = postprocess(raw, ["garage door", "door"], (640, 427), conf=0.05)
    assert [(b.name, b.conf) for b in boxes] == [("garage door", 0.54), ("door", 0.40), ("garage door", 0.30)]


def test_iou():
    assert iou((0, 0, 10, 10), (0, 0, 10, 10)) == 1.0
    assert iou((0, 0, 10, 10), (20, 20, 30, 30)) == 0.0
    assert abs(iou((0, 0, 10, 10), (5, 0, 15, 10)) - 1 / 3) < 1e-9


# ---------------- C. VERIFY logic ----------------


def test_parse_verify_json_missing_and_bad_answers_are_no():
    text = json.dumps(
        {
            "answers": [
                {"crop": 1, "verdict": "yes", "correct_name": ""},
                {"crop": 2, "verdict": "other", "correct_name": "The Iron Gate"},
                {"crop": 3, "verdict": "other", "correct_name": ""},
                {"crop": 9, "verdict": "yes", "correct_name": ""},
            ]
        }
    )
    v = parse_verify_json(text, [1, 2, 3, 4])
    assert v[1].verdict == "yes"
    assert (v[2].verdict, v[2].correct_name) == ("other", "iron gate")
    assert v[3].verdict == "no"  # 'other' without a name
    assert v[4].verdict == "no"  # unanswered
    assert 9 not in v


def test_apply_verdicts_keeps_confirmed_and_corrected_and_dedupes():
    boxes = [
        Box("door", 0.9, (0, 0, 100, 200)),
        Box("gate", 0.6, (2, 0, 100, 200)),  # same object, later corrected to "door"
        Box("cup", 0.5, (300, 300, 340, 340)),
        Box("sign", 0.4, (400, 10, 480, 60)),
    ]
    verdicts = {1: Verdict(1, "yes"), 2: Verdict(2, "other", "door"), 3: Verdict(3, "no"), 4: Verdict(4, "other", "poster")}
    labels = apply_verdicts(boxes, verdicts)
    assert [(lb.name, lb.status) for lb in labels] == [("door", "confirmed"), ("poster", "corrected")]
    assert labels[1].asked_as == "sign"


def test_make_questions_and_chunk():
    im = Image.new("RGB", (800, 600))
    boxes = [Box(f"thing{i}", 0.5, (i, i, i + 100, i + 80)) for i in range(26)]
    qs = make_questions(im, boxes)
    assert [q.crop for q in qs] == list(range(1, 27))
    groups = chunk(qs, 12)
    assert [len(g) for g in groups] == [12, 12, 2]


def test_verify_params_interleave_question_and_crop():
    t = _teacher()
    qs = [CropQuestion(1, "door", to_b64(Image.new("RGB", (20, 20)))), CropQuestion(2, "cup", to_b64(Image.new("RGB", (20, 20))))]
    content = t.verify_params(qs)["messages"][0]["content"]
    assert content[0] == {"type": "text", "text": 'Crop 1: is this a "door"?'}
    assert content[1]["type"] == "image"
    assert content[-1]["text"].endswith("1, 2.")


# ---------------- images ----------------


def test_resize_and_crop_and_exif(tmp_path):
    big = Image.new("RGB", (4032, 3024))
    assert max(resize_long_side(big, 1568).size) == 1568
    crop = crop_with_context(Image.new("RGB", (1000, 800)), (100, 100, 900, 700))
    assert max(crop.size) <= 384
    tiny = crop_with_context(Image.new("RGB", (1000, 800)), (10, 10, 20, 18))
    assert max(tiny.size) >= 64
    thin = crop_with_context(Image.new("RGB", (1024, 768)), (372, 697, 973, 714))  # lane marking
    assert min(thin.size) >= 16 and max(thin.size) / min(thin.size) <= 6  # 4:1 unless clipped by the image edge
    edge = crop_with_context(Image.new("RGB", (1024, 768)), (0, 766, 1024, 768))
    assert min(edge.size) >= 16
    # EXIF orientation 6 (rotate 90) is applied
    p = tmp_path / "rot.jpg"
    exif = Image.Exif()
    exif[0x0112] = 6
    Image.new("RGB", (300, 200)).save(p, exif=exif)
    assert load_image(p).size == (200, 300)


def test_heic_loads(tmp_path):
    pillow_heif = pytest.importorskip("pillow_heif")
    p = tmp_path / "IMG_0001.HEIC"
    pillow_heif.from_pillow(Image.new("RGB", (2000, 1000), "red")).save(str(p))
    im = load_image(p)
    assert im.size == (1568, 784) and im.mode == "RGB"


# ---------------- D. dataset writing + splits ----------------


def test_yolo_line():
    assert yolo_line(3, (0, 0, 320, 240), (640, 480)) == "3 0.250000 0.250000 0.500000 0.500000"


def test_split_is_deterministic_and_roughly_proportional():
    stems = [f"IMG_{i:04d}" for i in range(2000)]
    splits = [split_for(s, 0.2) for s in stems]
    assert splits == [split_for(s, 0.2) for s in stems]
    assert 0.15 < splits.count("val") / len(splits) < 0.25
    assert all(split_for(s, 0.0) == "train" for s in stems[:50])


def test_dataset_writer_classes_grow_and_images_never_mix(tmp_path):
    from teacher.verify import Label

    w = DatasetWriter(tmp_path, val_frac=0.5)
    im = Image.new("RGB", (640, 480))
    for i in range(20):
        w.write(f"img{i}", im, [Label("door", (0, 0, 64, 48), 0.9, "confirmed", "door")], {"x": i})
    w.write("img_new", im, [Label("phone charger", (10, 10, 50, 50), 0.5, "corrected", "cable")], {})
    w.write("img_empty", im, [], {})
    assert json.loads((tmp_path / "classes.json").read_text())["names"] == ["door", "phone charger"]
    train = {p.stem for p in (tmp_path / "images/train").glob("*.jpg")}
    val = {p.stem for p in (tmp_path / "images/val").glob("*.jpg")}
    assert train and val and not (train & val)
    assert "img_empty" not in train | val and w.done("img_empty")
    for split, stems in (("train", train), ("val", val)):
        assert {p.stem for p in (tmp_path / "labels" / split).glob("*.txt")} == stems
    # reopening keeps indices
    w2 = DatasetWriter(tmp_path)
    assert w2.class_index("phone charger") == 1 and w2.class_index("cup") == 2
    y = w2.write_yaml().read_text()
    assert "nc: 3" in y and '1: "phone charger"' in y


def test_make_jobs_unique_stems():
    jobs = make_jobs([Path("a/IMG_1.HEIC"), Path("a/IMG_1.JPG"), Path("a/my photo.jpg")])
    stems = [j.stem for j in jobs]
    assert len(set(stems)) == 3 and stems[2] == "my_photo"


# ---------------- E. cost math ----------------


def test_call_cost():
    assert call_cost("claude-opus-5-5", Usage(input=1_000_000)) == pytest.approx(4.0)
    assert call_cost("claude-opus-5-5", Usage(output=1_000_000)) == pytest.approx(20.0)
    assert call_cost("claude-haiku-5-5", Usage(input=1_000_000, output=1_000_000)) == pytest.approx(0.60)
    assert call_cost("claude-haiku-5-5", Usage(cache_read=1_000_000)) == pytest.approx(0.01)
    assert call_cost("claude-haiku-5-5", Usage(cache_write=1_000_000)) == pytest.approx(0.125)
    assert call_cost("claude-opus-5-5", Usage(input=1000, output=1000), batch=True) == pytest.approx(0.012)


def test_tracker_running_total_log_and_estimate(tmp_path):
    tr = CostTracker(log_path=tmp_path / "cost.jsonl", quiet=True)
    tr.add(phase="name", image="a", model="claude-haiku-5-5", usage=Usage(input=2000, output=400))
    tr.add(phase="verify", image="a", model="claude-haiku-5-5", usage=Usage(input=3000, output=200))
    tr.add(phase="name", image="b", model="claude-haiku-5-5", usage=Usage(input=1000, output=0))
    lines = [json.loads(x) for x in (tmp_path / "cost.jsonl").read_text().splitlines()]
    assert len(lines) == 3 and lines[-1]["total"] == pytest.approx(tr.total)
    per = tr.per_image()
    assert per["a"] == pytest.approx((5000 * 0.10 + 600 * 0.50) / 1e6)
    mean, total = tr.estimate(1000)
    assert mean == pytest.approx((per["a"] + per["b"]) / 2) and total == pytest.approx(mean * 1000)


# ---------------- end to end with the fake Claude and a fake grounder ----------------


def test_pipeline_end_to_end_with_fakes(tmp_path):
    imgs = tmp_path / "in"
    imgs.mkdir()
    for stem in ("00794645d77184eb", "refuse_me", "plain"):
        Image.new("RGB", (900, 600), "gray").save(imgs / f"{stem}.jpg")

    def fake_ground(image, names):
        return [Box(n, 0.5, (10 + 30 * i, 10, 60 + 30 * i, 80)) for i, n in enumerate(names)]

    out = tmp_path / "out"
    writer = DatasetWriter(out, val_frac=0.0)
    teacher = Teacher(FakeTransport(refuse={"refuse_me"}), "claude-haiku-5-5", CostTracker(log_path=out / "cost_log.jsonl", quiet=True))
    from teacher.images import list_images

    pipe = Pipeline(teacher, fake_ground, writer, concurrency=2, crops_per_request=3)
    outcomes = {o.stem: o for o in run(pipe.run(make_jobs(list_images(imgs))))}
    assert outcomes["refuse_me"].status == "refused"
    good = outcomes["00794645d77184eb"]
    assert good.status == "written"
    names = {lb.name for lb in good.labels}
    assert "metal fence" not in names and "garage" in names and "shed" not in names
    raw = json.loads((out / "raw/00794645d77184eb.json").read_text())
    assert len(raw["verify"]) == 3  # 8 crops / 3 per request
    assert raw["name"]["raw"].startswith('{"objects"')
    assert (out / "data.yaml").is_file() and len((out / "refusals.jsonl").read_text().splitlines()) == 1
    # rerun skips finished photos and makes no new calls
    n_calls = len(teacher.tracker.records)
    run(Pipeline(teacher, fake_ground, writer).run(make_jobs(list_images(imgs))))
    assert len(teacher.tracker.records) == n_calls + 1  # only the refused photo is retried


# ---------------- --batch mode with a fake Message Batches client ----------------


class _FakeBatches:
    """Answers every request with the FakeTransport's canned reply, like a finished batch."""

    def __init__(self, transport):
        self.transport = transport
        self.batches: dict[str, list] = {}
        self.created: list[list] = []

    async def create(self, requests):
        bid = f"msgbatch_{len(self.batches)}"
        self.batches[bid] = list(requests)
        self.created.append(list(requests))
        return SimpleNamespace(id=bid)

    async def retrieve(self, bid):
        counts = SimpleNamespace(processing=0, succeeded=len(self.batches[bid]), errored=0)
        return SimpleNamespace(processing_status="ended", request_counts=counts)

    async def results(self, bid):
        items = []
        for req in self.batches[bid]:
            m = re.match(r"^(w\d+i\d+)(v\d+)?$", req["custom_id"])
            phase = "verify" if m.group(2) else "name"
            stem = self.stems[m.group(1)]
            msg = await self.transport.send(req["params"], use_fallback=False, tag=f"{stem}:{phase}")
            items.append(SimpleNamespace(custom_id=req["custom_id"], result=SimpleNamespace(type="succeeded", message=msg)))

        async def gen():
            for it in items:
                yield it

        return gen()


def test_batch_runner_with_fakes(tmp_path):
    from teacher.batch import BatchRunner
    from teacher.images import list_images

    imgs = tmp_path / "in"
    imgs.mkdir()
    for stem in ("00794645d77184eb", "plain"):
        Image.new("RGB", (900, 600), "gray").save(imgs / f"{stem}.jpg")
    jobs = make_jobs(list_images(imgs))
    ft = FakeTransport()
    batches = _FakeBatches(ft)
    batches.stems = {f"w0i{i}": j.stem for i, j in enumerate(jobs)}
    client = SimpleNamespace(messages=SimpleNamespace(batches=batches))
    tracker = CostTracker(quiet=True)
    teacher = Teacher(ft, "claude-opus-5-5", tracker)
    writer = DatasetWriter(tmp_path / "out", val_frac=0.0)

    def fake_ground(image, names):
        return [Box(n, 0.5, (10 + 30 * i, 10, 60 + 30 * i, 80)) for i, n in enumerate(names)]

    runner = BatchRunner(client, teacher, fake_ground, writer, crops_per_request=5, poll_s=0)
    outcomes = {o.stem: o for o in run(runner.run(jobs))}
    assert outcomes["00794645d77184eb"].status == "written" and outcomes["plain"].status == "written"
    assert len(batches.created) == 2  # one NAME batch, one VERIFY batch
    for reqs in batches.created:  # batch requests can't carry fallbacks/stream
        for r in reqs:
            assert "fallbacks" not in r["params"] and "stream" not in r["params"]
    assert all(r.batch for r in tracker.records)  # billed at half price
    assert json.loads(writer.raw_path("00794645d77184eb").read_text())["batch"] is True


def test_batch_runner_stops_at_hard_budget_and_pipelines(tmp_path):
    from teacher.batch import BatchRunner
    from teacher.claude import Budget
    from teacher.images import list_images

    imgs = tmp_path / "in"
    imgs.mkdir()
    for i in range(30):
        Image.new("RGB", (1024, 768), "gray").save(imgs / f"p{i:02d}.jpg")
    jobs = make_jobs(list_images(imgs))
    ft = FakeTransport()
    batches = _FakeBatches(ft)

    class StemsFromState(dict):
        """custom_id 'w<wave>i<i>' -> the photo saved for that wave in batch_state.json."""

        def __getitem__(self, cid):
            if cid not in self.cache:
                w, i = map(int, re.match(r"w(\d+)i(\d+)", cid).groups())
                self.cache[cid] = runner._state()[f"wave{w}_stems"][i]
            return self.cache[cid]

    batches.stems = StemsFromState()
    batches.stems.cache = {}
    tracker = CostTracker(quiet=True)
    budget = Budget(0.10, tracker)
    teacher = Teacher(ft, "claude-opus-5-5", tracker)
    writer = DatasetWriter(tmp_path / "out", val_frac=0.1, test_frac=0.1)

    def fake_ground(image, names):
        return [Box(n, 0.5, (10 + 30 * i, 10, 60 + 30 * i, 80)) for i, n in enumerate(names)]

    client = SimpleNamespace(messages=SimpleNamespace(batches=batches))
    runner = BatchRunner(client, teacher, fake_ground, writer, poll_s=0, budget=budget, first_wave=5, max_wave=10, initial_cost_per_photo=0.004)
    outcomes = run(runner.run(jobs))
    assert tracker.total <= 0.10
    written = list(writer.out.glob("raw/*.json"))
    assert 5 < len(written) < 30  # several waves, stopped by the budget before the end
    assert {o.status for o in outcomes} <= {"written", "no_labels", "budget"}
    assert "test: images/test" in (writer.out / "data.yaml").read_text()
    # every written photo got its own canned answers (custom_id mapping survived pipelining)
    for p in written:
        rec = json.loads(p.read_text())
        assert rec["stem"] == p.stem and rec["name"]["objects"]


def test_three_way_split():
    stems = [f"IMG_{i:05d}" for i in range(5000)]
    splits = [split_for(s, 0.1, 0.1) for s in stems]
    for name in ("test", "val"):
        assert 0.08 < splits.count(name) / len(splits) < 0.12
    # adding a test split never moves a test image anywhere else, and val images stay out of train
    assert all(split_for(s, 0.1, 0.1) == "test" for s, sp in zip(stems, splits) if sp == "test")


def test_pipeline_budget_exhausted_skips(tmp_path):
    from teacher.claude import Budget
    from teacher.images import list_images

    imgs = tmp_path / "in"
    imgs.mkdir()
    Image.new("RGB", (900, 600), "gray").save(imgs / "a.jpg")
    tracker = CostTracker(quiet=True)
    teacher = Teacher(FakeTransport(), "claude-opus-5-5", tracker, budget=Budget(0.001, tracker))
    writer = DatasetWriter(tmp_path / "out")
    outcomes = run(Pipeline(teacher, lambda im, n: [], writer).run(make_jobs(list_images(imgs))))
    assert outcomes[0].status == "budget" and tracker.total == 0
