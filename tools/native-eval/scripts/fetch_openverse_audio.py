"""Adds CC-licensed recordings found through the Openverse API (api.openverse.org, no key; mostly freesound.org
previews) for the sound kinds Commons could not supply in time, plus hard negatives (phones, alarm clocks,
microwave beeps, church bells, cafés). The label is the search kind, checked against each title; mixed
recordings are left out by the word filters. 48 kHz mono WAV, at most 30 s.
Usage: python3 -I scripts/fetch_openverse_audio.py <tools/native-eval dir>"""
import json, os, re, subprocess, sys, time, urllib.parse, urllib.request
UA = "native-eval/0.1 (course project media evaluation)"
root = sys.argv[1]
out_dir = os.path.join(root, "media", "audio")
plan = [  # kind, query, how many, words a title must contain (any), words it must not contain
    ("doorbell", "doorbell", 10, ["doorbell", "door bell"], ["notification", "buzz", "pull", "store", "game"]),
    ("smokeAlarm", "smoke alarm", 8, ["smoke", "fire alarm"], ["battery", "breaking", "song", "blu", "score", "hurt", "kitchenfire"]),
    ("smokeAlarm", "smoke detector", 4, ["smoke", "detector"], ["battery", "breaking", "chirp"]),
    ("reversing", "reversing beep", 6, ["revers", "back up", "backup", "back-up"], ["traffic, horns", "fastfood", "highway", "tow"]),
    ("reversing", "back up beeper", 4, ["back", "revers"], ["traffic, horns"]),
    ("bicycleBell", "bicycle bell", 10, ["bicycle", "bike"], []),
    ("carHorn", "car horn", 8, ["horn"], ["train", "ship", "boat", "french horn", "music", "air horn"]),
    ("knocking", "knocking on door", 6, ["knock"], ["music"]),
    ("glassBreaking", "glass breaking", 6, ["glass", "shatter"], ["clink", "pour", "cheers", "toast"]),
    ("siren", "ambulance siren", 6, ["siren", "ambulance"], ["music"]),
    ("babyCrying", "baby crying", 6, ["cry", "crying"], ["laugh", "music"]),
    ("dogBarking", "dog barking", 6, ["bark"], ["music"]),
    ("negative:phone", "phone ringing", 4, ["phone", "ring"], ["door"]),
    ("negative:alarmclock", "alarm clock", 4, ["alarm clock", "alarm-clock", "alarmclock"], ["smoke", "fire"]),
    ("negative:beeps", "microwave beep", 4, ["microwave", "beep"], ["revers", "back up", "smoke"]),
    ("negative:bells", "church bells", 4, ["church", "bell"], ["door", "bicycle", "bike"]),
    ("negative:cafe", "cafe ambience people talking", 4, ["cafe", "café", "restaurant", "talking", "ambience"], ["siren"]),
    ("negative:street", "city street ambience", 4, ["street", "city"], ["siren", "horn", "revers"]),
    ("negative:kitchen", "kitchen dishes", 4, ["kitchen", "dish"], ["glass break", "smash"]),
]
manifest_path = os.path.join(out_dir, "manifest-openverse.json")
manifest = json.load(open(manifest_path)) if os.path.exists(manifest_path) else []
have = {m["page"] for m in manifest}
for kind, query, count, must, never in plan:
    url = "https://api.openverse.org/v1/audio/?" + urllib.parse.urlencode(
        {"q": query, "license_type": "all-cc", "page_size": 20, "source": "freesound"})
    try:
        results = json.loads(urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": UA}), timeout=60).read())["results"]
    except Exception as error:
        print("search failed", query, error, flush=True)
        continue
    taken = 0
    for result in results:
        title = result.get("title") or ""
        lower = title.lower()
        if taken >= count or not any(word in lower for word in must) or any(word in lower for word in never):
            continue
        if result.get("license") == "by-nc-nd" or result["foreign_landing_url"] in have:
            continue
        duration = (result.get("duration") or 0) / 1000
        if duration and duration < 0.5:
            continue
        slug = re.sub(r"[^A-Za-z0-9]+", "_", title)[:40].strip("_")
        name = f"ov_{kind.replace(':', '_')}__{slug}_{result['id'][:6]}.wav"
        tmp = os.path.join(out_dir, ".openverse.mp3")
        try:
            data = urllib.request.urlopen(urllib.request.Request(result["url"], headers={"User-Agent": UA}), timeout=60).read()
        except Exception as error:
            print("download failed", title, error, flush=True)
            continue
        open(tmp, "wb").write(data)
        done = subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-i", tmp, "-t", "30", "-ac", "1", "-ar", "48000",
                               os.path.join(out_dir, name)])
        os.remove(tmp)
        if done.returncode != 0:
            continue
        licence = (result.get("license") or "").upper().replace("CC0", "CC0") + " " + (result.get("license_version") or "")
        manifest.append({"file": name, "kind": kind, "title": title, "page": result["foreign_landing_url"],
                         "licence": "CC " + licence.strip() if result.get("license") != "cc0" else "CC0 1.0",
                         "author": (result.get("creator") or "")[:80], "seconds_kept": 30})
        have.add(result["foreign_landing_url"])
        taken += 1
        print("ok", kind, "|", title, "|", result.get("license"), flush=True)
        time.sleep(0.5)
    json.dump(manifest, open(manifest_path, "w"), indent=1, ensure_ascii=False)
    time.sleep(10)
