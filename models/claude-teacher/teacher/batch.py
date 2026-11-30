"""--batch: the same A-D pipeline through the Message Batches API (half price, results usually within an hour).

The photos go in waves. Each wave: one NAME batch -> YOLOE grounds every photo locally -> one
VERIFY batch -> the dataset is written. With a budget (--budget), every batch is only submitted if
the running total plus that batch's WORST case (estimated prompt +30% as a cache write, plus
max_tokens of output for every request, at batch prices) stays under the cap, so the total can
never pass it. Wave sizes come from the measured cost per photo of the waves before.

Batch ids are saved in <out>/batch_state.json and every call is in cost_log.jsonl, so an
interrupted run resumes polling (and keeps its running total) instead of paying again.
The server-side refusal fallback is not available in batches: a refused photo is skipped.
"""

from __future__ import annotations

import asyncio
import json
import math
import time
from dataclasses import asdict
from pathlib import Path
from typing import Any

from .claude import Budget, CropQuestion, NamedObject, NameResult, Refused, Teacher, Truncated, VerifyResult, worst_case_cost
from .cost import Usage
from .dataset import DatasetWriter
from .ground import Box
from .images import load_image, to_b64
from .pipeline import Job, Outcome, build_record, print_estimate
from .verify import apply_verdicts, chunk, make_questions


class BatchRunner:
    def __init__(
        self,
        client: Any,
        teacher: Teacher,
        ground: Any,
        writer: DatasetWriter,
        *,
        crops_per_request: int = 12,
        poll_s: float = 30.0,
        budget: Budget | None = None,
        first_wave: int = 150,
        max_wave: int = 600,
        max_side: int = 1568,
        initial_cost_per_photo: float = 0.02,
    ) -> None:
        self.client = client  # anthropic.AsyncAnthropic
        self.teacher = teacher
        self.ground = ground
        self.writer = writer
        self.crops_per_request = crops_per_request
        self.poll_s = poll_s
        self.budget = budget
        self.first_wave = first_wave
        self.max_wave = max_wave
        self.max_side = max_side
        self.initial_cost_per_photo = initial_cost_per_photo
        self.state_path = writer.out / "batch_state.json"
        self._budget_stop = False
        self._skipped: set[str] = set()
        self.cache = writer.out / "batch_cache"
        self.cache.mkdir(exist_ok=True)

    # ---- state ----
    def _state(self) -> dict[str, Any]:
        return json.loads(self.state_path.read_text()) if self.state_path.is_file() else {}

    def _save(self, state: dict[str, Any]) -> None:
        self.state_path.write_text(json.dumps(state, indent=1))

    # ---- batches API ----
    async def _wait(self, batch_id: str) -> None:
        last = ""
        while True:
            b = await _retry(lambda: self.client.messages.batches.retrieve(batch_id), "poll")
            c = b.request_counts
            line = f"  batch {batch_id}: {b.processing_status} (processing={c.processing} ok={c.succeeded} err={c.errored})"
            if line != last:
                print(line, flush=True)
                last = line
            if b.processing_status == "ended":
                return
            await asyncio.sleep(self.poll_s)

    async def _submit(self, key: str, requests: list[dict[str, Any]]) -> str:
        state = self._state()
        if state.get(key):
            print(f"Resuming {key} {state[key]}")
            return state[key]
        started = time.time()
        batch = None
        for attempt in range(6):
            try:
                batch = await self.client.messages.batches.create(requests=requests)
                break
            except Exception as exc:  # noqa: BLE001 - network drops mid-upload happen on this link
                print(f"  ! submit {key} failed ({type(exc).__name__}: {str(exc)[:400]}), attempt {attempt + 1}/6", flush=True)
                if getattr(exc, "status_code", None) in (400, 401, 403, 404, 413):
                    raise  # the request itself is wrong: retrying cannot help
                await asyncio.sleep(min(300, 20 * 2**attempt))
                # The upload may have reached the server before the connection dropped: adopt that
                # batch instead of paying twice.
                orphan = await self._find_orphan(started, len(requests))
                if orphan is not None:
                    print(f"  adopting {orphan.id} (created by the failed attempt)", flush=True)
                    batch = orphan
                    break
        if batch is None:
            raise RuntimeError(f"could not submit {key}")
        state[key] = batch.id
        self._save(state)
        print(f"Submitted {key} {batch.id} with {len(requests)} requests", flush=True)
        return batch.id

    async def _results(self, batch_id: str) -> dict[str, Any]:
        async def fetch() -> dict[str, Any]:
            out: dict[str, Any] = {}
            async for r in await self.client.messages.batches.results(batch_id):
                out[r.custom_id] = r.result
            return out

        return await _retry(fetch, "results")

    async def _find_orphan(self, since: float, n_requests: int) -> Any:
        known = {v for v in self._state().values() if isinstance(v, str)}
        try:
            seen = 0
            async for b in self.client.messages.batches.list(limit=10):
                seen += 1
                if seen > 10:
                    break
                created = b.created_at.timestamp() if hasattr(b.created_at, "timestamp") else 0
                total = sum(getattr(b.request_counts, k) for k in ("processing", "succeeded", "errored", "canceled", "expired"))
                if created >= since - 60 and b.id not in known and total == n_requests:
                    return b
        except Exception as exc:  # noqa: BLE001
            print(f"  ! could not list batches: {exc}", flush=True)
        return None

    def _worst(self, requests: list[dict[str, Any]]) -> float:
        return sum(worst_case_cost(r["params"], batch=True) for r in requests)

    def _fits(self, requests: list[dict[str, Any]]) -> bool:
        return self.budget is None or self.budget.headroom() >= self._worst(requests)

    # ---- the run ----
    async def run(self, jobs: list[Job], *, redo: bool = False) -> list[Outcome]:
        """Waves are pipelined: wave k+1's NAME batch uploads and runs while wave k's VERIFY batch runs.

        Each wave's photo list is saved in batch_state.json before anything is sent, so a resumed
        run rebuilds exactly the same custom_id -> photo mapping for batches already submitted.
        """
        by_stem = {j.stem: j for j in jobs}
        self._budget_stop = False
        self._skipped: set[str] = set()
        state = self._state()
        outcomes: list[Outcome] = []
        # 1. finish waves an interrupted run left behind (sequentially)
        open_waves = sorted(int(k[4:-6]) for k in state if k.startswith("wave") and k.endswith("_stems"))
        for w in open_waves:
            stems = self._state()[f"wave{w}_stems"]
            print(f"\n=== Resuming wave {w}: {len(stems)} photos ===", flush=True)
            outcomes += await self._wave(w, [by_stem[s] for s in stems if s in by_stem])
            self._close_wave(w)
        next_wave = max([int(self._state().get("next_wave", 0))] + [w + 1 for w in open_waves])

        def remaining() -> list[Job]:
            claimed = {s for k, v in self._state().items() if k.endswith("_stems") for s in v}
            return [j for j in jobs if (redo or not self.writer.done(j.stem)) and j.stem not in claimed | self._skipped]

        def start_wave(w: int) -> tuple[int, list[Job]] | None:
            if self._budget_stop:
                print(f"Budget reached: {len(remaining())} photo(s) not sent.", flush=True)
                return None
            todo = remaining()
            size = self._wave_size(w, len(todo))
            if not todo:
                return None
            if size <= 0:
                print(f"Budget reached: {len(todo)} photo(s) not sent.", flush=True)
                return None
            wave_jobs = todo[:size]
            self._save({**self._state(), f"wave{w}_stems": [j.stem for j in wave_jobs], "next_wave": w + 1})
            print(f"\n=== Wave {w}: {len(wave_jobs)} photos ({len(todo) - len(wave_jobs)} left after it) ===", flush=True)
            return w, wave_jobs

        cur = start_wave(next_wave)
        name_task = asyncio.create_task(self._name_phase(*cur)) if cur else None
        while cur is not None and name_task is not None:
            w, wave_jobs = cur
            ids, names, wave_out = await name_task
            grounded, verify_reqs, owner = self._ground_phase(ids, names)
            reserve = self._prepare_verify(w, grounded, verify_reqs, owner, wave_out)
            verify_task = asyncio.create_task(self._verify_phase(w, verify_reqs, reserve))
            # pipeline: the next wave's NAME batch while this VERIFY batch runs
            cur = start_wave(w + 1)
            name_task = asyncio.create_task(self._name_phase(*cur)) if cur else None
            verify_raw = await verify_task
            outcomes += self._write_phase(w, ids, names, grounded, verify_raw, wave_out)
            self._close_wave(w)
            print_estimate(self.teacher.tracker, len(jobs), label=" (batch prices)")
            if self.budget is not None:
                print(f"Running total ${self.teacher.tracker.total:.4f} of ${self.budget.cap:.2f}", flush=True)
            self.writer.write_yaml()  # usable for training after every wave
        self.writer.write_yaml()
        if self.state_path.is_file() and not any(k.endswith("_stems") for k in self._state()):
            self.state_path.rename(self.state_path.with_name(f"batch_state.done-{int(time.time())}.json"))
        return outcomes

    def _close_wave(self, w: int) -> None:
        st = self._state()
        for k in (f"wave{w}_stems", f"wave{w}_name", f"wave{w}_verify"):
            st.pop(k, None)
        st["next_wave"] = max(int(st.get("next_wave", 0)), w + 1)
        self._save(st)

    def _wave_size(self, wave: int, remaining: int) -> int:
        cap = self.first_wave if wave == 0 else self.max_wave
        size = min(cap, remaining)
        if self.budget is None:
            return size
        per = self.teacher.tracker.estimate(1)[0] or self.initial_cost_per_photo
        # Expected cost with a 1.5x margin must fit; the hard check happens per batch below.
        return min(size, math.floor(max(0.0, self.budget.headroom()) / (per * 1.5)))

    async def _wave(self, wave: int, jobs: list[Job]) -> list[Outcome]:
        """One wave, sequentially (used for resumed waves and in tests)."""
        ids, names, outcomes = await self._name_phase(wave, jobs)
        grounded, verify_reqs, owner = self._ground_phase(ids, names)
        reserve = self._prepare_verify(wave, grounded, verify_reqs, owner, outcomes)
        verify_raw = await self._verify_phase(wave, verify_reqs, reserve)
        return self._write_phase(wave, ids, names, grounded, verify_raw, outcomes)

    async def _name_phase(self, wave: int, jobs: list[Job]) -> tuple[dict[str, Job], dict[str, NameResult], dict[str, Outcome]]:
        outcomes: dict[str, Outcome] = {}
        ids = {f"w{wave}i{i}": j for i, j in enumerate(jobs)}
        pending = {cid: j for cid, j in ids.items() if not (self.cache / f"{j.stem}.name.json").is_file()}
        if pending:
            reqs = [
                {"custom_id": cid, "params": self.teacher.name_params(to_b64(load_image(j.path, self.max_side)))}
                for cid, j in pending.items()
            ]
            key = f"wave{wave}_name"
            if not self._state().get(key) and self.budget is not None:
                # Hard cap: the NAME batch's worst case, plus room for its VERIFY batch (20% of the
                # name worst case ~ 2x the measured verify cost per photo), must fit.
                while reqs and self.budget.headroom() < 1.2 * self._worst(reqs):
                    reqs = reqs[: int(len(reqs) * 0.9)]
                kept = {r["custom_id"] for r in reqs}
                # Photos trimmed here go back to the pool for a later (smaller) wave.
                ids = {c: j for c, j in ids.items() if c in kept or c not in pending}
                if not reqs:
                    self._budget_stop = True  # not even one photo fits: no new waves
                    print("Budget reached before the NAME batch.", flush=True)
                    return {}, {}, outcomes
            reserve = self._worst(reqs)
            if self.budget is not None:
                self.budget.try_reserve(reserve)
            try:
                bid = await self._submit(key, reqs)
                await self._wait(bid)
                results = await self._results(bid)
            finally:
                if self.budget is not None:
                    self.budget.release(reserve)
            for cid, res in results.items():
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
        names: dict[str, NameResult] = {}
        for cid, j in ids.items():
            p = self.cache / f"{j.stem}.name.json"
            if p.is_file():
                names[j.stem] = _load_name(json.loads(p.read_text()))
            else:
                outcomes[j.stem] = Outcome(j.stem, "refused_or_failed")
        return ids, names, outcomes

    def _ground_phase(
        self, ids: dict[str, Job], names: dict[str, NameResult]
    ) -> tuple[dict[str, tuple[list[Box], list[list[CropQuestion]]]], list[dict[str, Any]], dict[str, str]]:
        grounded: dict[str, tuple[list[Box], list[list[CropQuestion]]]] = {}
        verify_reqs: list[dict[str, Any]] = []
        owner: dict[str, str] = {}
        t0 = time.perf_counter()
        for cid, j in ids.items():
            if j.stem not in names:
                continue
            image = load_image(j.path, self.max_side)
            # Boxes are cached: a resumed run must ask about exactly the boxes the submitted
            # verify batch was built from (its answers are matched to boxes by crop number).
            box_cache = self.cache / f"{j.stem}.boxes.json"
            if box_cache.is_file():
                boxes = [Box(b["name"], b["conf"], tuple(b["xyxy"])) for b in json.loads(box_cache.read_text())]  # type: ignore[arg-type]
            else:
                boxes = self.ground(image, [o.name for o in names[j.stem].objects])
                box_cache.write_text(json.dumps([asdict(b) for b in boxes]))
            groups = chunk(make_questions(image, boxes), self.crops_per_request)
            grounded[j.stem] = (boxes, groups)
            for k, g in enumerate(groups):
                verify_reqs.append({"custom_id": f"{cid}v{k}", "params": self.teacher.verify_params(g)})
                owner[f"{cid}v{k}"] = j.stem
        print(f"  grounded {len(grounded)} photos in {time.perf_counter() - t0:.0f}s -> {len(verify_reqs)} verify requests", flush=True)
        return grounded, verify_reqs, owner

    def _prepare_verify(
        self,
        wave: int,
        grounded: dict[str, Any],
        verify_reqs: list[dict[str, Any]],
        owner: dict[str, str],
        outcomes: dict[str, Outcome],
    ) -> float:
        """Hard cap for the VERIFY batch: drop whole photos (last first) until its worst case fits,
        then reserve that worst case (so a concurrently planned NAME batch can't use it)."""
        if verify_reqs and not self._state().get(f"wave{wave}_verify"):
            while verify_reqs and not self._fits(verify_reqs):
                last = owner[verify_reqs[-1]["custom_id"]]
                self._skipped.add(last)
                verify_reqs[:] = [r for r in verify_reqs if owner[r["custom_id"]] != last]
                grounded.pop(last, None)
                outcomes[last] = Outcome(last, "budget")
                self.writer.log_skip(last, "budget", "verify batch would not fit under the cap")
        reserve = self._worst(verify_reqs) if verify_reqs else 0.0
        if self.budget is not None and reserve:
            self.budget.try_reserve(reserve)
        return reserve

    async def _verify_phase(self, wave: int, verify_reqs: list[dict[str, Any]], reserve: float) -> dict[str, Any]:
        if not verify_reqs:
            return {}
        try:
            bid = await self._submit(f"wave{wave}_verify", verify_reqs)
            await self._wait(bid)
            return await self._results(bid)
        finally:
            if self.budget is not None and reserve:
                self.budget.release(reserve)

    def _write_phase(
        self,
        wave: int,
        ids: dict[str, Job],
        names: dict[str, NameResult],
        grounded: dict[str, tuple[list[Box], list[list[CropQuestion]]]],
        verify_raw: dict[str, Any],
        outcomes: dict[str, Outcome],
    ) -> list[Outcome]:
        written = 0
        for cid, j in ids.items():
            if j.stem not in grounded:
                continue
            boxes, groups = grounded[j.stem]
            results: list[VerifyResult] = []
            failed = False
            for k, g in enumerate(groups):
                res = verify_raw.get(f"{cid}v{k}")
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
            image = load_image(j.path, self.max_side)
            record = build_record(j, image, self.teacher, names[j.stem], boxes, results, labels)
            record["batch"] = True
            split = self.writer.write(j.stem, image, labels, record)
            outcomes[j.stem] = Outcome(j.stem, "written" if split else "no_labels", split, labels, [o.name for o in names[j.stem].objects])
            written += 1
        print(f"  wave {wave}: wrote {written} photos", flush=True)
        return list(outcomes.values())


async def _retry(fn: Any, what: str, attempts: int = 8) -> Any:
    for attempt in range(attempts):
        try:
            return await fn()
        except Exception as exc:  # noqa: BLE001 - connection drops / DNS failures on a flaky link
            if attempt == attempts - 1:
                raise
            print(f"  ! {what} failed ({type(exc).__name__}), retrying", flush=True)
            await asyncio.sleep(min(120, 10 * 2**attempt))
    raise AssertionError("unreachable")


def _dump_name(nr: NameResult) -> dict[str, Any]:
    return {"objects": [asdict(o) for o in nr.objects], "raw": nr.raw_text, "model": nr.model, "stop_reason": nr.stop_reason, "usage": asdict(nr.usage)}


def _load_name(d: dict[str, Any]) -> NameResult:
    return NameResult([NamedObject(**o) for o in d["objects"]], d["raw"], d["model"], d["stop_reason"], Usage(**d["usage"]))


def load_cached_name(path: Path) -> NameResult:
    return _load_name(json.loads(path.read_text()))
