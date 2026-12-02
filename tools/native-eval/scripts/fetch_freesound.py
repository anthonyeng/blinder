"""Downloads the freesound.org previews listed in freesound-list.tsv (found through the Openverse API; CC0 / CC BY /
CC BY-NC as listed) as 48 kHz mono WAV, at most 30 s. Usage: python3 -I scripts/fetch_freesound.py <tools/native-eval dir>"""
import json, os, subprocess, sys, time, urllib.request
UA = "native-eval/0.1 (course project media evaluation)"
root = sys.argv[1]
out_dir = os.path.join(root, "media", "audio")
manifest = []
for line in open(os.path.join(root, "freesound-list.tsv"), encoding="utf-8"):
    if not line.strip() or line.startswith("#"):
        continue
    kind, preview, licence, title = line.rstrip("\n").split("\t")
    sound_id, user = preview.split("_")
    url = f"https://cdn.freesound.org/previews/{int(sound_id) // 1000}/{preview}-hq.mp3"
    name = f"fs_{kind}__{sound_id}.wav"
    tmp = os.path.join(out_dir, ".freesound.mp3")
    try:
        open(tmp, "wb").write(urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": UA}), timeout=60).read())
    except Exception as error:
        print("failed", title, error, flush=True)
        continue
    done = subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-i", tmp, "-t", "30", "-ac", "1", "-ar", "48000", os.path.join(out_dir, name)])
    os.remove(tmp)
    if done.returncode == 0:
        manifest.append({"file": name, "kind": kind, "title": title, "page": f"https://freesound.org/s/{sound_id}/",
                         "licence": licence, "author": f"freesound.org user {user}", "seconds_kept": 30})
        print("ok", kind, title, flush=True)
    time.sleep(0.5)
json.dump(manifest, open(os.path.join(out_dir, "manifest-freesound.json"), "w"), indent=1, ensure_ascii=False)
