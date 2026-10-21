# Blinder test set

The course asks for 50+ recorded walks/questions with known answers in English,
French and Arabic, including questions about things the camera never saw. This folder
holds them, and `tests/eval` replays them through the real pipeline.

## Two kinds of walks

| Folder | What it is | Status |
|---|---|---|
| `walks/<id>/` | **Recorded walks**: filmed with the app's *Test mode* recorder (HEVC `.mov` + `walk.json` with frame times), then labelled by a team member. | Recorded by the team (see below). Videos are not committed (privacy, size). |
| `synthetic/` | **Proxy walks** built by `synthetic/build.py` from real Open Images photos (doors, cars, chairs, stairs ...) plus rendered signs in EN/FR/AR. | Built automatically, used until the recorded walks exist. Clearly labelled as proxy in the report. |

Both use the same format, so the harness and the report treat them the same way.

## Format

```
walks/hallway-01/
  walk.json          frame list: [{"t": 0.0, "file": "frames/000000.jpg"}, ...]  (t = seconds from start)
  frames/            JPEG frames (extracted from video.mov by tests/eval/extract.py; gitignored)
  video.mov          the recording (gitignored)
  questions.yaml     what was asked, when, and the right answer
```

`questions.yaml`:

```yaml
walk: hallway-01
questions:
  - id: q1
    at: 42.5                     # asked 42.5 s after the walk started
    language: en
    question: "What did that sign say?"
    expect:
      kind: read                 # describe | read | find | unseen
      answer_any: [["exit"], ["sortie"]]   # correct if ALL words of ANY group appear (accent/case-insensitive)
      frames: [30.0, 41.0]       # seconds where the right frame was visible (for recall@3)
  - id: q2
    at: 60
    language: fr
    question: "Est-ce que j'ai passé une pharmacie ?"
    expect:
      kind: unseen               # never seen: the only right answer is "I'm not sure"
```

## Recording a walk (team)

1. In the app, open Settings and turn on **Test mode**. Walk a route (hallway, street,
   shop entrance) for 1–3 minutes. Faces are blurred before recording, like the stream.
2. Share the recording from the Files app to the Mac and put it in `walks/<id>/`
   (`video.mov` + `walk.json`).
3. Watch the video and write `questions.yaml`: 4–6 questions per walk, mixing languages,
   intents and at least one thing that never appeared.
4. Only record people who agreed to take part (see the consent note in the README).
   Do not commit videos.

`make eval` replays every walk; `make report` writes `tests/report/results.md`.
