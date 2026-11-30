"""Token usage -> dollars, logged per call (cost_log.jsonl) with a running total."""

from __future__ import annotations

import json
import threading
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Any

# $ per million tokens (input, output), standard prompts. Cache reads cost 0.1x input,
# 5-minute cache writes 1.25x input. The Message Batches API halves everything.
PRICES: dict[str, tuple[float, float]] = {
    "claude-opus-5-5": (4.00, 20.00),
    "claude-haiku-5-5": (0.10, 0.50),
    # Models the server-side refusal fallback may hand a request to (billed at their own rates).
    "claude-opus-5": (5.00, 25.00),
    "claude-opus-4-8": (5.00, 25.00),
    "claude-sonnet-5-5": (2.00, 10.00),
    "claude-sonnet-5": (2.00, 10.00),
}
CACHE_READ_FACTOR = 0.10
CACHE_WRITE_FACTOR = 1.25
BATCH_FACTOR = 0.50


def price_for(model: str) -> tuple[float, float]:
    if model in PRICES:
        return PRICES[model]
    for known, price in PRICES.items():  # e.g. a dated or suffixed id that starts with a known one
        if model.startswith(known):
            return price
    # Unknown model: price it like Opus 5.5 so the estimate errs on the expensive side.
    return PRICES["claude-opus-5-5"]


@dataclass
class Usage:
    input: int = 0
    output: int = 0
    cache_read: int = 0
    cache_write: int = 0

    @classmethod
    def from_sdk(cls, usage: Any) -> "Usage":
        return cls(
            input=int(getattr(usage, "input_tokens", 0) or 0),
            output=int(getattr(usage, "output_tokens", 0) or 0),
            cache_read=int(getattr(usage, "cache_read_input_tokens", 0) or 0),
            cache_write=int(getattr(usage, "cache_creation_input_tokens", 0) or 0),
        )


def call_cost(model: str, usage: Usage, *, batch: bool = False) -> float:
    price_in, price_out = price_for(model)
    dollars = (
        usage.input * price_in
        + usage.cache_read * price_in * CACHE_READ_FACTOR
        + usage.cache_write * price_in * CACHE_WRITE_FACTOR
        + usage.output * price_out
    ) / 1_000_000
    return dollars * (BATCH_FACTOR if batch else 1.0)


@dataclass
class CallRecord:
    phase: str  # "name" | "verify"
    image: str
    model: str
    usage: Usage
    cost: float
    batch: bool
    stop_reason: str | None
    total: float = 0.0  # running total after this call


@dataclass
class CostTracker:
    log_path: Path | None = None
    records: list[CallRecord] = field(default_factory=list)
    total: float = 0.0
    quiet: bool = False
    _lock: threading.Lock = field(default_factory=threading.Lock, repr=False)

    def add(
        self,
        *,
        phase: str,
        image: str,
        model: str,
        usage: Usage,
        batch: bool = False,
        stop_reason: str | None = None,
    ) -> CallRecord:
        cost = call_cost(model, usage, batch=batch)
        with self._lock:
            self.total += cost
            rec = CallRecord(phase, image, model, usage, cost, batch, stop_reason, self.total)
            self.records.append(rec)
            if self.log_path is not None:
                self.log_path.parent.mkdir(parents=True, exist_ok=True)
                with self.log_path.open("a") as fh:
                    fh.write(json.dumps(asdict(rec)) + "\n")
        if not self.quiet:
            print(
                f"  $ {phase:<6} {image[:28]:<28} {model:<18} in={usage.input:>6} "
                f"out={usage.output:>5} cr={usage.cache_read:>5} cw={usage.cache_write:>5} "
                f"call=${cost:.4f} total=${self.total:.4f}"
            )
        return rec

    def load(self) -> int:
        """Resume: count every call already logged in log_path (a restarted job keeps its total)."""
        if self.log_path is None or not self.log_path.is_file():
            return 0
        n = 0
        for line in self.log_path.read_text().splitlines():
            if not line.strip():
                continue
            d = json.loads(line)
            u = Usage(**d["usage"])
            self.records.append(CallRecord(d["phase"], d["image"], d["model"], u, d["cost"], d["batch"], d["stop_reason"], d["total"]))
            self.total += d["cost"]
            n += 1
        return n

    def images_costed(self) -> set[str]:
        return {r.image for r in self.records}

    def per_image(self) -> dict[str, float]:
        out: dict[str, float] = {}
        for r in self.records:
            out[r.image] = out.get(r.image, 0.0) + r.cost
        return out

    def estimate(self, n_photos: int) -> tuple[float, float]:
        """(mean $ per photo so far, projected $ for n_photos)."""
        per = self.per_image()
        if not per:
            return 0.0, 0.0
        mean = sum(per.values()) / len(per)
        return mean, mean * n_photos

    def tokens(self) -> Usage:
        u = Usage()
        for r in self.records:
            u.input += r.usage.input
            u.output += r.usage.output
            u.cache_read += r.usage.cache_read
            u.cache_write += r.usage.cache_write
        return u
