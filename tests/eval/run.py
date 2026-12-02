# ruff: noqa: E501  (result rows are clearer on one line)
"""Replay the test set through the REAL pipeline and record every result.

For each walk:
  1. its frames go through the real ingest (OpenCV frame pick, dark fix, face guard),
  2. every kept frame goes through the real workers (PaddleOCR, YOLO, SigLIP 2),
  3. each question is asked at its moment ("at" seconds into the walk) through the real
     /ask pipeline: time words, hybrid search, confidence, Claude, "safe" filter, ElevenLabs.
Time is simulated: the walk is placed in the recent past, and questions carry their own
"received_at", so a 3-minute walk takes as long as the models need, not 3 minutes.

It uses its own database (`blinder_eval`), an embedded Qdrant and a local image folder,
so it never touches the live system or its retention job.

Usage (from server/):
    uv run --extra vision --extra ocr python ../tests/eval/run.py --threshold 0      # calibration run
    uv run --extra vision --extra ocr python ../tests/eval/run.py --threshold 0.20   # confirmation run (the calibrated threshold)
Options: --testset DIR (default tests/testset), --only synthetic|walks, --no-tts, --limit N
"""

from __future__ import annotations

import argparse
import asyncio
import json
import os
import platform
import subprocess
import sys
import time
import uuid
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Any

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "server"))

import cv2  # noqa: E402
import yaml  # noqa: E402

from blinder.ask.safety import default_filter  # noqa: E402
from blinder.ask.textnorm import normalize_for_rules  # noqa: E402
from blinder.config import Settings  # noqa: E402

EVAL_DB = "blinder_eval"


# ---------------------------------------------------------------- test set loading
def load_walks(testset: Path, only: str | None) -> list[dict[str, Any]]:
    walks = []
    roots = []
    if only in (None, "walks"):
        roots.append(("recorded", testset / "walks"))
    if only in (None, "synthetic"):
        roots.append(("synthetic", testset / "synthetic" / "build" / "walks"))
    for source, root in roots:
        if not root.exists():
            continue
        for folder in sorted(p for p in root.iterdir() if (p / "questions.yaml").exists()):
            walk = json.loads((folder / "walk.json").read_text())
            questions = yaml.safe_load((folder / "questions.yaml").read_text())
            walks.append(
                {
                    "id": folder.name,
                    "dir": folder,
                    "source": source,
                    "frames": walk["frames"],
                    "questions": questions["questions"],
                    "split": walk.get("split"),
                }
            )
    return walks


def answer_is_correct(expect: dict[str, Any], answer: str, said_not_sure: bool) -> bool:
    if expect["kind"] == "unseen":
        return said_not_sure
    if said_not_sure:
        return False
    text = normalize_for_rules(answer)
    text = text.replace("é", "e").replace("è", "e").replace("ê", "e").replace("à", "a").replace("ç", "c")
    for group in expect.get("answer_any", []):
        words = [normalize_for_rules(w).replace("é", "e").replace("è", "e").replace("ê", "e") for w in group]
        if all(w in text for w in words):
            return True
    return False


def git_commit() -> str:
    result = subprocess.run(
        ["git", "rev-parse", "--short", "HEAD"],  # noqa: S607 - only records the commit hash in run.json
        capture_output=True,
        text=True,
        cwd=REPO,
        check=False,
    )
    return result.stdout.strip()


# ---------------------------------------------------------------- services
async def recreate_db(base_url: str) -> str:
    import asyncpg

    plain = base_url.replace("postgresql+asyncpg://", "postgresql://")
    conn = await asyncpg.connect(plain)
    try:
        await conn.execute(f"DROP DATABASE IF EXISTS {EVAL_DB} WITH (FORCE)")
        await conn.execute(f"CREATE DATABASE {EVAL_DB}")
    finally:
        await conn.close()
    return base_url.rsplit("/", 1)[0] + f"/{EVAL_DB}"


def migrate(url: str) -> None:
    from alembic.config import Config

    from alembic import command

    config = Config(str(REPO / "server" / "alembic.ini"))
    config.set_main_option("script_location", str(REPO / "server" / "alembic"))
    config.attributes["database_url"] = url
    command.upgrade(config, "head")


class CollectingBus:
    """In-process bus that also remembers every frames.kept message."""

    def __init__(self) -> None:
        self.kept: list[dict[str, Any]] = []

    async def start(self) -> None: ...
    async def stop(self) -> None: ...
    async def ping(self) -> bool:
        return True

    async def publish(self, topic: str, message: dict[str, Any], key: str | None = None) -> None:
        if topic == "frames.kept":
            self.kept.append(message)

    async def consume(self, *args: Any, **kwargs: Any) -> None:
        await asyncio.Event().wait()


async def build(args: argparse.Namespace, out: Path) -> dict[str, Any]:
    from pydantic import SecretStr

    from blinder.ask.llm import ClaudeClient
    from blinder.ask.pipeline import AskPipeline
    from blinder.ask.search import Retriever
    from blinder.db.session import Database
    from blinder.ingest.service import IngestService
    from blinder.storage.images import LocalImageStore
    from blinder.storage.vectors import VectorStore
    from blinder.tts.elevenlabs import ElevenLabs
    from blinder.vision.faces import FaceBlurrer
    from blinder.vision.siglip import SiglipEmbedder
    from blinder.workers.kinds import EmbedWorker, ObjectWorker, OcrWorker

    base = Settings()  # reads the repo .env (API keys, model names)
    url = await recreate_db(base.database_url)
    await asyncio.to_thread(migrate, url)  # Alembic runs its own event loop: keep it off ours
    settings = base.model_copy(
        update={
            "database_url": url,
            "storage_backend": "local",
            "data_dir": out / "data",
            "confidence_threshold": args.threshold,
            "elevenlabs_api_key": None if args.no_tts else base.elevenlabs_api_key,
            "mode": "full",
        }
    )
    if args.no_tts:
        settings.elevenlabs_api_key = None
    _ = SecretStr
    db = Database(url, pool_size=4)
    images = LocalImageStore(settings.data_dir / "images")
    await images.ensure_ready()
    vectors = VectorStore(None, settings.data_dir / "qdrant")
    bus = CollectingBus()
    print("loading SigLIP 2 ...", flush=True)
    embedder = await asyncio.to_thread(
        SiglipEmbedder, settings.siglip_model, settings.yolo_device, settings.models_dir / "hf"
    )
    await vectors.ensure_collection(embedder.dim)
    llm = ClaudeClient(settings)
    tts = ElevenLabs(settings)
    from blinder.ask.safety import default_filter as safety

    retriever = Retriever(db, vectors, embedder)
    pipeline = AskPipeline(settings, db, retriever, images, llm, tts, bus, safety())  # type: ignore[arg-type]
    ingest = IngestService(settings, db, images, bus, FaceBlurrer.for_server(settings))  # type: ignore[arg-type]
    workers = [
        OcrWorker(settings, db, images, bus),  # type: ignore[arg-type]
        ObjectWorker(settings, db, images, bus),  # type: ignore[arg-type]
        EmbedWorker(settings, db, images, bus, vectors, embedder),  # type: ignore[arg-type]
    ]
    for worker in workers:
        print(f"loading {worker.kind} ...", flush=True)
        await worker.setup()
    return {
        "settings": settings,
        "db": db,
        "bus": bus,
        "pipeline": pipeline,
        "ingest": ingest,
        "workers": workers,
        "llm": llm,
        "tts": tts,
        "vectors": vectors,
        "embedder": embedder,
    }


# ---------------------------------------------------------------- one walk
async def replay(walk: dict[str, Any], s: dict[str, Any], out_file: Any, audio: bool) -> list[dict[str, Any]]:
    from sqlalchemy import select

    from blinder.ask.pipeline import AskRequest
    from blinder.db.models import Frame, Question, User

    frames = sorted(walk["frames"], key=lambda f: f["t"])
    duration = frames[-1]["t"] if frames else 0.0
    last_q = max((q["at"] for q in walk["questions"]), default=duration)
    t0 = datetime.now(UTC) - timedelta(seconds=max(duration, last_q) + 30)
    session = f"eval-{walk['id']}"
    # Each walk is its own account, like a different person: search never mixes walks,
    # even when their (simulated) times overlap.
    user_id = uuid.uuid4()
    async with s["db"].session() as db:
        db.add(
            User(id=user_id, email=f"{walk['id']}@eval.blinder", plan="free", created_at=datetime.now(UTC))
        )

    # 1. ingest (frame pick, dark fix, face guard) on the walk's own clock
    started = time.perf_counter()
    s["bus"].kept.clear()
    for frame in frames:
        image = cv2.imread(str(walk["dir"] / frame["file"]))
        if image is None:
            continue
        await s["ingest"].offer(
            image, t0 + timedelta(seconds=frame["t"]), session, source="eval", user_id=user_id
        )
    await s["ingest"].tick()
    stream = (user_id, session)
    if (picker := s["ingest"]._pickers.get(stream)) is not None:
        kept = picker.flush(t0 + timedelta(seconds=duration + 5))
        if kept:
            await s["ingest"]._store(kept, stream, "eval")
    # 2. workers (OCR, objects, embedding) on every kept frame
    for message in list(s["bus"].kept):
        for worker in s["workers"]:
            await worker.handle(message)
    ingest_seconds = time.perf_counter() - started

    async with s["db"].session() as db:
        offsets = {
            str(fid): (captured - t0).total_seconds()
            for fid, captured in (
                await db.execute(select(Frame.id, Frame.captured_at).where(Frame.session_id == session))
            ).all()
        }

    # 3. questions, in order, each at its own moment
    rows = []
    for q in sorted(walk["questions"], key=lambda q: q["at"]):
        req = AskRequest(
            question=q["question"],
            language=q.get("language"),
            session_id=session,
            user_id=user_id,
            audio=audio,
            received_at=t0 + timedelta(seconds=q["at"]),
        )
        events: list[dict[str, Any]] = []
        first_text = first_audio = None
        tick = time.perf_counter()
        async for event in s["pipeline"].run(req):
            if event["type"] in ("text", "error") and first_text is None:
                first_text = (time.perf_counter() - tick) * 1000
            if event["type"] == "audio" and first_audio is None:
                first_audio = (time.perf_counter() - tick) * 1000
            events.append(event if event["type"] != "audio" else {"type": "audio", "seq": event["seq"]})
        meta = events[0]
        done = events[-1]
        spoken = [e["text"] for e in events if e["type"] in ("text", "error")]
        answer = " ".join(spoken)
        async with s["db"].session() as db:
            stored = (
                await db.execute(select(Question).where(Question.id == uuid.UUID(meta["question_id"])))
            ).scalar_one()
        expect = q["expect"]
        hit = None
        if expect.get("frames"):
            # one [start, end] range, or several ranges (any of them is right)
            ranges = expect["frames"] if isinstance(expect["frames"][0], list) else [expect["frames"]]
            hit = any(
                lo - 0.5 <= offsets.get(fid, -1e9) <= hi + 0.5
                for fid in meta["frame_ids"]
                for lo, hi in ranges
            )
        row = {
            "walk": walk["id"],
            "source": walk["source"],
            "split": walk.get("split"),
            "qid": q["id"],
            "language": q.get("language") or meta["language"],
            "question": q["question"],
            "kind": expect["kind"],
            "intent": meta["intent"],
            "confidence": meta["confidence"],
            "said_not_sure": stored.said_not_sure,
            "not_sure_by": (stored.signals or {}).get("not_sure_by"),
            "model": stored.model_used,
            "answer": answer,
            "raw_answer": stored.raw_answer,
            "correct": answer_is_correct(expect, answer, stored.said_not_sure),
            "recall_at_3": hit,
            "frame_offsets": [offsets.get(fid) for fid in meta["frame_ids"]],
            "expect": expect,
            "latency_ms": done.get("latency_ms", {}),
            "harness_first_text_ms": first_text,
            "harness_first_audio_ms": first_audio,
            "safety_hits": done.get("safety_hits", 0),
            "spoken_violations": sum(default_filter().is_blocked(t) for t in spoken),
            "signals": stored.signals,
            "error": stored.error,
            "kept_frames": len(offsets),
            "ingest_seconds": ingest_seconds,
        }
        rows.append(row)
        out_file.write(json.dumps(row, ensure_ascii=False) + "\n")
        out_file.flush()
        mark = "✓" if row["correct"] else "✗"
        print(
            f"  {mark} [{row['language']}] {q['question'][:60]!r} -> {answer[:80]!r} (conf {meta['confidence']:.2f})",
            flush=True,
        )
    return rows


async def main() -> None:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--testset", type=Path, default=REPO / "tests" / "testset")
    parser.add_argument("--only", choices=["synthetic", "walks"], default=None)
    parser.add_argument(
        "--threshold", type=float, default=None, help="confidence threshold (0 = always ask Claude)"
    )
    parser.add_argument(
        "--no-tts", action="store_true", help="skip ElevenLabs (saves credits; no audio latency)"
    )
    parser.add_argument("--limit", type=int, default=0, help="only the first N walks")
    parser.add_argument("--out", type=Path, default=None)
    args = parser.parse_args()
    if args.threshold is None:
        args.threshold = Settings().confidence_threshold

    walks = load_walks(args.testset, args.only)
    if args.limit:
        walks = walks[: args.limit]
    if not walks:
        sys.exit(
            "no walks found: build the synthetic set (tests/testset/synthetic/build.py) or add recorded walks"
        )
    stamp = datetime.now(UTC).strftime("%Y%m%dT%H%M%SZ")
    out = (args.out or REPO / "tests" / "eval" / "runs" / f"{stamp}-t{args.threshold:.2f}").resolve()
    out.mkdir(parents=True, exist_ok=True)
    s = await build(args, out)
    audio = s["tts"].available and not args.no_tts
    print(
        f"{len(walks)} walks, {sum(len(w['questions']) for w in walks)} questions; claude={s['llm'].available} tts={audio}"
    )

    rows: list[dict[str, Any]] = []
    with (out / "results.jsonl").open("w", encoding="utf-8") as f:
        for walk in walks:
            print(f"walk {walk['id']} ({walk['source']}, {len(walk['frames'])} frames)", flush=True)
            rows += await replay(walk, s, f, audio)

    settings = s["settings"]
    meta = {
        "started": stamp,
        "threshold": args.threshold,
        "walks": len(walks),
        "questions": len(rows),
        "models": {
            "main": settings.claude_model_main,
            "fast": settings.claude_model_fast,
            "hard": settings.claude_model_hard,
            "siglip": settings.siglip_model,
            "yolo": settings.yolo_model,
            "object_models": [
                settings.yolo_model,
                *(p.name for p in (settings.door_model, settings.everyday_model) if p.exists()),
            ],
            "tts": settings.elevenlabs_model_id if audio else None,
        },
        "machine": f"{platform.system()} {platform.machine()}",
        "device": s["embedder"].device,
        "git": await asyncio.to_thread(git_commit),
        "env": {"BLINDER_MODE": os.environ.get("BLINDER_MODE", "full")},
    }
    (out / "run.json").write_text(json.dumps(meta, indent=2))
    correct = sum(r["correct"] for r in rows)
    print(f"\n{correct}/{len(rows)} correct; results in {out.relative_to(REPO)}")
    await s["db"].close()
    await s["vectors"].close()


if __name__ == "__main__":
    asyncio.run(main())
