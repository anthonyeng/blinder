"""A -> B -> C -> D per photo, concurrent Claude calls under an asyncio semaphore."""

from __future__ import annotations

import asyncio
import hashlib
import time
from collections.abc import Callable
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Any

from PIL import Image

from .claude import BudgetExhausted, NameResult, Refused, Teacher, Truncated, VerifyResult
from .dataset import DatasetWriter
from .ground import Box
from .images import load_image, to_b64
from .verify import Label, apply_verdicts, chunk, make_questions


@dataclass
class Job:
    path: Path
    stem: str


def make_jobs(paths: list[Path]) -> list[Job]:
    """Unique dataset stems: the file stem, plus a short hash when two inputs share one (IMG_1.HEIC / IMG_1.JPG)."""
    counts: dict[str, int] = {}
    for p in paths:
        counts[_clean(p.stem)] = counts.get(_clean(p.stem), 0) + 1
    jobs = []
    for p in paths:
        stem = _clean(p.stem)
        if counts[stem] > 1:
            stem = f"{stem}_{hashlib.sha1(p.name.encode()).hexdigest()[:6]}"
        jobs.append(Job(p, stem))
    return jobs


def _clean(stem: str) -> str:
    return "".join(c if c.isalnum() or c in "-_" else "_" for c in stem)[:60] or "image"


@dataclass
class Outcome:
    stem: str
    status: str  # written | no_labels | refused | truncated | error | skipped
    split: str | None = None
    labels: list[Label] = field(default_factory=list)
    names: list[str] = field(default_factory=list)


def build_record(
    job: Job,
    image: Image.Image,
    teacher: Teacher,
    name_res: NameResult,
    boxes: list[Box],
    verify_results: list[VerifyResult],
    labels: list[Label],
) -> dict[str, Any]:
    return {
        "source": str(job.path),
        "stem": job.stem,
        "size": list(image.size),
        "model": teacher.model,
        "effort": teacher.effort,
        "name": {
            "served_by": name_res.model,
            "stop_reason": name_res.stop_reason,
            "usage": asdict(name_res.usage),
            "raw": name_res.raw_text,
            "objects": [asdict(o) for o in name_res.objects],
        },
        "grounded": [{"crop": i + 1, "name": b.name, "conf": round(b.conf, 4), "xyxy": [round(v, 1) for v in b.xyxy]} for i, b in enumerate(boxes)],
        "verify": [
            {
                "served_by": v.model,
                "stop_reason": v.stop_reason,
                "usage": asdict(v.usage),
                "raw": v.raw_text,
                "verdicts": [asdict(x) for x in sorted(v.verdicts.values(), key=lambda x: x.crop)],
            }
            for v in verify_results
        ],
        "labels": [asdict(lb) | {"xyxy": [round(v, 1) for v in lb.xyxy]} for lb in labels],
        "cost_usd": round(teacher.tracker.per_image().get(job.stem, 0.0), 6),
    }


class Pipeline:
    def __init__(
        self,
        teacher: Teacher,
        ground: Callable[[Image.Image, list[str]], list[Box]],
        writer: DatasetWriter,
        *,
        concurrency: int = 8,
        crops_per_request: int = 12,
        estimate_after: int = 3,
        estimate_n: int | None = None,
        max_side: int = 1568,
    ) -> None:
        self.max_side = max_side
        self.teacher = teacher
        self.ground = ground
        self.writer = writer
        self.sem = asyncio.Semaphore(concurrency)
        self.crops_per_request = crops_per_request
        self.estimate_after = estimate_after
        self.estimate_n = estimate_n
        self._finished = 0
        self._estimated = False

    async def run(self, jobs: list[Job], *, redo: bool = False) -> list[Outcome]:
        todo = [j for j in jobs if redo or not self.writer.done(j.stem)]
        skipped = [Outcome(j.stem, "skipped") for j in jobs if j not in todo]
        if skipped:
            print(f"Skipping {len(skipped)} photo(s) already labelled (raw/<stem>.json exists; --redo to force).")
        if self.estimate_n is None:
            self.estimate_n = len(todo)
        outcomes = await asyncio.gather(*(self._one(j) for j in todo))
        self.writer.write_yaml()
        return skipped + list(outcomes)

    async def _claude(self, coro_fn: Callable[[], Any]) -> Any:
        async with self.sem:
            return await coro_fn()

    async def _one(self, job: Job) -> Outcome:
        t0 = time.perf_counter()
        try:
            image = await asyncio.to_thread(load_image, job.path, self.max_side)
            b64 = await asyncio.to_thread(to_b64, image)
            # A. NAME
            name_res: NameResult = await self._claude(lambda: self.teacher.name(job.stem, b64))
            names = [o.name for o in name_res.objects]
            # B. GROUND
            boxes = await asyncio.to_thread(self.ground, image, names)
            # C. VERIFY (several crops per request, requests in parallel)
            questions = await asyncio.to_thread(make_questions, image, boxes)
            groups = chunk(questions, self.crops_per_request)
            verify_results: list[VerifyResult] = list(
                await asyncio.gather(*(self._claude(lambda g=g: self.teacher.verify(job.stem, g)) for g in groups))
            )
            verdicts = {k: v for r in verify_results for k, v in r.verdicts.items()}
            labels = apply_verdicts(boxes, verdicts)
            # D. WRITE
            record = build_record(job, image, self.teacher, name_res, boxes, verify_results, labels)
            split = await asyncio.to_thread(self.writer.write, job.stem, image, labels, record)
            out = Outcome(job.stem, "written" if split else "no_labels", split, labels, names)
            n_yes = sum(1 for lb in labels if lb.status == "confirmed")
            n_fix = len(labels) - n_yes
            print(
                f"[{job.stem}] {len(names)} names -> {len(boxes)} boxes -> {len(labels)} kept "
                f"({n_yes} confirmed, {n_fix} corrected) split={split or '-'} "
                f"${record['cost_usd']:.4f} {time.perf_counter() - t0:.1f}s"
            )
        except BudgetExhausted as exc:
            print(f"[{job.stem}] budget cap reached, not sent ({exc})")
            self.writer.log_skip(job.stem, "budget", str(exc))
            out = Outcome(job.stem, "budget")
        except Refused as exc:
            print(f"[{job.stem}] REFUSED, skipped ({exc})")
            self.writer.log_skip(job.stem, "refusal", str(exc))
            out = Outcome(job.stem, "refused")
        except Truncated as exc:
            print(f"[{job.stem}] truncated, skipped ({exc})")
            self.writer.log_skip(job.stem, "max_tokens", str(exc))
            out = Outcome(job.stem, "truncated")
        except Exception as exc:  # noqa: BLE001 - one bad photo must not stop the run
            print(f"[{job.stem}] ERROR, skipped: {type(exc).__name__}: {str(exc)[:200]}")
            self.writer.log_skip(job.stem, "error", f"{type(exc).__name__}: {exc}")
            out = Outcome(job.stem, "error")
        self._finished += 1
        self._maybe_estimate()
        return out

    def _maybe_estimate(self) -> None:
        if self._estimated or self._finished < self.estimate_after:
            return
        self._estimated = True
        print_estimate(self.teacher.tracker, self.estimate_n or self._finished)


def print_estimate(tracker: Any, n: int, *, label: str = "") -> None:
    mean, total = tracker.estimate(n)
    if mean:
        print(
            f"\n=== Cost estimate{label}: ${mean:.4f} per photo (mean of {len(tracker.per_image())}) "
            f"-> ~${total:.2f} for {n} photos (batch mode ~${total / 2:.2f}) ===\n"
        )
