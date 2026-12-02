"""Adds speech and music negatives from librosa's example data (github.com/librosa/data): LibriSpeech
readings (CC BY 4.0) and CC-licensed music (each file's .txt there names its licence). 48 kHz mono WAV,
at most 60 s. Usage: python3 -I scripts/fetch_librosa.py <tools/native-eval dir>"""
import json, os, subprocess, sys, urllib.request
root = sys.argv[1]
out_dir = os.path.join(root, "media", "audio")
base = "https://raw.githubusercontent.com/librosa/data/main/audio/"
files = {"speech": ["198-209-0000", "3436-172162-0000", "5703-47212-0000"],
         "music": ["147793__setuniman__sweet-waltz-0i-22mi", "442789__lena-orsa__happy-music-pistachio-ice-cream-ragtime",
                   "Hungarian_Dance_number_5_-_Allegro_in_F_sharp_minor_(string_orchestra)", "Karissa_Hobbs_-_Lets_Go_Fishin",
                   "Kevin_MacLeod_-_P_I_Tchaikovsky_Dance_of_the_Sugar_Plum_Fairy", "Kevin_MacLeod_-_Vibe_Ace",
                   "admiralbob77_-_Choice_-_Drum-bass", "sorohanro_-_solo-trumpet-06"]}
manifest = []
for kind, names in files.items():
    for name in names:
        note = urllib.request.urlopen(base + name + ".txt", timeout=60).read().decode().strip()
        data = urllib.request.urlopen(base + name + ".ogg", timeout=60).read()
        tmp = os.path.join(out_dir, ".librosa.ogg")
        open(tmp, "wb").write(data)
        out = f"librosa_negative_{kind}__{name[:40]}.wav"
        subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-i", tmp, "-t", "60", "-ac", "1", "-ar", "48000",
                        os.path.join(out_dir, out)], check=True)
        os.remove(tmp)
        licence = next((line for line in note.splitlines() if "CC" in line or "public domain" in line.lower()), "see source")
        manifest.append({"file": out, "kind": "negative:" + kind, "title": note.splitlines()[0][:120],
                         "page": "https://github.com/librosa/data/blob/main/audio/" + name + ".txt",
                         "licence": licence.strip()[:80], "author": note.splitlines()[0][:80], "seconds_kept": 60})
        print("ok", out, flush=True)
json.dump(manifest, open(os.path.join(out_dir, "manifest-librosa.json"), "w"), indent=1)
