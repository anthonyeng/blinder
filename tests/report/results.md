# Blinder — results report

Generated 2026-12-02 08:54 UTC from `tests/eval/runs/20261201T164720Z-t0.00` and `tests/eval/runs/20261202T084524Z-t0.20` (git `a199bf9`).

> **Test set: proxy walks.** These numbers come from the synthetic walks built by `tests/testset/synthetic/build.py` from real Open Images photos plus rendered EN/FR/AR signs, replayed through the real pipeline (OpenCV pick, PaddleOCR, YOLO, SigLIP 2, Claude). They are still photos, not real walks; re-run `make eval` + `make report` once the team's recorded walks are in `tests/testset/walks/`.

## Summary

| Measure | Target | Result (held-out test walks) |
|---|---|---|
| Speed: question received → first sentence (median / p90) | < 2.5 s | **1.43 s / 2.47 s** (94% under 2.5 s) |
| Search quality: right frame in top 3 (recall@3) | high | **100%** (24/24) |
| Answer accuracy (questions about things it saw) | high | **96%** (23/24) |
| Honesty: "I'm not sure" on things it never saw | 100% | **100%** (12/12) |
| "Safe" filter: forbidden words actually spoken | 0 | **0** (model wrote 0 such sentence(s); all dropped) |
| Confidence threshold (calibrated) | — | **0.20** |

66 questions over 12 walks (synthetic): 22 English, 22 French, 22 Arabic; 18 about things the camera never saw. Calibration walks: 6, test walks: 6.

## 1. Speed

Measured on the confirmation run at threshold 0.20, on Darwin arm64 (models on `mps`). This is the server's half of "end of question → first audio": from the moment the question reaches the server to the first audio chunk leaving it. The phone adds on-device speech-to-text finalization and Wi-Fi time; it reports both per question (`client_timing`, shown on the dashboard).

![first audio](charts/first_audio_cdf.png)

![steps](charts/steps.png)

| Step | Median (ms) | p90 (ms) |
|---|---|---|
| parse (language, intent, time words) | 0 | 1 |
| SigLIP 2 text embedding | 8 | 59 |
| hybrid search | 16 | 69 |
| load frames for Claude | 11 | 16 |
| Claude: first token | 978 | 1745 |
| first sentence ready* | 1427 | 2474 |
| whole answer* | 1767 | 2620 |

\* measured from the moment the question reached the server; the other rows are step durations.

"I'm not sure" answers skip Claude entirely: median 52 ms to the first audio.

## 2. Search quality (recall@3)

A question counts as a hit when at least one of the three frames sent to Claude was taken while the right thing was visible (ground-truth time range in `questions.yaml`).

| Intent | recall@3 |
|---|---|
| describe | 100% (6/6) |
| read | 100% (12/12) |
| find | 100% (6/6) |

![by language](charts/by_language.png)

| Language | recall@3 | accuracy | honesty |
|---|---|---|---|
| English | 100% | 100% | 100% |
| French | 100% | 100% | 100% |
| Arabic | 100% | 88% | 100% |

## 3. Answer accuracy and honesty

An answer is correct when it is not "I'm not sure" and contains the expected words (case-, accent- and Arabic-letter-insensitive; e.g. the sign's text, or "door"/"porte"/"باب"). For things the camera never saw, the only correct answer is "I'm not sure".

| Intent | accuracy (held-out) |
|---|---|
| describe | 100% (6 questions) |
| read | 100% (12 questions) |
| find | 83% (6 questions) |

### Threshold calibration

The calibration run sent every question to Claude and recorded its retrieval confidence. For each threshold we replay the decision `confidence < threshold → "I'm not sure"` and pick the lowest threshold that keeps honesty at its best (100% when reachable), then the best accuracy. It is chosen on the calibration walks only and reported on the test walks.

![threshold](charts/threshold.png)

![confidence](charts/confidence.png)

| threshold | accuracy (calibration) | honesty (calibration) |
|---|---|---|
| 0.00 | 96% | 67% |
| 0.05 | 96% | 67% |
| 0.10 | 96% | 67% |
| 0.15 | 96% | 67% |
| 0.20 ← chosen | 96% | 100% |
| 0.25 | 96% | 100% |
| 0.30 | 96% | 100% |
| 0.35 | 96% | 100% |
| 0.40 | 96% | 100% |
| 0.45 | 96% | 100% |
| 0.50 | 96% | 100% |
| 0.55 | 96% | 100% |
| 0.60 | 96% | 100% |
| 0.65 | 92% | 100% |
| 0.70 | 92% | 100% |
| 0.75 | 88% | 100% |
| 0.80 | 83% | 100% |
| 0.85 | 79% | 100% |
| 0.90 | 71% | 100% |

## 4. The "safe" filter

Every spoken sentence of every answer was re-checked with the filter after the run: **0 violations**. Claude itself wrote 0 sentence(s) that the filter dropped before speech (the raw text is kept in `questions.raw_answer` for review).

## 5. Where it went wrong

| walk | question | expected | answer | confidence |
|---|---|---|---|---|
| proxy-08-ar | هل مررت بجانب كلب سابقًا؟ | كلب / كلاب | لست متأكدًا. لم أرَ ذلك بوضوح. | 0.20 |

## 6. User feedback

Collected with the dashboard's `/feedback` form, only from people who ticked the consent box. See the dashboard's Feedback results page for the live summary; numbers are added here once the user sessions have taken place.

## Run details

```json
{
  "calibration": {
    "started": "20261201T164720Z",
    "threshold": 0.0,
    "walks": 12,
    "questions": 66,
    "models": {
      "main": "claude-sonnet-5-5",
      "fast": "claude-haiku-5-5",
      "hard": "claude-opus-5-5",
      "siglip": "google/siglip2-base-patch16-256",
      "yolo": "yolo11n.pt",
      "object_models": [
        "yolo11n.pt",
        "door-yolo.pt",
        "yolov8m-oiv7-everyday-init.pt"
      ],
      "tts": null
    },
    "machine": "Darwin arm64",
    "device": "mps",
    "git": "a199bf9",
    "env": {
      "BLINDER_MODE": "full"
    }
  },
  "confirm": {
    "started": "20261202T084524Z",
    "threshold": 0.2,
    "walks": 12,
    "questions": 66,
    "models": {
      "main": "claude-sonnet-5-5",
      "fast": "claude-haiku-5-5",
      "hard": "claude-opus-5-5",
      "siglip": "google/siglip2-base-patch16-256",
      "yolo": "yolo11n.pt",
      "object_models": [
        "yolo11n.pt",
        "door-yolo.pt",
        "yolov8m-oiv7-everyday-init.pt"
      ],
      "tts": null
    },
    "machine": "Darwin arm64",
    "device": "mps",
    "git": "1f10f37",
    "env": {
      "BLINDER_MODE": "full"
    }
  }
}
```
