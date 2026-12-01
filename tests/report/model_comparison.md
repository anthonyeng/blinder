# Which Claude model answers first: Sonnet 5.5 vs Opus 5.5

Measured 2026-12-01 on the same 66 questions (12 synthetic walks, EN/FR/AR), same code, same threshold (0.20),
same search; only the model that writes the answer changed (`CLAUDE_MODEL_MAIN`). Scored by
`tests/report/make_report.py` on the 6 held-out test walks, exactly like `results.md`.

| | Sonnet 5.5 (main) | Opus 5.5 as main |
|---|---:|---:|
| Questions answered correctly (all 66) | 64 / 66 | 64 / 66 |
| Answer accuracy, test walks (things it saw) | 96% (23/24) | 96% (23/24) |
| Honesty, test walks ("I'm not sure" on things it never saw) | 100% (12/12) | 100% (12/12) |
| Right frame in top 3 (recall@3) | 100% | 100% |
| Question → first sentence, median / p90 | **1.12 s / 1.77 s** | 2.33 s / 3.23 s |
| Answers starting within the 2.5 s target | **96%** | 64% |
| Claude's first token, median / p90 (all calls) | 0.75 s / 1.36 s | 1.79 s / 2.57 s |

Both models miss the same two questions: a French "what's in front of me?" whose expected word is "porte" while both
describe a telephone booth, and an Arabic "did I pass a dog?" where the face blur hid the dog.

**Decision:** Sonnet 5.5 writes the first answer: same accuracy and honesty here, twice as fast, inside the speed
target. Opus 5.5 takes over when the same question is asked again within a minute (the first answer did not help),
and Haiku 5.5 handles time words and unknown object words.

Runs (local, gitignored): `tests/eval/runs/20261201T165709Z-t0.20` (Sonnet) and
`tests/eval/runs/20261201T172213Z-t0.20-opus` (Opus); both use calibration run `20261201T164720Z-t0.00`.
