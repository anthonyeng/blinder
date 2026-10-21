# Blinder — an AI that describes the world out loud

> Draft (Phase 0). The final README is written in Phase 8.

Blinder is a voice assistant with eyes for blind and visually impaired people. The iPhone
camera streams live video to our server; the user asks a question out loud ("What's in front
of me?", "What did that sign say?"); the server finds the right recent frames, writes a short,
honest answer and the phone speaks it.

**Blinder is a helper, not a replacement for a white cane or a guide dog.**

Course project — Multimedia Database and Image Processing, Fall 2026/2027.

## Layout

| Folder | What lives there |
|---|---|
| `ios-app/` | Native iPhone app (SwiftUI, Metal 4, Vision, Core ML, LiveKit, Speech, App Intents) |
| `server/` | Python 3.13 backend: FastAPI, ingest (OpenCV frame pick), OCR/object/embedding workers, retrieval, Claude, ElevenLabs |
| `dashboard/` | Next.js dashboard: live stream, timeline, questions, pairing, feedback |
| `models/` | Door detector fine-tuning (Open Images "Door") and model download scripts |
| `tests/` | Test set, evaluation harness and the results report |
| `infra/` | LiveKit, Redpanda, Postgres, OpenTelemetry, Prometheus, Grafana configuration |
| `docs/API.md` | The API contract shared by the app, the server and the dashboard |

## Quick start (draft)

```bash
make env      # creates .env with random secrets and your LAN IP; then add your API keys
make up       # starts everything
open http://localhost:3000
```

## Privacy rules

1. No face recognition, ever. Faces are blurred on the phone before frames leave it, and blurred
   again on the server as a second guard. Detection only, never identity.
2. Frames older than 10 minutes (configurable) are deleted from PostgreSQL, Qdrant and MinIO
   together by one cleanup job.
3. API keys (Anthropic, ElevenLabs) live only on the server in `.env`. The phone never holds one.
