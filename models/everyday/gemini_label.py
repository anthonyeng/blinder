"""Complete labels for Everyday training photos from Gemini: every instance of our 80 classes in a photo.

Why: the photos in data/ come from Open Images V7 and LVIS, which box only the classes checked in each photo (a
photo picked for "wallet" can show three unboxed people). Ultralytics' class loss counts every unboxed object as
background, so fine-tuning on them taught the model to stop seeing things (12-01: held-out mAP50 0.584 -> 0.118
after one epoch; train.py, federated.py). Here Gemini boxes every instance of the 80 classes in ~800 training
photos and its boxes are added to the human ones, so the plain loss is valid on those photos.

Photos: ~60 % picked round-robin over the classes Everyday is weak at today (YOLO11 beats it: person, mobile phone,
remote control, scissors, cup, chair, bench, traffic light, truck, laptop, fork, sink, microwave; YOLOE beats it:
wallet, key, headphones, sculpture, towel, toilet paper), found by their existing labels; the rest at random from
data/images/train. Fixed seed; the pick is kept in data_gemini/pick.json.

Labels: gemini-2.5-flash with thinking off (Google's advice for boxes), 7 photos at a time, 90 s timeout, 3 retries
with backoff. A reply that is not a JSON list of {label, box_2d} (or was cut off) is retried, then skipped and logged.
Labels map to our classes by exact name, else ignoring case and plural; other names are dropped (and counted).
box_2d [ymin, xmin, ymax, xmax] in 0-1000 becomes YOLO cx cy w h in 0-1. Union with the human labels: a Gemini box
with IoU >= 0.6 to a human box of the same class is dropped, so the human box wins; so is a looser box around an
object a human boxed (a human box's one-to-one match at IoU >= 0.3).

Writes (data_gemini/ is gitignored, like data/):
    data_gemini/images/train/*.jpg   symlinks to data/images/train
    data_gemini/labels/train/*.txt   human + Gemini boxes
    data_gemini/data_gemini.yaml     train = those photos, val = data/images/val (the existing val split)
    data_gemini/gemini_raw.jsonl     every reply and every failed attempt; the resume log (labelled photos are skipped)
    results/gemini_labels.json       per class: human boxes, Gemini boxes, dropped as the human box, added; tokens

    uv run --project ../door-yolo python gemini_label.py               # label (resumes), then build data_gemini/
    uv run --project ../door-yolo python gemini_label.py --limit 10    # a pilot: 10 new photos, then build
    uv run --project ../door-yolo python gemini_label.py --build-only  # rebuild data_gemini/ from the raw log
    uv run --project . python train.py --data data_gemini/data_gemini.yaml --plain-loss ...

Standard library only. The key is GEMINI_API_KEY in the repo's .env (or the environment); it is never printed.
"""

from __future__ import annotations

import argparse
import base64
import http.client
import json
import os
import random
import re
import threading
import time
import urllib.error
import urllib.request
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path

from classes import NAMES

HERE = Path(__file__).resolve().parent
REPO = HERE.parent.parent
DATA = HERE / "data"
TRAIN_IMAGES = DATA / "images" / "train"
TRAIN_LABELS = DATA / "labels" / "train"
OUT = HERE / "data_gemini"
RAW = OUT / "gemini_raw.jsonl"
PICK = OUT / "pick.json"
YAML = OUT / "data_gemini.yaml"
STATS = HERE / "results" / "gemini_labels.json"
API = "https://generativelanguage.googleapis.com/v1beta/models/{}:generateContent"

# Where Everyday loses today (results/phone_comparison.md, results/routing.md)
WEAK = {"yolo11": ["person", "mobile phone", "remote control", "scissors", "cup", "chair", "bench", "traffic light",
                   "truck", "laptop", "fork", "sink", "microwave"],
        "yoloe": ["wallet", "key", "headphones", "sculpture", "towel", "toilet paper"]}
WEAK_CLASSES = WEAK["yolo11"] + WEAK["yoloe"]

SAME_IOU = 0.6  # a Gemini box this close to a human box of its class is that box: the human one is kept
LOOSE_IOU = 0.3  # ... and so is a human box's one-to-one match down to this IoU (see merge)
REPEAT_IOU = 0.85  # Gemini listing one object twice
FOUND_IOU = 0.5  # a human box counts as found by Gemini (its recall, a quality check)
MIN_SIDE = 0.004  # boxes thinner than this (2.5 px at 640) are dropped

# What our merged classes cover (classes.py: their Open Images and LVIS names)
NOTES = ("person = any human, one box per person; car = cars, vans and taxis; truck = trucks and pickups; "
         "traffic sign = any road or street sign except stop signs; street light = street lamps and lampposts; "
         "trash can = bins and waste containers; cart = shopping carts and trolleys; chair = any chair or armchair "
         "(not couches or benches); couch = sofas and loveseats; table = any table or desk; cabinet = cupboards, "
         "kitchen and bathroom cabinets, chests of drawers, wardrobes, nightstands, filing cabinets; lamp = table, "
         "desk and floor lamps; houseplant = potted plants; sculpture = statues, busts and figurines; tap = faucets; "
         "towel = bath, hand, kitchen and paper towels; toilet paper = toilet paper rolls; stove = kitchen stoves "
         "and cooktops; fan = electric and ceiling fans; cup = mugs, coffee cups and teacups; wine glass = stemmed "
         "glasses; plate = plates, platters and saucers; computer monitor = computer screens; mobile phone = "
         "smartphones and cell phones; headphones = headphones, earphones, earbuds and headsets; glasses = "
         "eyeglasses, not drinking glasses; handbag = handbags, purses, clutches and shoulder bags; suitcase = "
         "suitcases and briefcases; pen = pens and markers; box = cardboard boxes, cartons and storage boxes; "
         "clock = clocks, not wristwatches; watch = wristwatches; door handle = door handles and doorknobs")

# box_2d before label, as Gemini was trained: asked for {"label", "box_2d"} (12-01 pilot), half the replies had boxes
# of 5-11 numbers or looped until the token limit.
PROMPT = (f"Detect the 2D bounding boxes of every visible instance of these {len(NAMES)} object classes: "
          f"{', '.join(NAMES)}.\n"
          f"Class notes: {NOTES}.\n"
          'Output a JSON list where each entry contains the 2D bounding box in "box_2d" and the class name, written '
          'exactly as above, in "label": [{"box_2d": [ymin, xmin, ymax, xmax], "label": "<class>"}, ...], coordinates '
          "normalized to 0-1000. One tight box per object instance, never one box around a group. Include small, "
          "distant, partly visible and occluded objects, not only the main subject. Skip objects of any other kind. "
          "Output [] if there are none.")


# --------------------------------------------------------------------------- photos


def label_rows(path: Path) -> list[tuple[int, tuple[float, float, float, float]]]:
    """A YOLO label file -> [(class, (cx, cy, w, h))]."""
    out = []
    for line in path.read_text().splitlines() if path.exists() else []:
        v = line.split()
        if len(v) == 5:
            out.append((int(v[0]), tuple(float(x) for x in v[1:])))
    return out


def pick_photos(n: int, weighted: float, seed: int) -> list[dict]:
    """round(n * weighted) photos round-robin over WEAK_CLASSES (by their existing labels), the rest at random."""
    stems = sorted(p.stem for p in TRAIN_IMAGES.glob("*.jpg"))
    has = {s: {c for c, _ in label_rows(TRAIN_LABELS / f"{s}.txt")} for s in stems}
    rng = random.Random(seed)
    pools = {}
    for name in WEAK_CLASSES:
        c = NAMES.index(name)
        pools[name] = [s for s in stems if c in has[s]]
        rng.shuffle(pools[name])
    n_weak, why = round(n * weighted), {}
    while len(why) < n_weak and any(pools.values()):
        for name in WEAK_CLASSES:
            pool = pools[name]
            while pool and pool[-1] in why:
                pool.pop()
            if pool and len(why) < n_weak:
                why[pool.pop()] = name
    rest = [s for s in stems if s not in why]
    rng.shuffle(rest)
    for s in rest[:n - len(why)]:
        why[s] = "random"
    order = list(why)
    rng.shuffle(order)  # label in a mixed order, so a cut-short run is still a fair sample
    return [{"stem": s, "why": why[s]} for s in order]


# --------------------------------------------------------------------------- replies


FENCE = re.compile(r"^```(?:json)?\s*|\s*```$")


def parse_reply(text: str) -> list[dict]:
    """The reply's list of {label, box_2d}. ValueError when it is not one (the reply is then retried)."""
    t = FENCE.sub("", text.strip())
    try:
        d = json.loads(t)
    except json.JSONDecodeError:
        i, j = t.find("["), t.rfind("]")
        if i < 0 or j <= i:
            raise ValueError("no JSON list in the reply") from None
        d = json.loads(t[i:j + 1])
    if isinstance(d, dict):  # {"objects": [...]}
        lists = [v for v in d.values() if isinstance(v, list)]
        if len(lists) != 1:
            raise ValueError("a JSON object, not a list")
        d = lists[0]
    if not isinstance(d, list):
        raise ValueError(f"JSON {type(d).__name__}, not a list")
    out = []
    for o in d:
        o = o if isinstance(o, dict) else {}
        label = next((o[k] for k in ("label", "name", "class") if isinstance(o.get(k), str)), None)
        box = o.get("box_2d", o.get("bbox"))
        if label is None or not isinstance(box, list) or len(box) != 4 or \
                not all(isinstance(v, (int, float)) for v in box):
            raise ValueError(f"an item without a label and a 4-number box_2d: {json.dumps(o)[:100]}")
        out.append({"label": label, "box_2d": [float(v) for v in box]})
    return out


def _norm(s: str) -> str:
    return re.sub(r"\s+", " ", s.replace("_", " ").replace("-", " ").strip().lower())


EXACT = {n: i for i, n in enumerate(NAMES)}
LOOSE = {_norm(n): i for i, n in enumerate(NAMES)}


def class_id(label: str) -> int | None:
    """Our class for a Gemini label: the exact name, else ignoring case and a plural last word; None = dropped."""
    if label in EXACT:
        return EXACT[label]
    n = _norm(label)
    if n in LOOSE:
        return LOOSE[n]
    head, _, last = n.rpartition(" ")
    cands = []
    if last.endswith("ies"):
        cands.append(last[:-3] + "y")
    if last.endswith("ves"):
        cands += [last[:-3] + "f", last[:-3] + "fe"]
    if last.endswith("es"):
        cands.append(last[:-2])
    if last.endswith("s"):
        cands.append(last[:-1])
    for w in cands:
        c = LOOSE.get(f"{head} {w}".strip())
        if c is not None:
            return c
    return None


def to_yolo(box_2d: list[float]) -> tuple[float, float, float, float] | None:
    """[ymin, xmin, ymax, xmax] in 0-1000 -> (cx, cy, w, h) in 0-1; None for a degenerate box."""
    y0, x0, y1, x1 = (min(max(v / 1000.0, 0.0), 1.0) for v in box_2d)
    x0, x1 = sorted((x0, x1))
    y0, y1 = sorted((y0, y1))
    if x1 - x0 < MIN_SIDE or y1 - y0 < MIN_SIDE:
        return None
    return (x0 + x1) / 2, (y0 + y1) / 2, x1 - x0, y1 - y0


def iou(a: tuple, b: tuple) -> float:
    """IoU of two (cx, cy, w, h) boxes (normalized coordinates keep IoU unchanged)."""
    iw = min(a[0] + a[2] / 2, b[0] + b[2] / 2) - max(a[0] - a[2] / 2, b[0] - b[2] / 2)
    ih = min(a[1] + a[3] / 2, b[1] + b[3] / 2) - max(a[1] - a[3] / 2, b[1] - b[3] / 2)
    inter = max(iw, 0.0) * max(ih, 0.0)
    union = a[2] * a[3] + b[2] * b[3] - inter
    return inter / union if union > 0 else 0.0


def merge(stem: str, dets: list[dict]) -> dict:
    """Human boxes + Gemini boxes for one photo, with what happened to each Gemini box."""
    human = label_rows(TRAIN_LABELS / f"{stem}.txt")
    gem, dropped, tiny, repeats = [], [], 0, 0
    for d in dets:
        c = class_id(d["label"])
        if c is None:
            dropped.append(d["label"])
            continue
        b = to_yolo(d["box_2d"])
        if b is None:
            tiny += 1
        elif any(gc == c and iou(gb, b) >= REPEAT_IOU for gc, gb in gem):
            repeats += 1
        else:
            gem.append((c, b))
    # The human box wins: a Gemini box is dropped at IoU >= SAME_IOU with a human box of its class, and also when it
    # is a human box's one-to-one match at IoU >= LOOSE_IOU (a loose box around an object a human boxed: the 12-01
    # pilot added a second "bathtub" and "spoon" at IoU 0.51). Pairs are matched greedily, highest IoU first.
    pairs = sorted(((iou(hb, gb), i, j) for i, (hc, hb) in enumerate(human) for j, (gc, gb) in enumerate(gem)
                    if hc == gc), reverse=True)
    matched, h_used = set(), set()
    for v, i, j in pairs:
        if v >= LOOSE_IOU and i not in h_used and j not in matched:
            h_used.add(i)
            matched.add(j)
    same = {j for v, _, j in pairs if v >= SAME_IOU}
    loose = matched - same
    found = [any(gc == hc and iou(gb, hb) >= FOUND_IOU for gc, gb in gem) for hc, hb in human]
    return {"human": human, "gemini": gem, "added": [g for j, g in enumerate(gem) if j not in same | loose],
            "same": [gem[j] for j in sorted(same)], "loose": [gem[j] for j in sorted(loose)], "found": found,
            "dropped": dropped, "tiny": tiny, "repeats": repeats}


# --------------------------------------------------------------------------- Gemini


def api_key() -> str:
    if os.environ.get("GEMINI_API_KEY"):
        return os.environ["GEMINI_API_KEY"]
    for line in (REPO / ".env").read_text().splitlines():
        k, _, v = line.partition("=")
        if k.strip() == "GEMINI_API_KEY" and v.strip():
            return v.strip().strip("'\"")
    raise SystemExit(f"no GEMINI_API_KEY in the environment or {REPO / '.env'}")


class Labeller:
    def __init__(self, key: str, model: str, timeout: float, retries: int) -> None:
        self.key, self.model, self.timeout, self.retries = key, model, timeout, retries
        self.lock = threading.Lock()
        self.stop = threading.Event()
        self.fatal: str | None = None

    def log(self, rec: dict) -> None:
        rec["time"] = time.strftime("%Y-%m-%d %H:%M:%S")
        with self.lock, RAW.open("a") as f:
            f.write(json.dumps(rec) + "\n")

    def request(self, image: bytes) -> dict:
        body = {"contents": [{"parts": [{"inline_data": {"mime_type": "image/jpeg",
                                                         "data": base64.b64encode(image).decode()}},
                                        {"text": PROMPT}]}],
                "generationConfig": {"response_mime_type": "application/json", "temperature": 0.5,
                                     "maxOutputTokens": 4096, "thinkingConfig": {"thinkingBudget": 0}}}
        req = urllib.request.Request(API.format(self.model), data=json.dumps(body).encode(),
                                     headers={"content-type": "application/json", "x-goog-api-key": self.key})
        with urllib.request.urlopen(req, timeout=self.timeout) as r:
            return json.load(r)

    def label(self, stem: str) -> dict | None:
        """Label one photo: the ok record, or the last failed one; None when stopped before starting."""
        image = (TRAIN_IMAGES / f"{stem}.jpg").read_bytes()
        rec: dict = {}
        for attempt in range(1, self.retries + 2):
            if self.stop.is_set():
                return None
            rec, t0, wait, retry = {"stem": stem, "model": self.model, "attempt": attempt}, time.time(), 0.0, True
            try:
                d = self.request(image)
                cand = (d.get("candidates") or [{}])[0]
                text = "".join(p.get("text", "") for p in (cand.get("content") or {}).get("parts", [])
                               if not p.get("thought"))
                rec.update(usage=d.get("usageMetadata", {}), finish=cand.get("finishReason"), text=text)
                if not d.get("candidates"):
                    retry = False  # blocked prompt: asking again gets the same answer
                    raise ValueError(f"no candidates: {json.dumps(d.get('promptFeedback'))[:200]}")
                if rec["finish"] not in (None, "STOP"):
                    retry = rec["finish"] == "MAX_TOKENS"
                    raise ValueError(f"finishReason {rec['finish']}")
                rec["n"] = len(parse_reply(text))
                rec.update(ok=True, seconds=round(time.time() - t0, 1))
                self.log(rec)
                return rec
            except urllib.error.HTTPError as e:
                msg = e.read().decode(errors="replace")
                rec.update(http=e.code, error=msg[:400])
                if e.code in (401, 403, 404) or (e.code == 400 and "API key" in msg):
                    self.fatal = f"HTTP {e.code}: {msg[:200]}"
                    self.stop.set()
                    retry = False
                elif e.code == 400:
                    retry = False  # this photo's request is bad; another try will not help
                elif e.code == 429:
                    m = re.search(r'"retryDelay":\s*"(\d+)', msg)
                    wait = min(float(m.group(1)) if m else 20.0 * 2 ** (attempt - 1), 120.0)
            except (OSError, http.client.HTTPException) as e:  # timeouts, resets, DNS
                rec["error"] = f"{type(e).__name__}: {e}"
            except ValueError as e:  # not JSON, a cut-off reply, a malformed item
                rec["error"] = f"bad reply: {e}"
            rec.update(ok=False, seconds=round(time.time() - t0, 1))
            self.log(rec)
            if not retry or attempt > self.retries:
                break
            time.sleep((wait or 4.0 * 2 ** (attempt - 1)) + random.uniform(0, 2))
        return rec


def read_raw() -> list[dict]:
    if not RAW.exists():
        return []
    out = []
    for line in RAW.read_text().splitlines():
        try:
            out.append(json.loads(line))
        except json.JSONDecodeError:
            pass  # a line cut by a kill
    return out


def tokens(recs: list[dict]) -> dict:
    t = Counter()
    for r in recs:
        u = r.get("usage") or {}
        for k in ("promptTokenCount", "candidatesTokenCount", "thoughtsTokenCount", "totalTokenCount"):
            t[k] += u.get(k, 0)
    return {"calls": len(recs), "prompt": t["promptTokenCount"], "output": t["candidatesTokenCount"],
            "thoughts": t["thoughtsTokenCount"], "total": t["totalTokenCount"]}


def run_labelling(todo: list[str], a: argparse.Namespace) -> None:
    lab = Labeller(api_key(), a.model, a.timeout, a.retries)
    t0, done, ok, failed, in_a_row, last = time.time(), 0, 0, 0, 0, 0.0
    print(f"labelling {len(todo)} photos with {a.model}, {a.workers} at a time", flush=True)
    with ThreadPoolExecutor(a.workers) as ex:
        futs = {ex.submit(lab.label, s): s for s in todo}
        for f in as_completed(futs):
            rec = f.result()
            if rec is None:
                continue
            done += 1
            if rec.get("ok"):
                ok, in_a_row = ok + 1, 0
            else:
                failed, in_a_row = failed + 1, in_a_row + 1
                print(f"  FAILED {rec['stem']} after {rec['attempt']} tries: {rec.get('error', '')[:160]}", flush=True)
                if in_a_row >= 12 and not lab.stop.is_set():
                    lab.fatal = f"{in_a_row} photos in a row failed"
                    lab.stop.set()
            if lab.stop.is_set():
                for g in futs:
                    g.cancel()
            if time.time() - last > 30 or done == len(todo):
                last = time.time()
                rate = done / max(time.time() - t0, 1e-6) * 60
                tk = tokens([r for r in read_raw() if r.get("time", "") >= time.strftime(
                    "%Y-%m-%d %H:%M:%S", time.localtime(t0))])
                print(f"{time.strftime('%H:%M:%S')} {done}/{len(todo)} done, {ok} ok, {failed} failed | "
                      f"{rate:.1f} photos/min, ETA {(len(todo) - done) / max(rate, 1e-6):.0f} min | tokens this run: "
                      f"{tk['prompt']} in, {tk['output']} out, {tk['thoughts']} thinking, {tk['calls']} calls",
                      flush=True)
    if lab.fatal:
        print(f"STOPPED: {lab.fatal}", flush=True)


# --------------------------------------------------------------------------- the dataset


def build(pick: list[dict]) -> dict:
    """data_gemini/ from the raw log: labels (human + Gemini), image symlinks, the yaml; results/gemini_labels.json."""
    recs = read_raw()
    good = {}
    for r in recs:
        if r.get("ok"):
            good[r["stem"]] = r  # the latest good reply wins
    (OUT / "images" / "train").mkdir(parents=True, exist_ok=True)
    (OUT / "labels" / "train").mkdir(parents=True, exist_ok=True)
    per = defaultdict(Counter)
    dropped, tiny, repeats, n_photos, why = Counter(), 0, 0, 0, Counter()
    for p in pick:
        s = p["stem"]
        if s not in good:
            continue
        m = merge(s, parse_reply(good[s]["text"]))
        n_photos += 1
        why[p["why"]] += 1
        rows = m["human"] + m["added"]
        (OUT / "labels" / "train" / f"{s}.txt").write_text(
            "".join(f"{c} {b[0]:.6f} {b[1]:.6f} {b[2]:.6f} {b[3]:.6f}\n" for c, b in rows))
        link = OUT / "images" / "train" / f"{s}.jpg"
        if not link.is_symlink():
            link.symlink_to(TRAIN_IMAGES / f"{s}.jpg")
        for (c, _), f in zip(m["human"], m["found"]):
            per[NAMES[c]]["human"] += 1
            per[NAMES[c]]["human_found_by_gemini"] += f
        for key in ("gemini", "same", "loose", "added"):
            for c, _ in m[key]:
                per[NAMES[c]][key] += 1
        dropped.update(m["dropped"])
        tiny += m["tiny"]
        repeats += m["repeats"]
    names = "".join(f"  {i}: {n}\n" for i, n in enumerate(NAMES))
    YAML.write_text(f"# written by gemini_label.py: the photos Gemini labelled (human + Gemini boxes); val is the "
                    f"existing val split\npath: {OUT}\ntrain: images/train\nval: {DATA / 'images' / 'val'}\n"
                    f"names:\n{names}")
    total = Counter()
    for v in per.values():
        total.update(v)
    failed = {r["stem"] for r in recs if not r.get("ok")} - set(good)
    stats = {
        "about": "gemini_label.py: Gemini labels for Everyday training photos, merged with the human labels. Per "
                 "class: human = boxes from Open Images / LVIS; gemini = Gemini's boxes after name mapping; same = "
                 f"dropped as a human box of the class (IoU >= {SAME_IOU}); loose = dropped as a human box's "
                 f"one-to-one match at IoU {LOOSE_IOU}-{SAME_IOU} (a loose box around the same object); added = "
                 f"written to the dataset; human_found_by_gemini = human boxes Gemini also boxed (same class, IoU >= "
                 f"{FOUND_IOU}).",
        "model": next((r["model"] for r in good.values()), None),
        "photos_picked": len(pick), "photos_labelled": n_photos, "photos_failed": len(failed),
        "picked_for": dict(why.most_common()),
        "boxes": {"human": total["human"], "gemini": total["gemini"], "same_as_human": total["same"],
                  "loose_same_as_human": total["loose"], "added": total["added"], "human_found_by_gemini": total["human_found_by_gemini"],
                  "labels_dropped_unknown_name": sum(dropped.values()), "tiny_dropped": tiny,
                  "repeats_dropped": repeats},
        "dropped_names": dict(dropped.most_common(30)),
        "tokens": tokens(recs),
        "per_class": {n: dict(per[n]) for n in sorted(per, key=lambda n: -per[n]["added"])},
    }
    STATS.parent.mkdir(exist_ok=True)
    STATS.write_text(json.dumps(stats, indent=1) + "\n")
    b = stats["boxes"]
    print(f"built {OUT.name}/: {n_photos} photos ({len(failed)} failed), human boxes {b['human']}, Gemini boxes "
          f"{b['gemini']} -> {b['same_as_human']} same as a human box, {b['loose_same_as_human']} loose matches of "
          f"one, {b['added']} added; Gemini found "
          f"{b['human_found_by_gemini']}/{b['human']} human boxes; dropped names {sum(dropped.values())} "
          f"{dict(dropped.most_common(8))}", flush=True)
    print("added per class (top 15):", {n: v.get("added", 0) for n, v in list(stats["per_class"].items())[:15]},
          flush=True)
    print("tokens:", stats["tokens"], flush=True)
    return stats


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--n", type=int, default=800, help="photos to label")
    ap.add_argument("--weighted", type=float, default=0.6, help="share picked for the weak classes")
    ap.add_argument("--seed", type=int, default=0)
    ap.add_argument("--model", default="gemini-2.5-flash")
    ap.add_argument("--workers", type=int, default=7)
    ap.add_argument("--timeout", type=float, default=90.0)
    ap.add_argument("--retries", type=int, default=3)
    ap.add_argument("--limit", type=int, default=0, help="label at most this many new photos (a pilot)")
    ap.add_argument("--build-only", action="store_true", help="no Gemini calls: rebuild data_gemini/ from the log")
    a = ap.parse_args()
    OUT.mkdir(exist_ok=True)
    if PICK.exists():
        pick = json.loads(PICK.read_text())
        if len(pick) != a.n:
            raise SystemExit(f"{PICK} has {len(pick)} photos, not --n {a.n}: move it away to pick again")
    else:
        pick = pick_photos(a.n, a.weighted, a.seed)
        PICK.write_text(json.dumps(pick, indent=0) + "\n")
        print(f"picked {len(pick)} photos: {dict(Counter(p['why'] for p in pick).most_common())}", flush=True)
    if not a.build_only:
        done = {r["stem"] for r in read_raw() if r.get("ok")}
        todo = [p["stem"] for p in pick if p["stem"] not in done]
        print(f"{len(done)} photos already labelled, {len(todo)} to go", flush=True)
        if a.limit:
            todo = todo[:a.limit]
        if todo:
            run_labelling(todo, a)
    build(pick)


if __name__ == "__main__":
    main()
