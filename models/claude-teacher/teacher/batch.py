"""--batch: the same A-D pipeline through the Message Batches API (half price, results within ~1 h, max 24 h).

Phase A sends one NAME request per photo in one batch; YOLOE grounds every photo locally; phase C
sends all VERIFY requests in a second batch; then the dataset is written. Batch ids are saved in
<out>/batch_state.json, so if the command is interrupted, rerunning it resumes polling instead of
paying again. (The server-side refusal fallback is not available in batches: a refused photo is skipped.)
"""

from __future__ import annotations

import asyncio
import json
import time
from dataclasses import asdict
from pathlib import Path
from typing import Any

from .claude import NamedObject, NameResult, Refused, Teacher, Truncated, VerifyResult
from .cost import Usage
from .dataset import DatasetWriter
from .images import load_image, to_b64
from .pipeline import Job, Outcome, build_record
from .verify import apply_verdicts, chunk, make_questions


class BatchRunner:
    def __init__(self, client: Any, teacher: Teacher, ground: Any, writer: DatasetWriter, *, crops_per_request: int = 12, poll_s: float = 30.0) -> None:
        self.client = client  # anthropic.AsyncAnthropic
        self.teacher = teacher
        self.ground = ground
        self.writer = writer
        self.crops_per_request = crops_per_request
        self.poll_s = poll_s
        self.state_path = writer.out / "batch_state.json"
        self.cache = writer.out / "batch_cache"
        self.cache.mkdir(exist_ok=True)

    def _state(self) -> dict[str, Any]:
        return json.loads(self.state_path.read_text()) if self.state_path.is_file() else {}

    def _save(self, state: dict[str, Any]) -> None:
        self.state_path.write_text(json.dumps(state, indent=1))

    async def _wait(self, batch_id: str) -> None:
        while True:
            b = await self.client.messages.batches.retrieve(batch_id)
            c = b.request_counts
            print(f"  batch {batch_id}: {b.processing_status} (processing={c.processing} ok={c.succeeded} err={c.errored})")
            if b.processing_status == "ended":
                return
            await asyncio.sleep(self.poll_s)

    async def _submit(self, key: str, requests: list[dict[str, Any]]) -> str:
        state = self._state()
        if state.get(key):
            print(f"Resuming {key} {state[key]}")
            return state[key]
        batch = await self.client.messages.batches.create(requests=requests)
        state[key] = batch.id
        self._save(state)
        print(f"Submitted {key} {batch.id} with {len(requests)} requests")
        return batch.id

    async def _results(self, batch_id: str) -> dict[str, Any]:
        out: dict[str, Any] = {}
        async for r in await self.client.messages.batches.results(batch_id):
            out[r.custom_id] = r.result
        return out

    async def run(self, jobs: list[Job], *, redo: bool = False) -> list[Outcome]:
        todo = [j for j in jobs if redo or not self.writer.done(j.stem)]
        ids = {f"img{i}": j for i, j in enumerate(todo)}
        outcomes: dict[str, Outcome] = {}

        # ---- A. NAME (batch 1) ----
        names: dict[str, NameResult] = {}
        pending = {cid: j for cid, j in ids.items() if not (self.cache / f"{j.stem}.name.json").is_file()}
        if pending:
            reqs = [{"custom_id": cid, "params": self.teacher.name_params(to_b64(load_image(j.path)))} for cid, j in pending.items()]
            bid = await self._submit("name_batch", reqs)
            await self._wait(bid)
            for cid, res in (await self._results(bid)).items():
                j = ids.get(cid)
                if j is None:
                    continue
                if res.type != "succeeded":
                    self.writer.log_skip(j.stem, f"batch_{res.type}", str(getattr(res, "error", "")))
                    continue
                try:
                    nr = self.teacher.name_from_message(j.stem, res.message, batch=True)
                except (Refused, Truncated) as exc:
                    self.writer.log_skip(j.stem, type(exc).__name__.lower(), str(exc))
                    continue
                (self.cache / f"{j.stem}.name.json").write_text(json.dumps(_dump_name(nr)))
        for j in todo:
            p = self.cache / f"{j.stem}.name.json"
            if p.is_file():
                names[j.stem] = _load_name(json.loads(p.read_text()))
            else:
                outcomes[j.stem] = Outcome(j.stem, "refused_or_failed")

        # ---- B. GROUND (local) ----
        grounded: dict[str, tuple[list[Any], list[Any]]] = {}
        verify_reqs: list[dict[str, Any]] = []
        for cid, j in ids.items():
            if j.stem not in names:
                continue
            image = load_image(j.path)
            boxes = self.ground(image, [o.name for o in names[j.stem].objects])
            groups = chunk(make_questions(image, boxes), self.crops_per_request)
            grounded[j.stem] = (boxes, groups)
            for k, g in enumerate(groups):
                verify_reqs.append({"custom_id": f"{cid}-v{k}", "params": self.teacher.verify_params(g)})

        # ---- C. VERIFY (batch 2) ----
        verify_raw: dict[str, Any] = {}
        if verify_reqs:
            bid = await self._submit("verify_batch", verify_reqs)
            await self._wait(bid)
            verify_raw = await self._results(bid)

        # ---- D. WRITE ----
        for cid, j in ids.items():
            if j.stem not in grounded:
                continue
            boxes, groups = grounded[j.stem]
            results: list[VerifyResult] = []
            failed = False
            for k, g in enumerate(groups):
                res = verify_raw.get(f"{cid}-v{k}")
                if res is None or res.type != "succeeded":
                    failed = True
                    continue
                try:
                    results.append(self.teacher.verify_from_message(j.stem, g, res.message, batch=True))
                except (Refused, Truncated) as exc:
                    self.writer.log_skip(j.stem, type(exc).__name__.lower(), str(exc))
                    failed = True
            if failed:
                outcomes[j.stem] = Outcome(j.stem, "refused_or_failed")
                continue
            verdicts = {n: v for r in results for n, v in r.verdicts.items()}
            labels = apply_verdicts(boxes, verdicts)
            image = load_image(j.path)
            record = build_record(j, image, self.teacher, names[j.stem], boxes, results, labels)
            record["batch"] = True
            split = self.writer.write(j.stem, image, labels, record)
            outcomes[j.stem] = Outcome(j.stem, "written" if split else "no_labels", split, labels)
            print(f"[{j.stem}] {len(boxes)} boxes -> {len(labels)} kept split={split or '-'}")
        self.writer.write_yaml()
        self.state_path.rename(self.state_path.with_name(f"batch_state.done-{int(time.time())}.json"))
        return list(outcomes.values())


def _dump_name(nr: NameResult) -> dict[str, Any]:
    return {"objects": [asdict(o) for o in nr.objects], "raw": nr.raw_text, "model": nr.model, "stop_reason": nr.stop_reason, "usage": asdict(nr.usage)}


def _load_name(d: dict[str, Any]) -> NameResult:
    return NameResult([NamedObject(**o) for o in d["objects"]], d["raw"], d["model"], d["stop_reason"], Usage(**d["usage"]))


def load_cached_name(path: Path) -> NameResult:
    return _load_name(json.loads(path.read_text()))
