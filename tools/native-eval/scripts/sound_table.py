"""Before → after table of the sound evaluation (results/sound-before.json, results/sound-after.json).
Usage: python3 -I scripts/sound_table.py <tools/native-eval dir>"""
import json, os, sys
root = sys.argv[1]
before = {r["file"]: r for r in json.load(open(os.path.join(root, "results", "sound-before.json")))}
after = {r["file"]: r for r in json.load(open(os.path.join(root, "results", "sound-after.json")))}
files = [f for f in after if f in before]
kinds = ["siren", "carHorn", "smokeAlarm", "reversing", "glassBreaking", "bicycleBell", "knocking", "doorbell", "dogBarking", "babyCrying"]
def stats(rows, kind):
    hits = sum(kind in r["alerts"] for r in rows)
    hint = sum(kind not in r["alerts"] and kind in r["hints"] for r in rows)
    silent = len(rows) - hits - hint
    wrong = sum(len([a for a in r["alerts"] if a != kind]) for r in rows)
    return hits, hint, silent, wrong
print("| kind | n | alerted before → after | hint only (\"I'm not sure\") | silent miss | alerts of another kind |")
print("|---|---|---|---|---|---|")
for kind in kinds:
    rows_b = [before[f] for f in files if before[f]["kind"] == kind]
    rows_a = [after[f] for f in files if after[f]["kind"] == kind]
    if not rows_a:
        continue
    b, a = stats(rows_b, kind), stats(rows_a, kind)
    def arrow(x, y): return f"{x}" if x == y else f"**{x} → {y}**"
    print(f"| {kind} | {len(rows_a)} | {arrow(b[0], a[0])} ({round(100 * a[0] / len(rows_a))} %) | {arrow(b[1], a[1])} | {arrow(b[2], a[2])} | {arrow(b[3], a[3])} |")
neg_b = [before[f] for f in files if before[f]["kind"].startswith("negative")]
neg_a = [after[f] for f in files if after[f]["kind"].startswith("negative")]
minutes = sum(r["windows"] for r in neg_a) * 0.75 / 60
alerts_b = sum(len(r["alerts"]) for r in neg_b); alerts_a = sum(len(r["alerts"]) for r in neg_a)
print(f"| negatives ({len(neg_a)} clips, {minutes:.0f} min: speech, music, streets, rain, engines, alarm clocks, bells, typing…) | {len(neg_a)} | false alerts {alerts_b} → {alerts_a} | files with a hint {sum(bool(r['hints']) for r in neg_b)} → {sum(bool(r['hints']) for r in neg_a)} | — | — |")
