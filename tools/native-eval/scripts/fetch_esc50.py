"""Adds clips of ESC-50 (K. J. Piczak, "ESC: Dataset for Environmental Sound Classification", 2015;
CC BY-NC 3.0, clips from freesound.org) to media/audio/: the first N clips (by fold) of the classes that
match Blinder's sound kinds, and a few of many other classes as negatives. 5 s clips, 44.1 kHz mono.
Usage: python3 -I scripts/fetch_esc50.py <tools/native-eval dir>"""
import csv, io, json, os, sys, time, urllib.request
root = sys.argv[1]
out_dir = os.path.join(root, "media", "audio")
os.makedirs(out_dir, exist_ok=True)
base = "https://raw.githubusercontent.com/karolpiczak/ESC-50/master/"
positives = {"siren": "siren", "car_horn": "carHorn", "glass_breaking": "glassBreaking", "door_wood_knock": "knocking",
             "dog": "dogBarking", "crying_baby": "babyCrying"}
negatives = ["clock_alarm", "church_bells", "engine", "train", "rain", "wind", "footsteps", "vacuum_cleaner", "laughing",
             "keyboard_typing", "helicopter", "airplane", "washing_machine", "coughing", "clapping", "door_wood_creaks",
             "can_opening", "rooster", "cat", "chainsaw", "fireworks", "water_drops", "toilet_flush", "clock_tick"]
per_positive, per_negative = 20, 4
rows = list(csv.DictReader(io.StringIO(urllib.request.urlopen(base + "meta/esc50.csv", timeout=60).read().decode())))
manifest_path = os.path.join(out_dir, "manifest-esc50.json")
manifest = json.load(open(manifest_path)) if os.path.exists(manifest_path) else []
have = {m["file"] for m in manifest}
for category in list(positives) + negatives:
    chosen = sorted([r for r in rows if r["category"] == category], key=lambda r: (int(r["fold"]), r["filename"]))
    chosen = chosen[:per_positive if category in positives else per_negative]
    kind = positives.get(category, "negative:" + category)
    for row in chosen:
        name = f"esc50_{kind.replace(':', '_')}__{row['filename']}"
        if name in have:
            continue
        for attempt in range(4):
            try:
                data = urllib.request.urlopen(base + "audio/" + row["filename"], timeout=60).read()
                break
            except Exception as error:
                print("retry", error, file=sys.stderr)
                time.sleep(5)
        else:
            continue
        open(os.path.join(out_dir, name), "wb").write(data)
        manifest.append({"file": name, "kind": kind, "title": "ESC-50 " + row["filename"] + " (" + category + ")",
                         "page": "https://freesound.org/s/" + row["src_file"] + "/", "licence": "CC BY-NC 3.0 (ESC-50)",
                         "author": "freesound.org contributor, via ESC-50", "seconds_kept": 5})
    json.dump(manifest, open(manifest_path, "w"), indent=1)
    print("ok", category, flush=True)
