"""Writes MEDIA.md: every test file with its source, author and licence (from the manifests in media/).
Usage: python3 -I scripts/media_list.py <tools/native-eval dir>"""
import glob, json, os, sys
root = sys.argv[1]
lines = ["# Test media: sources and licences", "",
         "The media files are not in git (only their manifests, with the labels, are): `scripts/fetch_*.py` download the audio again; the images are listed",
         "here with their Wikimedia Commons pages. Labels (what each file shows) are in the manifests next to them.", ""]
audio = []
for path in sorted(glob.glob(os.path.join(root, "media", "audio", "manifest*.json"))):
    audio += json.load(open(path))
lines += [f"## Audio ({len(audio)} clips)", "", "| file | kind | source | author | licence |", "|---|---|---|---|---|"]
for item in audio:
    lines.append(f"| {item['file']} | {item['kind']} | {item.get('page') or ''} | {(item.get('author') or '').replace('|', '/')} | {item.get('licence', '')} |")
images = []
for path in sorted(glob.glob(os.path.join(root, "media", "images", "manifest*.json"))):
    images += json.load(open(path))
lines += ["", f"## Images ({len(images)} photos)", "", "| file | feature | source | author | licence |", "|---|---|---|---|---|"]
for item in images:
    lines.append(f"| {item['file']} | {item['feature']} | {item.get('source', '')} | {(item.get('author') or '').replace('|', '/')[:80]} | {item.get('licence', '')} |")
open(os.path.join(root, "MEDIA.md"), "w").write("\n".join(lines) + "\n")
print(len(audio), "audio,", len(images), "images")
