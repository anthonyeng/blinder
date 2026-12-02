"""Downloads the Commons audio clips in audio-list.tsv, keeps the first N seconds as 48 kHz mono WAV
(the iPhone microphone's rate) and writes media/audio/manifest.json with each file's licence and author.
Usage: python3 -I scripts/fetch_audio.py <tools/native-eval dir>"""
import json, os, re, subprocess, sys, time, urllib.parse, urllib.request
UA = "native-eval/0.1 (course project media evaluation)"
root = sys.argv[1]
out_dir = os.path.join(root, "media", "audio")
os.makedirs(out_dir, exist_ok=True)
manifest_path = os.path.join(out_dir, "manifest.json")
manifest = json.load(open(manifest_path)) if os.path.exists(manifest_path) else []
done = {m["title"] for m in manifest}

def get(url, binary=False):
    for attempt in range(3):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": UA})
            with urllib.request.urlopen(req, timeout=60) as r:
                data = r.read()
                return data if binary else json.loads(data)
        except Exception as error:  # rate limits: back off
            print("  retry", attempt, error, file=sys.stderr)
            time.sleep(40 * (attempt + 1))
    return None

for line in open(os.path.join(root, "audio-list.tsv"), encoding="utf-8"):
    if not line.strip() or line.startswith("#"):
        continue
    kind, title, seconds = line.rstrip("\n").split("\t")
    if title in done:
        continue
    info = get("https://commons.wikimedia.org/w/api.php?" + urllib.parse.urlencode({
        "action": "query", "titles": "File:" + title, "prop": "imageinfo",
        "iiprop": "url|extmetadata|size", "format": "json"}))
    pages = (info or {}).get("query", {}).get("pages", {})
    page = next(iter(pages.values()), {})
    ii = (page.get("imageinfo") or [{}])[0]
    if not ii.get("url"):
        print("MISSING", title)
        continue
    if ii.get("size", 0) > 40_000_000:
        print("TOO BIG", title, ii.get("size"))
        continue
    meta = ii.get("extmetadata", {})
    licence = meta.get("LicenseShortName", {}).get("value", "")
    author = re.sub("<[^>]+>", "", meta.get("Artist", {}).get("value", "")).strip()[:100]
    data = get(ii["url"], binary=True)
    if not data:
        print("FAILED", title)
        continue
    slug = re.sub(r"[^A-Za-z0-9]+", "_", os.path.splitext(title)[0]).strip("_")[:60]
    name = f"{kind.replace(':', '_')}__{slug}.wav"
    tmp = os.path.join(out_dir, ".download" + os.path.splitext(title)[1])
    open(tmp, "wb").write(data)
    result = subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-i", tmp, "-t", seconds, "-ac", "1", "-ar", "48000",
                             os.path.join(out_dir, name)])
    os.remove(tmp)
    if result.returncode != 0:
        print("CONVERT FAILED", title)
        continue
    manifest.append({"file": name, "kind": kind, "title": title, "page": ii.get("descriptionurl"),
                     "licence": licence, "author": author, "seconds_kept": int(seconds)})
    json.dump(manifest, open(manifest_path, "w"), indent=1, ensure_ascii=False)
    print("ok", kind, title, licence, flush=True)
    time.sleep(6)
