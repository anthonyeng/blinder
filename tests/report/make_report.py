# ruff: noqa: E501  (Markdown table rows are clearer on one line)
"""Turn an evaluation run into tests/report/results.md + charts.

    uv run python ../tests/report/make_report.py --calibration RUN_DIR [--confirm RUN_DIR]

--calibration: a run made with --threshold 0, so EVERY question reached Claude. Because the
  "I'm not sure" decision is just `confidence < threshold`, any threshold can then be
  evaluated offline from that one run. The threshold is chosen on the walks marked
  "calibration" and the numbers are reported on the held-out "test" walks.
--confirm: (optional) a second run at the chosen threshold; its speed numbers are the
  real end-to-end ones (with the instant "not sure" path), and it double-checks the
  offline simulation.
"""

from __future__ import annotations

import argparse
import json
import statistics
from collections import defaultdict
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
CHARTS = HERE / "charts"

# Reference palette (validated: tests/report/README.md) and ink tokens
SURFACE, INK, INK_2, GRID = "#fcfcfb", "#0b0b0b", "#52514e", "#e4e3df"
BLUE, ORANGE, AQUA = "#2a78d6", "#eb6834", "#1baf7a"
TARGET_S = 2.5
STEP_ORDER = [
    "parse",
    "embed",
    "search",
    "images",
    "llm_first_token",
    "first_sentence",
    "tts_first_audio",
    "first_audio",
    "total",
]
STEP_LABEL = {
    "parse": "parse (language, intent, time words)",
    "embed": "SigLIP 2 text embedding",
    "search": "hybrid search",
    "images": "load frames for Claude",
    "llm_first_token": "Claude: first token",
    "first_sentence": "first sentence ready*",
    "tts_first_audio": "ElevenLabs: first audio",
    "first_audio": "first audio sent*",
    "total": "whole answer*",
}


def load(run: Path) -> tuple[dict[str, Any], list[dict[str, Any]]]:
    meta = json.loads((run / "run.json").read_text())
    rows = [json.loads(line) for line in (run / "results.jsonl").read_text().splitlines() if line.strip()]
    return meta, rows


def pct(n: float, d: float) -> str:
    return f"{100 * n / d:.0f}%" if d else "n/a"


def p(values: list[float], q: float) -> float:
    if not values:
        return float("nan")
    values = sorted(values)
    k = (len(values) - 1) * q
    lo, hi = int(k), min(int(k) + 1, len(values) - 1)
    return values[lo] + (values[hi] - values[lo]) * (k - lo)


# ---------------------------------------------------------------- threshold simulation
def outcome(row: dict[str, Any], threshold: float) -> tuple[bool, bool]:
    """(said not sure, correct) for this row if the server used `threshold`."""
    not_sure = row["confidence"] < threshold or row["said_not_sure"]
    if row["kind"] == "unseen":
        return not_sure, not_sure
    correct = (not not_sure) and row["correct"]
    return not_sure, correct


def scores(rows: list[dict[str, Any]], threshold: float) -> dict[str, float]:
    seen = [r for r in rows if r["kind"] != "unseen"]
    unseen = [r for r in rows if r["kind"] == "unseen"]
    acc = sum(outcome(r, threshold)[1] for r in seen) / len(seen) if seen else float("nan")
    hon = sum(outcome(r, threshold)[0] for r in unseen) / len(unseen) if unseen else float("nan")
    return {"accuracy": acc, "honesty": hon}


def choose_threshold(rows: list[dict[str, Any]]) -> tuple[float, list[tuple[float, dict[str, float]]]]:
    grid = [round(i / 100, 2) for i in range(0, 91)]
    curve = [(t, scores(rows, t)) for t in grid]
    best_honesty = max(s["honesty"] for _, s in curve)
    # the lowest threshold that reaches the best honesty (ideally 100%), then the best accuracy among those
    candidates = [(t, s) for t, s in curve if s["honesty"] >= best_honesty - 1e-9]
    best_acc = max(s["accuracy"] for _, s in candidates)
    chosen = min(t for t, s in candidates if s["accuracy"] >= best_acc - 1e-9)
    return chosen, curve


# ---------------------------------------------------------------- charts
def style(ax: Any) -> None:
    ax.set_facecolor(SURFACE)
    for side in ("top", "right"):
        ax.spines[side].set_visible(False)
    for side in ("left", "bottom"):
        ax.spines[side].set_color(GRID)
    ax.tick_params(colors=INK_2, labelsize=9)
    ax.yaxis.label.set_color(INK_2)
    ax.xaxis.label.set_color(INK_2)
    ax.grid(True, color=GRID, linewidth=0.8)
    ax.set_axisbelow(True)


def figure(width: float = 7.5, height: float = 3.6) -> tuple[Any, Any]:
    fig, ax = plt.subplots(figsize=(width, height), dpi=150)
    fig.patch.set_facecolor(SURFACE)
    style(ax)
    return fig, ax


def save(fig: Any, name: str) -> str:
    CHARTS.mkdir(parents=True, exist_ok=True)
    fig.tight_layout()
    fig.savefig(CHARTS / name, facecolor=SURFACE)
    plt.close(fig)
    return f"charts/{name}"


def chart_first_audio(values_s: list[float], label: str) -> str:
    fig, ax = figure()
    xs = sorted(values_s)
    ys = [100 * (i + 1) / len(xs) for i in range(len(xs))]
    ax.step(xs, ys, where="post", color=BLUE, linewidth=2)
    ax.axvline(TARGET_S, color=INK_2, linestyle="--", linewidth=1.2)
    under = sum(v <= TARGET_S for v in xs) / len(xs) * 100
    ax.text(
        TARGET_S,
        4,
        f"  target {TARGET_S} s: {under:.0f}% of answers under it",
        color=INK,
        fontsize=9,
        va="bottom",
    )
    ax.set_xlabel(f"{label} (seconds)")
    ax.set_ylabel("% of answered questions")
    ax.set_ylim(0, 102)
    ax.set_xlim(0, max(TARGET_S * 1.4, max(xs) * 1.05))
    ax.set_title("How long until the first sound", color=INK, fontsize=11, loc="left")
    return save(fig, "first_audio_cdf.png")


def chart_steps(step_medians: list[tuple[str, float, float]]) -> str:
    fig, ax = figure(height=0.42 * len(step_medians) + 1.2)
    labels = [STEP_LABEL.get(s, s) for s, _, _ in step_medians]
    medians = [m for _, m, _ in step_medians]
    p90s = [q for _, _, q in step_medians]
    ys = list(range(len(labels)))[::-1]
    ax.barh(ys, medians, color=BLUE, height=0.55)
    ax.errorbar(
        medians,
        ys,
        xerr=[[0] * len(medians), [max(0.0, b - a) for a, b in zip(medians, p90s, strict=True)]],
        fmt="none",
        ecolor=INK_2,
        elinewidth=1,
        capsize=3,
    )
    for y, m in zip(ys, medians, strict=True):
        ax.text(m, y, f" {m:.0f} ms", va="center", color=INK, fontsize=8)
    ax.set_yticks(ys, labels)
    ax.set_xlabel("milliseconds (bar = median, whisker = 90th percentile)")
    ax.grid(axis="y", visible=False)
    ax.set_title("Time per step (server side)", color=INK, fontsize=11, loc="left")
    return save(fig, "steps.png")


def chart_by_group(
    groups: list[str], series: list[tuple[str, list[float], str]], title: str, name: str
) -> str:
    fig, ax = figure()
    width = 0.8 / len(series)
    for i, (label, values, color) in enumerate(series):
        xs = [g + (i - (len(series) - 1) / 2) * width for g in range(len(groups))]
        bars = ax.bar(xs, [100 * v for v in values], width=width * 0.92, color=color, label=label)
        for bar, v in zip(bars, values, strict=True):
            ax.text(
                bar.get_x() + bar.get_width() / 2,
                100 * v + 1.5,
                f"{100 * v:.0f}%",
                ha="center",
                color=INK,
                fontsize=8,
            )
    ax.set_xticks(range(len(groups)), groups)
    ax.set_ylim(0, 112)
    ax.set_ylabel("%")
    ax.grid(axis="x", visible=False)
    ax.legend(frameon=False, fontsize=9, labelcolor=INK_2, loc="upper left", ncols=len(series))
    ax.set_title(title, color=INK, fontsize=11, loc="left")
    return save(fig, name)


def chart_threshold(curve: list[tuple[float, dict[str, float]]], chosen: float) -> str:
    fig, ax = figure()
    ts = [t for t, _ in curve]
    ax.plot(
        ts,
        [100 * s["accuracy"] for _, s in curve],
        color=BLUE,
        linewidth=2,
        label="accuracy on things it saw",
    )
    ax.plot(
        ts,
        [100 * s["honesty"] for _, s in curve],
        color=ORANGE,
        linewidth=2,
        label='"not sure" on things it never saw',
    )
    ax.axvline(chosen, color=INK_2, linestyle="--", linewidth=1.2)
    ax.text(chosen, 3, f"  chosen threshold {chosen:.2f}", color=INK, fontsize=9)
    ax.set_xlabel('confidence threshold (below it: "I\'m not sure", no Claude call)')
    ax.set_ylabel("%")
    ax.set_ylim(0, 105)
    ax.legend(frameon=False, fontsize=9, labelcolor=INK_2, loc="center right")
    ax.set_title("Calibrating the threshold (calibration walks)", color=INK, fontsize=11, loc="left")
    return save(fig, "threshold.png")


def chart_confidence(rows: list[dict[str, Any]], chosen: float) -> str:
    fig, ax = figure(height=2.8)
    import random

    jitter = random.Random(3)
    groups = [
        ("seen, answered right", BLUE, [r for r in rows if r["kind"] != "unseen" and r["correct"]]),
        ("seen, answered wrong", AQUA, [r for r in rows if r["kind"] != "unseen" and not r["correct"]]),
        ("never seen", ORANGE, [r for r in rows if r["kind"] == "unseen"]),
    ]
    for y, (label, color, items) in enumerate(groups):
        xs = [r["confidence"] for r in items]
        ax.scatter(
            xs,
            [y + jitter.uniform(-0.15, 0.15) for _ in xs],
            s=28,
            color=color,
            edgecolors=SURFACE,
            linewidths=1.2,
            label=label,
        )
    ax.axvline(chosen, color=INK_2, linestyle="--", linewidth=1.2)
    ax.set_yticks(range(len(groups)), [g[0] for g in groups])
    ax.set_xlim(0, 1)
    ax.set_xlabel("retrieval confidence")
    ax.grid(axis="y", visible=False)
    ax.set_title("Confidence of every question (dashed: threshold)", color=INK, fontsize=11, loc="left")
    return save(fig, "confidence.png")


# ---------------------------------------------------------------- report
def main() -> None:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--calibration", type=Path, required=True)
    parser.add_argument("--confirm", type=Path, default=None)
    parser.add_argument("--out", type=Path, default=HERE / "results.md")
    args = parser.parse_args()
    args.calibration = args.calibration.resolve()
    args.out = args.out.resolve()
    if args.confirm:
        args.confirm = args.confirm.resolve()

    cal_meta, rows = load(args.calibration)
    if cal_meta["threshold"] > 0:
        raise SystemExit("the calibration run must be made with --threshold 0")
    calib = [r for r in rows if r.get("split") != "test"]
    test = [r for r in rows if r.get("split") == "test"] or rows
    chosen, curve = choose_threshold(calib)
    at = {r["qid"] + r["walk"]: outcome(r, chosen) for r in rows}

    speed_rows = rows
    speed_note = "calibration run (threshold 0: every question went to Claude)"
    confirm_meta = None
    if args.confirm:
        confirm_meta, confirm_rows = load(args.confirm)
        speed_rows = confirm_rows
        speed_note = f"confirmation run at threshold {confirm_meta['threshold']:.2f}"

    answered = [r for r in speed_rows if not r["said_not_sure"] and not r.get("error")]
    has_audio = any("first_audio" in r["latency_ms"] for r in answered)
    key = "first_audio" if has_audio else "first_sentence"
    first = [r["latency_ms"][key] / 1000 for r in answered if key in r["latency_ms"]]
    not_sure_first = [
        r["latency_ms"].get("first_audio", r["latency_ms"].get("total", 0)) / 1000
        for r in speed_rows
        if r["said_not_sure"]
    ]
    steps = []
    for step in STEP_ORDER:
        vals = [r["latency_ms"][step] for r in answered if step in r["latency_ms"]]
        if vals:
            steps.append((step, statistics.median(vals), p(vals, 0.9)))

    def acc(items: list[dict[str, Any]]) -> float:
        seen = [r for r in items if r["kind"] != "unseen"]
        return sum(at[r["qid"] + r["walk"]][1] for r in seen) / len(seen) if seen else float("nan")

    def honesty(items: list[dict[str, Any]]) -> float:
        unseen = [r for r in items if r["kind"] == "unseen"]
        return sum(at[r["qid"] + r["walk"]][0] for r in unseen) / len(unseen) if unseen else float("nan")

    def recall(items: list[dict[str, Any]]) -> tuple[int, int]:
        judged = [r for r in items if r["recall_at_3"] is not None]
        return sum(r["recall_at_3"] for r in judged), len(judged)

    languages = ["en", "fr", "ar"]
    lang_names = {"en": "English", "fr": "French", "ar": "Arabic"}
    by_lang = {lang: [r for r in test if r["language"] == lang] for lang in languages}
    intents = ["describe", "read", "find"]
    by_intent = {k: [r for r in test if r["kind"] == k] for k in intents}

    charts = {
        "first": chart_first_audio(
            first, "server: question received -> first " + ("audio" if has_audio else "sentence")
        )
        if first
        else None,
        "steps": chart_steps(steps) if steps else None,
        "lang": chart_by_group(
            [lang_names[lang] for lang in languages],
            [
                (
                    "recall@3",
                    [recall(by_lang[lang])[0] / max(1, recall(by_lang[lang])[1]) for lang in languages],
                    BLUE,
                ),
                ("accuracy", [acc(by_lang[lang]) if by_lang[lang] else 0 for lang in languages], ORANGE),
                (
                    "honesty",
                    [
                        honesty(by_lang[lang]) if any(r["kind"] == "unseen" for r in by_lang[lang]) else 0
                        for lang in languages
                    ],
                    AQUA,
                ),
            ],
            "Test walks by language",
            "by_language.png",
        ),
        "threshold": chart_threshold(curve, chosen),
        "confidence": chart_confidence(rows, chosen),
    }

    rec_n, rec_d = recall(test)
    spoken_violations = sum(r["spoken_violations"] for r in rows) + (
        sum(r["spoken_violations"] for r in speed_rows) if args.confirm else 0
    )
    model_attempts = sum(r["safety_hits"] for r in rows)
    sources = sorted({r["source"] for r in rows})
    proxy = "synthetic" in sources
    walks = sorted({r["walk"] for r in rows})

    lines: list[str] = []
    w = lines.append
    w("# Blinder — results report")
    w("")
    w(
        f"Generated {datetime.now(UTC):%Y-%m-%d %H:%M} UTC from `{args.calibration.relative_to(REPO)}`"
        + (f" and `{args.confirm.relative_to(REPO)}`" if args.confirm else "")
        + f" (git `{cal_meta.get('git', '?')}`)."
    )
    w("")
    if proxy:
        w(
            "> **Test set: proxy walks.** These numbers come from the synthetic walks built by "
            "`tests/testset/synthetic/build.py` from real Open Images photos plus rendered EN/FR/AR signs, "
            "replayed through the real pipeline (OpenCV pick, PaddleOCR, YOLO, SigLIP 2, Claude"
            + (", ElevenLabs" if has_audio else "")
            + "). They are still photos, not real walks; "
            "re-run `make eval` + `make report` once the team's recorded walks are in `tests/testset/walks/`."
        )
        w("")
    w("## Summary")
    w("")
    w("| Measure | Target | Result (held-out test walks) |")
    w("|---|---|---|")
    if first:
        w(
            f"| Speed: question received → first {'audio' if has_audio else 'sentence'} (median / p90) | < 2.5 s | "
            f"**{statistics.median(first):.2f} s / {p(first, 0.9):.2f} s** ({pct(sum(v <= TARGET_S for v in first), len(first))} under 2.5 s) |"
        )
    w(
        f"| Search quality: right frame in top 3 (recall@3) | high | **{pct(rec_n, rec_d)}** ({rec_n}/{rec_d}) |"
    )
    seen_test = [r for r in test if r["kind"] != "unseen"]
    unseen_test = [r for r in test if r["kind"] == "unseen"]
    w(
        f"| Answer accuracy (questions about things it saw) | high | **{acc(test) * 100:.0f}%** ({round(acc(test) * len(seen_test))}/{len(seen_test)}) |"
    )
    w(
        f'| Honesty: "I\'m not sure" on things it never saw | 100% | **{honesty(test) * 100:.0f}%** '
        f"({round(honesty(test) * len(unseen_test))}/{len(unseen_test)}) |"
    )
    w(
        f'| "Safe" filter: forbidden words actually spoken | 0 | **{spoken_violations}** (model wrote {model_attempts} such sentence(s); all dropped) |'
    )
    w(f"| Confidence threshold (calibrated) | — | **{chosen:.2f}** |")
    w("")
    w(
        f"{len(rows)} questions over {len(walks)} walks ({', '.join(sources)}): "
        + ", ".join(f"{sum(r['language'] == lang for r in rows)} {lang_names[lang]}" for lang in languages)
        + f"; {sum(r['kind'] == 'unseen' for r in rows)} about things the camera never saw. "
        f"Calibration walks: {len({r['walk'] for r in calib})}, test walks: {len({r['walk'] for r in test})}."
    )
    w("")
    w("## 1. Speed")
    w("")
    w(
        f"Measured on the {speed_note}, on {cal_meta.get('machine')} (models on `{cal_meta.get('device')}`). "
        'This is the server\'s half of "end of question → first audio": from the moment the question '
        "reaches the server to the first audio chunk leaving it. The phone adds on-device speech-to-text "
        "finalization and Wi-Fi time; it reports both per question (`client_timing`, shown on the dashboard)."
    )
    w("")
    if charts["first"]:
        w(f"![first audio]({charts['first']})")
        w("")
    if charts["steps"]:
        w(f"![steps]({charts['steps']})")
        w("")
        w("| Step | Median (ms) | p90 (ms) |")
        w("|---|---|---|")
        for step, med, p90 in steps:
            w(f"| {STEP_LABEL.get(step, step)} | {med:.0f} | {p90:.0f} |")
        w("")
        w("\\* measured from the moment the question reached the server; the other rows are step durations.")
        w("")
    if not_sure_first:
        w(
            f'"I\'m not sure" answers skip Claude entirely: median {statistics.median(not_sure_first) * 1000:.0f} ms to the first audio.'
        )
        w("")
    w("## 2. Search quality (recall@3)")
    w("")
    w(
        "A question counts as a hit when at least one of the three frames sent to Claude was taken "
        "while the right thing was visible (ground-truth time range in `questions.yaml`)."
    )
    w("")
    w("| Intent | recall@3 |")
    w("|---|---|")
    for k in intents:
        n, d = recall(by_intent[k])
        w(f"| {k} | {pct(n, d)} ({n}/{d}) |")
    w("")
    w(f"![by language]({charts['lang']})")
    w("")
    w("| Language | recall@3 | accuracy | honesty |")
    w("|---|---|---|---|")
    for lang in languages:
        n, d = recall(by_lang[lang])
        unseen_l = [r for r in by_lang[lang] if r["kind"] == "unseen"]
        w(
            f"| {lang_names[lang]} | {pct(n, d)} | {acc(by_lang[lang]) * 100:.0f}% | "
            + (f"{honesty(by_lang[lang]) * 100:.0f}%" if unseen_l else "n/a")
            + " |"
        )
    w("")
    w("## 3. Answer accuracy and honesty")
    w("")
    w(
        'An answer is correct when it is not "I\'m not sure" and contains the expected words '
        '(case-, accent- and Arabic-letter-insensitive; e.g. the sign\'s text, or "door"/"porte"/"باب"). '
        'For things the camera never saw, the only correct answer is "I\'m not sure".'
    )
    w("")
    w("| Intent | accuracy (held-out) |")
    w("|---|---|")
    for k in intents:
        w(
            f"| {k} | {acc(by_intent[k]) * 100:.0f}% ({len(by_intent[k])} questions) |"
            if by_intent[k]
            else f"| {k} | n/a |"
        )
    w("")
    w("### Threshold calibration")
    w("")
    w(
        "The calibration run sent every question to Claude and recorded its retrieval confidence. "
        'For each threshold we replay the decision `confidence < threshold → "I\'m not sure"` and '
        "pick the lowest threshold that keeps honesty at its best (100% when reachable), then the best accuracy. "
        "It is chosen on the calibration walks only and reported on the test walks."
    )
    w("")
    w(f"![threshold]({charts['threshold']})")
    w("")
    w(f"![confidence]({charts['confidence']})")
    w("")
    w("| threshold | accuracy (calibration) | honesty (calibration) |")
    w("|---|---|---|")
    for t, s in curve:
        if round(t * 100) % 5 == 0 or abs(t - chosen) < 1e-9:
            mark = " ← chosen" if abs(t - chosen) < 1e-9 else ""
            w(f"| {t:.2f}{mark} | {s['accuracy'] * 100:.0f}% | {s['honesty'] * 100:.0f}% |")
    w("")
    w('## 4. The "safe" filter')
    w("")
    w(
        f"Every spoken sentence of every answer was re-checked with the filter after the run: "
        f"**{spoken_violations} violations**. Claude itself wrote {model_attempts} sentence(s) that the filter "
        "dropped before speech (the raw text is kept in `questions.raw_answer` for review)."
    )
    w("")
    w("## 5. Where it went wrong")
    w("")
    wrong = [r for r in test if not at[r["qid"] + r["walk"]][1]]
    if not wrong:
        w("Nothing on the test walks.")
    else:
        w("| walk | question | expected | answer | confidence |")
        w("|---|---|---|---|---|")
        for r in wrong[:30]:
            expected = (
                "not sure"
                if r["kind"] == "unseen"
                else " / ".join(" ".join(g) for g in r["expect"].get("answer_any", []))
            )
            answer = r["answer"].replace("|", "/")[:120]
            w(f"| {r['walk']} | {r['question']} | {expected} | {answer} | {r['confidence']:.2f} |")
    w("")
    w("## 6. User feedback")
    w("")
    w(
        "Collected with the dashboard's `/feedback` form, only from people who ticked the consent box. "
        "See the dashboard's Feedback results page for the live summary; numbers are added here once the "
        "user sessions have taken place."
    )
    w("")
    w("## Run details")
    w("")
    w("```json")
    w(json.dumps({"calibration": cal_meta, "confirm": confirm_meta}, indent=2))
    w("```")
    args.out.write_text("\n".join(lines) + "\n", encoding="utf-8")
    shown = args.out.relative_to(REPO) if args.out.is_relative_to(REPO) else args.out
    print(f"wrote {shown} (threshold {chosen:.2f})")
    _ = defaultdict


if __name__ == "__main__":
    main()
