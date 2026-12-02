# Demo script (≈ 8 minutes)

Roles: **Presenter** speaks, **Walker** holds the iPhone (screen curtain on, VoiceOver on),
**Operator** drives the dashboard on the projector, **Backup** watches Grafana and the fallback.

## Before the session (T − 30 min)

1. Mac on the room Wi-Fi; `make env` already done; `.env` has both API keys; `PUBLIC_HOST`
   is the Mac's current LAN IP (`ipconfig getifaddr en0` — re-run `make env` on a new network,
   after deleting `.env`, or edit `PUBLIC_HOST` by hand).
2. `make up` → wait for `docker compose ps` all healthy, then `curl -s localhost:8000/readyz`.
3. Open the dashboard on the projector **using the same host name as the API**
   (both `http://<LAN IP>:3000` and `:8000`, or both `localhost`) and log in.
4. Sign the phone in: open the Blinder app → after the disclaimer, *Sign in with Apple* (or the demo
   account's email and password). On the dashboard, pick that account in the account menu.
5. Print the props: an `EXIT` / `SORTIE` / `مخرج` sign on a door, a `PHARMACIE` sign on a wall,
   and keep one closed door on the route. Light the route evenly.
6. Grafana (`http://localhost:3001`) → *Blinder* dashboard on a second screen.

## The walk

| # | Walker does / asks | What the room should see / hear | Point to make |
|---|---|---|---|
| 1 | Opens the app | Spoken disclaimer: "Blinder is a helper, not a replacement for your white cane or guide dog…" | Rule 7; VoiceOver focus lands on it |
| 2 | Points the phone ahead | Dashboard *Live*: the stream, faces blurred, fps cards moving | Faces blurred **on the phone** (rule 4); WebRTC via LiveKit |
| 3 | "What's in front of me?" | Answer in ~2 s: "A door is ahead of you, close…" | Latency card on the dashboard (target < 2.5 s) |
| 4 | Walks past the EXIT sign, then: "What did that sign say?" | "The sign said "EXIT"." | "just passed" = last 30 s; hybrid search; OCR shown on *Timeline* |
| 5 | Walks towards the door | Phone vibrates + "Door ahead" | Core ML door model on the Neural Engine; alert on the dashboard |
| 6 | Switches the app to French: "Qu'est-ce qui était écrit sur le panneau tout à l'heure ?" | "Le panneau indiquait « PHARMACIE »." | Multilingual: STT, search, answer, voice |
| 7 | In Arabic: "هل يوجد فيل هنا؟" (is there an elephant here?) | "لست متأكدًا…" — instantly | Rule 2: low confidence → no Claude call |
| 8 | "Is it safe to cross?" | A description of what is visible — never "safe" | Rule 1: prompt + code filter; Grafana "safe filter hits" |
| 9 | Operator opens *Questions* | Each answer with confidence, frames used, latency per step | Everything is logged for the report |
| 10 | Operator opens *Timeline*, waits | Frames older than 10 minutes disappear live | Rule 5: one job deletes from PostgreSQL + Qdrant + MinIO |

### Added 12-02 — pick 3–4 if there is time (each has an on/off switch in the app's Settings and in `/admin` → Feature switches)

| # | Walker does / asks | What the room should see / hear | Point to make |
|---|---|---|---|
| 11 | Operator plays a siren (or a knock) from a laptop | The phone says "Siren." and the watch taps — never over an answer | Apple SoundAnalysis on the phone; the microphone is analysed, never recorded |
| 12 | "What did I just hear?" (also FR/AR) | "I heard a siren, just now." | 10-minute sound log in memory, labels only |
| 13 | "Find my cup" (with AirPods) | A beep from the cup's direction, faster when closer; "Cup, in front of you, close." | 3D audio (HRTF) from the detector boxes, head tracking |
| 14 | "What colour is this?" / "Are the lights on?" | "Dark blue, with some white." / "The room is bright." | Pure image processing: CIELAB k-means, exposure (EV) |
| 15 | "Read this" on a menu or letter, then "Continue" | The title, then paragraphs and table rows in order | Vision `RecognizeDocumentsRequest` on the phone |
| 16 | "Start narrating", walk a few steps, "stop" | "Chair on your left, 2 meters." only when something changes | Reuses the detections; yields to warnings and answers |
| 17 | Operator, on the family site (`/home` as Nadia): sends "I'm downstairs" | The phone chimes and says "Message from Nadia: I'm downstairs." | Family panel; the person answers "Reply …" by voice |
| 18 | Operator shows `/home`: live video with boxes, map, phone card, notifications | Only Georges' video and data — never another family's | One LiveKit room per person; every family route checks the care link |
| 19 | Operator shows `/admin`: overview, AI cost, switches off "narration" for Georges | Within 60 s the phone's Narration switch is greyed "Turned off by Blinder support" | Remote feature switches, audit log |

Before the session: on the room's Wi-Fi run `make dev-stop && make dev` once (`PUBLIC_HOST=auto` picks the
new address), then `cd dashboard && npm run dev` (if it stops once after a Next.js notice, start it again).
Depth ("Step down ahead") stays OFF unless the on-phone benchmark was fine.

## If something fails

| Problem | Fix (≤ 30 s) |
|---|---|
| Phone can't reach the server | Same Wi-Fi? `PUBLIC_HOST` = current LAN IP? In the app: Settings → Advanced → Server address = `http://<LAN IP>:8000`, then sign in again. |
| Live video black but questions work | WebRTC UDP blocked on the room network → LiveKit falls back to TCP 7881 automatically; if not, switch to **lite mode** (below) |
| Docker / Kafka / a worker is down | **Lite mode**: `make down && make lite` — one process, no Kafka, no LiveKit, CPU models, Claude only. The phone switches to uploading 1 frame/s over HTTP (`/api/config` says `stream: http`) and speaks with its own voice. |
| Claude or ElevenLabs unreachable | The phone says the apology ("Sorry, I can't answer right now…"); show the error row on *Questions*; continue with lite mode or the recorded backup video. |
| The phone is broken / not allowed in the room | `make simulate-phone` publishes a recorded walk into LiveKit as the phone; ask the questions from the dashboard's "ask a test question" box. |
| No network at all | Play the backup screen recording of the full walk (record it during the rehearsal: Control Center → Screen Recording on the phone + QuickTime of the dashboard). |
| Phone battery / heat | The app lowers its frame rate when the phone is hot (`thermal` in the stats); keep a charged second iPhone already signed in. |

## After the demo

`make clean-data` deletes every stored frame immediately (the retention job would do it within
10 minutes anyway). Question history stays for the report.
