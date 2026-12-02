/**
 * A small stand-in for the Blinder API (docs/API.md), used by the Playwright tests
 * and for previewing the dashboard without the real server.
 *
 *   npx tsx e2e/mock-api.ts            # port 8787 (MOCK_PORT), password "blinder-test"
 *   MOCK_LIVE=1 npx tsx e2e/mock-api.ts  # also emits frames/alerts/questions every few seconds
 *
 * Two accounts (e2e/fixtures.ts): Maya (email + Apple, her phone is streaming) and Karim
 * (Apple, email hidden). Frames, questions and alerts carry their account's user_id.
 * One family member (the `blinder_family=mock-family-session` cookie) looks after Maya: the family
 * routes /api/family/me, /alerts and /people/<id>/live-token answer for her only (404 otherwise).
 *
 * Test-only control routes (no auth):
 *   POST /__test/reset {live?, lite?, cloud?, scenes?, familySeenMs?}  restore the seed data (lite: config says stream
 *                                         "http"; cloud: mode "cloud", stream "livekit+http", tokens with
 *                                         "hls": false for an unreachable LiveKit; scenes: false = no
 *                                         fake Claude scene after "watch")
 *   POST /__test/emit  <ws message>       push one message to every dashboard socket
 *   GET  /__test/state                     counters the tests assert on
 *
 * Optional real LiveKit: set MOCK_LIVEKIT_URL (e.g. ws://localhost:7880) plus
 * MOCK_LIVEKIT_KEY / MOCK_LIVEKIT_SECRET (livekit-server --dev uses devkey / secret)
 * and /api/livekit/token mints a real subscribe-only token.
 */
import { createHmac, randomUUID } from "node:crypto";
import { createServer, type IncomingMessage, type ServerResponse } from "node:http";
import { WebSocketServer, type WebSocket } from "ws";
import { KARIM, MAYA } from "./fixtures";
import { handleAdmin, resetAdmin } from "./mock-admin";
import { familyPanelRoute } from "./mock-family-panel";

const PORT = Number(process.env.MOCK_PORT ?? 8787);
const PASSWORD = process.env.MOCK_PASSWORD ?? "blinder-test";
const SESSION = "mock-admin-session";
const RETENTION_S = 600;

type Json = Record<string, unknown>;
type Box = [number, number, number, number];

interface Frame {
  id: string;
  user_id: string | null;
  session_id: string;
  captured_at: string;
  expires_at: string;
  image_url: string;
  ocr_text: string;
  ocr_confidence: number | null;
  ocr_lines: { text: string; confidence: number; box: Box }[];
  objects: { label: string; confidence: number; box: Box }[];
  sharpness: number;
  brightness: number;
  novelty: number;
  enhanced: boolean;
  faces_blurred: number;
  ready: boolean;
}

// ------------------------------------------------------------------ seed data

const SCENES = [
  {
    scene: "street",
    text: "PHARMACIE\nOuvert 8h – 20h",
    lines: ["PHARMACIE", "Ouvert 8h – 20h"],
    objects: ["door", "person"],
  },
  { scene: "corridor", text: "Room 204", lines: ["Room 204"], objects: ["door"] },
  { scene: "street", text: "صيدلية", lines: ["صيدلية"], objects: ["car", "person"] },
  { scene: "street", text: "", lines: [], objects: ["bench", "traffic light", "car"] },
  { scene: "shop", text: "SORTIE", lines: ["SORTIE"], objects: ["door", "chair"] },
  {
    scene: "street",
    text: "Bus 12 · Hamra",
    lines: ["Bus 12 · Hamra"],
    objects: ["bus", "person", "person"],
  },
  { scene: "corridor", text: "", lines: [], objects: ["chair", "dining table"] },
  { scene: "shop", text: "Café — open", lines: ["Café — open"], objects: ["cup", "person"] },
  { scene: "corridor", text: "EXIT", lines: ["EXIT"], objects: ["door"] },
  { scene: "street", text: "شارع الحمرا", lines: ["شارع الحمرا"], objects: ["car", "traffic light"] },
];

function iso(msAgo: number): string {
  return new Date(Date.now() - msAgo).toISOString();
}

function makeFrame(ageMs: number, i: number, ready = true, userId: string = MAYA.id): Frame {
  const s = SCENES[i % SCENES.length];
  const id = randomUUID();
  const captured = Date.now() - ageMs;
  const boxFor = (k: number): Box => {
    const x = 0.08 + ((k * 0.27) % 0.6);
    return [x, 0.18 + (k % 2) * 0.1, Math.min(0.96, x + 0.28), 0.92];
  };
  return {
    id,
    user_id: userId,
    session_id: userId === MAYA.id ? "s-demo-1" : "s-demo-2",
    captured_at: new Date(captured).toISOString(),
    expires_at: new Date(captured + RETENTION_S * 1000).toISOString(),
    image_url: `/api/frames/${id}/image`,
    ocr_text: s.text,
    ocr_confidence: s.lines.length ? 0.86 + (i % 3) * 0.04 : null,
    ocr_lines: s.lines.map((t, k) => ({
      text: t,
      confidence: 0.9 - k * 0.05,
      box: [0.22, 0.12 + k * 0.1, 0.78, 0.2 + k * 0.1] as Box,
    })),
    objects: s.objects.map((label, k) => ({ label, confidence: 0.93 - k * 0.11, box: boxFor(k + i) })),
    sharpness: 140 + ((i * 37) % 160),
    brightness: 0.32 + ((i * 7) % 40) / 100,
    novelty: 0.15 + ((i * 13) % 70) / 100,
    enhanced: i % 4 === 3,
    faces_blurred: s.objects.filter((o) => o === "person").length,
    ready,
  };
}

interface Question {
  id: string;
  user_id: string | null;
  asked_at: string;
  language: "en" | "fr" | "ar";
  question: string;
  answer: string;
  intent: "describe" | "read" | "find";
  frame_ids: string[];
  frames: { id: string; captured_at: string; image_url: string }[];
  confidence: number;
  said_not_sure: boolean;
  model_used: string | null;
  latency_ms: Record<string, number>;
  client_timing: Record<string, number> | null;
  safety_hits: number;
  error: string | null;
}

const NOT_SURE = {
  en: "I'm not sure. I didn't see that clearly.",
  fr: "Je ne suis pas certain. Je ne l'ai pas vu clairement.",
  ar: "لست متأكدًا. لم أرَ ذلك بوضوح.",
} as const;

function makeQuestions(frames: Frame[]): Question[] {
  const ref = (f: Frame) => ({ id: f.id, captured_at: f.captured_at, image_url: f.image_url });
  const answered = (
    agoMs: number,
    language: Question["language"],
    question: string,
    answer: string,
    intent: Question["intent"],
    used: Frame[],
    confidence: number,
    lat: [number, number, number, number, number, number],
    extra: Partial<Question> = {},
  ): Question => ({
    id: randomUUID(),
    user_id: MAYA.id,
    asked_at: iso(agoMs),
    language,
    question,
    answer,
    intent,
    frame_ids: used.map((f) => f.id),
    frames: used.map(ref),
    confidence,
    said_not_sure: false,
    model_used: "claude-sonnet-5-5",
    // Same meaning as the server (blinder/ask/pipeline.py): parse/embed/search/images,
    // llm_first_token and tts_first_audio are durations; first_sentence, first_audio and
    // total are offsets from the start of the request.
    latency_ms: {
      parse: lat[0],
      embed: lat[1],
      search: lat[2],
      images: 30,
      llm_first_token: lat[3],
      llm_total: lat[3] + 420,
      first_sentence: lat[4] - 240,
      tts_first_audio: 240,
      first_audio: lat[4],
      total: lat[5],
    },
    client_timing: { speech_end_to_first_audio_ms: lat[4] + 310 },
    safety_hits: 0,
    error: null,
    ...extra,
  });
  const notSure = (
    agoMs: number,
    language: Question["language"],
    question: string,
    confidence: number,
    userId: string = MAYA.id,
  ): Question => ({
    id: randomUUID(),
    user_id: userId,
    asked_at: iso(agoMs),
    language,
    question,
    answer: NOT_SURE[language],
    intent: "find",
    frame_ids: [],
    frames: [],
    confidence,
    said_not_sure: true,
    model_used: null,
    latency_ms: { parse: 3, embed: 38, search: 21, first_audio: 95, total: 140 },
    client_timing: { speech_end_to_first_audio_ms: 420 },
    safety_hits: 0,
    error: null,
  });
  return [
    answered(
      20_000,
      "en",
      "What did that sign say?",
      "The sign on the left says “Pharmacie, open 8 to 20”.",
      "read",
      [frames[0], frames[3]],
      0.82,
      [3, 41, 18, 820, 1240, 1900],
    ),
    notSure(70_000, "en", "Did I pass a bakery?", 0.18),
    answered(
      140_000,
      "fr",
      "Qu'est-ce qu'il y a devant moi ?",
      "Une porte fermée est devant vous, à environ deux mètres.",
      "describe",
      [frames[8]],
      0.74,
      [2, 44, 16, 760, 1180, 1710],
      { user_id: KARIM.id },
    ),
    answered(
      260_000,
      "ar",
      "ماذا تقول اللافتة؟",
      "اللافتة تقول «صيدلية».",
      "read",
      [frames[2]],
      0.69,
      [3, 52, 19, 910, 1420, 2050],
      { user_id: KARIM.id },
    ),
    notSure(330_000, "fr", "Y avait-il un distributeur de billets ?", 0.22, KARIM.id),
    answered(
      420_000,
      "en",
      "Is there a door ahead?",
      "Yes, a door is ahead of you, slightly to the right and close.",
      "find",
      [frames[4]],
      0.77,
      [2, 39, 15, 1980, 2710, 3300],
      { safety_hits: 1 },
    ),
    answered(
      510_000,
      "en",
      "What was written on the door I just passed?",
      "The door says “Room 204”.",
      "read",
      [frames[6], { ...frames[1], id: randomUUID() }],
      0.71,
      [3, 40, 17, 790, 1260, 1840],
    ),
  ];
}

interface AccountRow {
  id: string;
  email: string | null;
  name: string | null;
  sign_in: ("apple" | "password")[];
  plan: string;
  created_at: string;
  last_login_at: string | null;
  last_seen_at: string | null;
  devices: number;
  disabled: boolean;
}

interface State {
  frames: Frame[];
  questions: Question[];
  alerts: Json[];
  accounts: AccountRow[];
  passwordResets: number;
  /** Every {"type":"watch"} a dashboard sent, in order. */
  watches: (string | null)[];
  /** The account (room) of every POST /api/livekit/token, in order. */
  tokenRooms: (string | null)[];
  /** The person of every family POST /api/family/people/<id>/live-token, in order. */
  familyTokens: string[];
  /** Every request for an LL-HLS file (team or family): none may come in cloud mode. */
  hlsRequests: string[];
  feedback: Json[];
  feedbackPosts: number;
  lastCleanup: { at: string; deleted: number } | null;
}

function seed(): State {
  // Every third frame (i % 3 === 2) is Karim's: 10 frames for Maya, 4 for Karim.
  const frames = Array.from({ length: 14 }, (_, i) =>
    makeFrame(8_000 + i * 36_000, i, true, i % 3 === 2 ? KARIM.id : MAYA.id),
  );
  return {
    frames,
    questions: makeQuestions(frames),
    alerts: [
      {
        id: randomUUID(),
        user_id: MAYA.id,
        kind: "door",
        confidence: 0.86,
        box: [0.38, 0.1, 0.64, 0.95],
        at: iso(25_000),
      },
      {
        id: randomUUID(),
        user_id: KARIM.id,
        kind: "door",
        confidence: 0.79,
        box: [0.4, 0.12, 0.6, 0.9],
        at: iso(190_000),
      },
    ],
    accounts: [
      {
        ...MAYA,
        sign_in: ["apple", "password"],
        plan: "free",
        created_at: iso(3 * 86_400_000),
        last_login_at: iso(3_600_000),
        last_seen_at: iso(6_000),
        devices: 1,
        disabled: false,
      },
      {
        ...KARIM,
        sign_in: ["apple"],
        plan: "free",
        created_at: iso(86_400_000),
        last_login_at: iso(7_200_000),
        last_seen_at: iso(5_400_000),
        devices: 1,
        disabled: false,
      },
    ],
    passwordResets: 0,
    watches: [],
    tokenRooms: [],
    familyTokens: [],
    hlsRequests: [],
    feedback: [
      {
        id: randomUUID(),
        submitted_at: iso(86_400_000),
        consent: true,
        language: "en",
        alias: "P01",
        ratings: { usefulness: 4, speed: 3, clarity: 5, trust: 4 },
        would_use_again: true,
        comments: "Reading signs was the most useful part. Answers sometimes took a moment.",
      },
      {
        id: randomUUID(),
        submitted_at: iso(70_000_000),
        consent: true,
        language: "fr",
        alias: "P02",
        ratings: { usefulness: 5, speed: 4, clarity: 4, trust: 5 },
        would_use_again: true,
        comments: "Très utile pour les portes et les panneaux.",
      },
      {
        id: randomUUID(),
        submitted_at: iso(50_000_000),
        consent: true,
        language: "ar",
        alias: "P03",
        ratings: { usefulness: 4, speed: 4, clarity: 3, trust: 4 },
        would_use_again: false,
        comments: "الصوت كان واضحًا لكن أريد إجابات أقصر.",
      },
    ],
    feedbackPosts: 0,
    lastCleanup: { at: iso(12_000), deleted: 3 },
  };
}

let state = seed();

// ------------------------------------------------------------------ helpers

function cors(req: IncomingMessage, res: ServerResponse) {
  const origin = req.headers.origin;
  if (origin && /^https?:\/\/(localhost|127\.0\.0\.1)(:\d+)?$/.test(origin)) {
    res.setHeader("Access-Control-Allow-Origin", origin);
    res.setHeader("Access-Control-Allow-Credentials", "true");
    res.setHeader("Vary", "Origin");
  }
  res.setHeader("Access-Control-Allow-Headers", "Content-Type, Authorization");
  res.setHeader("Access-Control-Allow-Methods", "GET, POST, PATCH, DELETE, OPTIONS");
}

function send(res: ServerResponse, status: number, body?: unknown) {
  if (body === undefined) {
    res.writeHead(status);
    res.end();
    return;
  }
  res.writeHead(status, { "Content-Type": "application/json" });
  res.end(JSON.stringify(body));
}

function authed(req: IncomingMessage): boolean {
  return (req.headers.cookie ?? "").split(/;\s*/).includes(`blinder_session=${SESSION}`);
}

const FAMILY_SESSION = "mock-family-session";

function familyAuthed(req: IncomingMessage): boolean {
  return (req.headers.cookie ?? "").split(/;\s*/).includes(`blinder_family=${FAMILY_SESSION}`);
}

/** FamilyMe (docs/API.md): Nadia looks after Maya, plan on trial, survey done. */
function familyMe(): Json {
  const soon = new Date(Date.now() + 6 * 86_400_000).toISOString();
  return {
    user: { id: "f0f0f0f0-0000-4000-8000-00000000f001", name: "Nadia Haddad", email: "nadia@example.com" },
    people: [
      {
        id: MAYA.id,
        name: "Maya Haddad",
        email: MAYA.email,
        created_at: iso(86_400_000),
        relationship: "parent",
        subscription: {
          plan: "sighter_plus",
          status: "trialing",
          price_cents: 999,
          currency: "usd",
          trial_ends_at: soon,
          current_period_end: soon,
          card_brand: "visa",
          card_last4: "4242",
          demo: true,
          canceled_at: null,
        },
        profile: {
          preferred_name: "Maya",
          vision: "light_only",
          mobility_aid: "white_cane",
          languages: ["en"],
          voice_speed: 1,
          detail_level: "normal",
          priorities: [],
          usual_places: [],
          notes: null,
          completed_at: iso(86_400_000),
          updated_at: iso(86_400_000),
        },
        phone: { devices: 1, last_seen_at: iso(familySeenMs) },
      },
    ],
    offer: { plan: "sighter_plus", price_cents: 999, currency: "usd", trial_days: 7 },
  };
}

async function readJson(req: IncomingMessage): Promise<Json> {
  const chunks: Buffer[] = [];
  for await (const c of req) chunks.push(c as Buffer);
  const raw = Buffer.concat(chunks).toString("utf8");
  return raw ? (JSON.parse(raw) as Json) : {};
}

function status(): Json {
  const sorted = [...state.frames].sort((a, b) => a.captured_at.localeCompare(b.captured_at));
  return {
    mode: "full",
    phones: [
      {
        identity: "phone-7f3a",
        device_id: "7f3a5e1c-2b9d-4c6e-8f10-3a4b5c6d7e8f",
        user_id: MAYA.id,
        connected: true,
        last_frame_at: iso(400),
        stats: {
          t: Date.now(),
          camera_fps: 30,
          sent_fps: 9.6,
          dropped_blurry: 11,
          dropped_repeat: 38,
          faces_blurred: 1,
          avg_sharpness: 182.4,
          avg_brightness: 0.46,
          enhanced: 2,
          thermal: "nominal",
        },
      },
    ],
    pipeline: {
      received_fps: 9.4,
      kept_fps: 0.9,
      kept_last_minute: 52,
      lag: { ocr: 0, objects: 1, embed: 0 },
    },
    storage: {
      frames: state.frames.length,
      oldest_at: sorted[0]?.captured_at ?? null,
      newest_at: sorted[sorted.length - 1]?.captured_at ?? null,
    },
    retention_seconds: RETENTION_S,
    last_cleanup: state.lastCleanup,
    workers: { ingest: iso(800), ocr: iso(1200), objects: iso(900), embed: iso(1500) },
  };
}

function b64url(data: string | Buffer) {
  return Buffer.from(data).toString("base64url");
}

function liveKitToken(identity: string, room: string): string | null {
  const real = Boolean(process.env.MOCK_LIVEKIT_URL);
  const key = real ? process.env.MOCK_LIVEKIT_KEY : cloud ? CLOUD_LIVEKIT.key : undefined;
  const secret = real ? process.env.MOCK_LIVEKIT_SECRET : cloud ? CLOUD_LIVEKIT.secret : undefined;
  if (!key || !secret) return null;
  const now = Math.floor(Date.now() / 1000);
  const header = b64url(JSON.stringify({ alg: "HS256", typ: "JWT" }));
  const payload = b64url(
    JSON.stringify({
      iss: key,
      sub: identity,
      nbf: now - 5,
      exp: now + 3600,
      video: { room, roomJoin: true, canSubscribe: true, canPublish: false, canPublishData: false },
    }),
  );
  const sig = createHmac("sha256", secret).update(`${header}.${payload}`).digest("base64url");
  return `${header}.${payload}.${sig}`;
}

/** The token response (docs/API.md): where to connect, and whether the LL-HLS backup exists. */
function tokenBody(token: string, room: string, identity: string): Json {
  const url = process.env.MOCK_LIVEKIT_URL ?? (cloud ? CLOUD_LIVEKIT.url : undefined);
  return { url, token, room, identity, hls: !cloud };
}

/** A flat illustration standing in for a camera frame (the real API serves JPEG). */
function frameSvg(frame: Frame): string {
  const scene = SCENES[Math.abs(hash(frame.id)) % SCENES.length];
  const palette: Record<string, [string, string]> = {
    street: ["#9aa3ab", "#5d646b"],
    corridor: ["#c9c2b4", "#8d877c"],
    shop: ["#b9ab95", "#6e6455"],
  };
  const [sky, ground] = palette[scene.scene] ?? palette.street;
  const door = frame.objects.find((o) => o.label === "door");
  const sign = frame.ocr_lines[0];
  const esc = (t: string) => t.replace(/&/g, "&amp;").replace(/</g, "&lt;");
  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 720 960" width="720" height="960">
  <rect width="720" height="960" fill="${sky}"/>
  <rect y="640" width="720" height="320" fill="${ground}"/>
  <path d="M0 640 L720 640" stroke="#00000033" stroke-width="4"/>
  ${
    door
      ? `<rect x="${door.box[0] * 720}" y="${door.box[1] * 960}" width="${(door.box[2] - door.box[0]) * 720}" height="${(door.box[3] - door.box[1]) * 960}" fill="#5b4636" stroke="#3a2c22" stroke-width="10"/><circle cx="${door.box[2] * 720 - 40}" cy="${((door.box[1] + door.box[3]) / 2) * 960}" r="12" fill="#d8c08a"/>`
      : `<rect x="90" y="300" width="240" height="340" fill="#00000022"/><rect x="420" y="360" width="200" height="280" fill="#00000018"/>`
  }
  ${
    sign
      ? `<rect x="${sign.box[0] * 720 - 12}" y="${sign.box[1] * 960 - 12}" width="${(sign.box[2] - sign.box[0]) * 720 + 24}" height="${frame.ocr_lines.length * 96 + 24}" rx="8" fill="#f4f1ea" stroke="#1c1e21" stroke-width="4"/>
         ${frame.ocr_lines
           .map(
             (l, k) =>
               `<text x="360" y="${l.box[1] * 960 + 62}" font-family="Helvetica, Arial, sans-serif" font-size="${k === 0 ? 58 : 34}" font-weight="700" text-anchor="middle" fill="#1c1e21">${esc(l.text)}</text>`,
           )
           .join("")}`
      : ""
  }
</svg>`;
}

function hash(s: string): number {
  let h = 0;
  for (let i = 0; i < s.length; i++) h = (h * 31 + s.charCodeAt(i)) | 0;
  return h;
}

// ------------------------------------------------------------------ websocket

const sockets = new Set<WebSocket>();
const wss = new WebSocketServer({ noServer: true });

function broadcast(msg: Json) {
  const data = JSON.stringify(msg);
  for (const s of sockets) if (s.readyState === s.OPEN) s.send(data);
}

wss.on("connection", (socket) => {
  sockets.add(socket);
  socket.send(JSON.stringify({ type: "hello", mode: "full", retention_seconds: RETENTION_S }));
  socket.send(JSON.stringify({ type: "status", ...status() }));
  socket.on("message", (raw) => {
    try {
      const msg = JSON.parse(String(raw)) as Json;
      if (msg.type === "ping") socket.send(JSON.stringify({ type: "pong" }));
      if (msg.type === "watch") {
        const userId = typeof msg.user_id === "string" ? msg.user_id : null;
        state.watches.push(userId);
        // A stand-in for Claude's scene check of the watched account (the server does it every 5 s).
        if (userId && scenes)
          setTimeout(() => {
            if (socket.readyState === socket.OPEN)
              socket.send(JSON.stringify({ type: "scene", scene: fakeScene(userId) }));
          }, 200);
      }
    } catch {
      // ignore
    }
  });
  socket.on("close", () => sockets.delete(socket));
});

setInterval(() => broadcast({ type: "status", ...status() }), 2000);

// Optional activity for demos (MOCK_LIVE=1 or /__test/reset {live:true}).
let live = process.env.MOCK_LIVE === "1";
// Lite mode (/__test/reset {lite: true}): the phone uploads frames over HTTP, no LiveKit.
let lite = false;
// Cloud mode with LiveKit Cloud (/__test/reset {cloud: true}): "livekit+http", tokens say "hls": false.
let cloud = false;
// How long ago the family's person's phone was last seen (/__test/reset {familySeenMs}).
let familySeenMs = 5_000;
// Cloud mode's stand-in LiveKit: MOCK_LIVEKIT_URL when given, else a closed port (cannot connect).
const CLOUD_LIVEKIT = {
  url: "ws://127.0.0.1:9",
  key: "APImockcloud",
  secret: "mock-cloud-secret-0123456789abcdef",
};
// Send a fake Claude scene when a dashboard watches an account (/__test/reset {scenes: false} turns it off).
let scenes = true;
let tick = 0;
setInterval(() => {
  if (!live) return;
  tick += 1;
  const f = makeFrame(0, tick + 3, true);
  broadcast({
    type: "frame.kept",
    frame: { id: f.id, user_id: f.user_id, captured_at: f.captured_at, image_url: f.image_url },
  });
  setTimeout(() => {
    state.frames.unshift(f);
    broadcast({ type: "frame.ready", frame: f });
  }, 1200);
  if (tick % 5 === 0) {
    const alert = {
      id: randomUUID(),
      user_id: MAYA.id,
      kind: "door",
      confidence: 0.84,
      box: [0.4, 0.1, 0.62, 0.94],
      at: new Date().toISOString(),
    };
    state.alerts.unshift(alert);
    broadcast({ type: "alert", alert });
  }
}, 4000);

/** What the server's Claude scene check sends (WebSocket `scene`, docs/API.md "Item detection"). */
function fakeScene(userId: string): Json {
  return {
    user_id: userId,
    at: new Date().toISOString(),
    language: "en",
    summary: "A door ahead, a chair on your left.",
    items: [
      { id: "door", name: "door", where: "ahead" },
      { id: "chair", name: "chair", where: "left" },
      { id: null, name: "poster", where: "right" },
    ],
    focus: ["door", "chair", "stairs"],
    model: "claude-haiku-5-5",
  };
}

/** AccountAdmin (docs/API.md): the row plus its live counts. */
function accountJson(a: AccountRow): Json {
  return {
    ...a,
    sign_in: [...a.sign_in],
    frames: state.frames.filter((f) => f.user_id === a.id).length,
    questions: state.questions.filter((q) => q.user_id === a.id).length,
  };
}

// ------------------------------------------------------------------ http

const server = createServer(async (req, res) => {
  cors(req, res);
  if (req.method === "OPTIONS") return send(res, 204);
  const url = new URL(req.url ?? "/", `http://localhost:${PORT}`);
  const path = url.pathname;
  const method = req.method ?? "GET";

  try {
    // ---- the admin panel (e2e/mock-admin.ts: /api/admin/* and GET /__test/admin)
    if (await handleAdmin(req, res, url)) return;

    // ---- the family panel (e2e/mock-family-panel.ts: its routes and its own /__test/family-panel/*)
    if (await familyPanelRoute(req, res, path, method)) return;

    // ---- test control
    if (path === "/__test/reset" && method === "POST") {
      const body = await readJson(req);
      state = seed();
      resetAdmin();
      live = body.live === true;
      lite = body.lite === true;
      cloud = body.cloud === true;
      familySeenMs = typeof body.familySeenMs === "number" ? body.familySeenMs : 5_000;
      scenes = body.scenes !== false;
      return send(res, 200, { ok: true });
    }
    if (path === "/__test/emit" && method === "POST") {
      const msg = await readJson(req);
      if (msg.type === "frame.ready" && msg.frame) state.frames.unshift(msg.frame as Frame);
      if (msg.type === "frames.deleted" && Array.isArray(msg.ids)) {
        const gone = new Set(msg.ids as string[]);
        state.frames = state.frames.filter((f) => !gone.has(f.id));
      }
      broadcast(msg);
      return send(res, 200, { ok: true, sockets: sockets.size });
    }
    if (path === "/__test/state" && method === "GET") {
      return send(res, 200, {
        sockets: sockets.size,
        feedbackPosts: state.feedbackPosts,
        feedback: state.feedback.length,
        frames: state.frames.map((f) => f.id),
        passwordResets: state.passwordResets,
        watches: state.watches,
        tokenRooms: state.tokenRooms,
        familyTokens: state.familyTokens,
        hlsRequests: state.hlsRequests,
      });
    }

    // ---- health
    if (path === "/healthz") return send(res, 200, { status: "ok" });

    // ---- public
    if (path === "/api/auth/login" && method === "POST") {
      const body = await readJson(req);
      if (body.password !== PASSWORD) return send(res, 401, { detail: "Wrong password" });
      res.setHeader(
        "Set-Cookie",
        `blinder_session=${SESSION}; HttpOnly; SameSite=Lax; Path=/; Max-Age=43200`,
      );
      return send(res, 200, { ok: true });
    }
    if (path === "/api/auth/logout" && method === "POST") {
      res.setHeader("Set-Cookie", "blinder_session=; HttpOnly; SameSite=Lax; Path=/; Max-Age=0");
      return send(res, 200, { ok: true });
    }
    if (path === "/api/feedback" && method === "POST") {
      const body = await readJson(req);
      state.feedbackPosts += 1;
      if (body.consent !== true) return send(res, 422, { detail: "consent must be true" });
      const item = { id: randomUUID(), submitted_at: new Date().toISOString(), ...body };
      state.feedback.unshift(item);
      return send(res, 201, item);
    }

    // ---- family sign-in / sign-up: the API's own 422 for an address it does not accept
    if ((path === "/api/family/login" || path === "/api/family/register") && method === "POST") {
      const body = await readJson(req);
      const email = typeof body.email === "string" ? body.email : "";
      if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) {
        const msg = "Value error, not a valid email address";
        return send(res, 422, {
          detail: [{ type: "value_error", loc: ["body", "email"], msg, input: email }],
        });
      }
      return send(res, 401, { detail: "wrong email or password" });
    }

    // ---- the family website (its own cookie; the admin cookie does not open it)
    if (path.startsWith("/api/family/")) {
      if (!familyAuthed(req)) return send(res, 401, { detail: "sign in required" });
      if (path === "/api/family/me") return send(res, 200, familyMe());
      if (path === "/api/family/alerts") return send(res, 200, []);
      const live = /^\/api\/family\/people\/([\w-]+)\/(live-token|hls\/.+)$/.exec(path);
      if (live && live[1] !== MAYA.id) return send(res, 404, { detail: "no such person" });
      if (live && live[2].startsWith("hls/")) {
        state.hlsRequests.push(path);
        return send(res, 404, { detail: cloud ? "no replay on this server" : "not streaming" });
      }
      if (live && live[2] === "live-token" && method === "POST") {
        state.familyTokens.push(live[1]);
        const identity = `family-${randomUUID().slice(0, 6)}`;
        const token = liveKitToken(identity, `person-${live[1]}`);
        if (!token) return send(res, 503, { detail: "LiveKit is not configured on the mock server." });
        return send(res, 200, tokenBody(token, `person-${live[1]}`, identity));
      }
      return send(res, 404, { detail: `No mock route for ${method} ${path}` });
    }

    // ---- everything else needs the admin cookie
    if (!authed(req)) return send(res, 401, { detail: "Not signed in" });

    if (path === "/api/auth/me") return send(res, 200, { role: "admin" });
    if (path === "/api/config") {
      return send(res, 200, {
        mode: lite ? "lite" : cloud ? "cloud" : "full",
        stream: lite ? "http" : cloud ? "livekit+http" : "livekit",
        livekit_url: process.env.MOCK_LIVEKIT_URL ?? (cloud ? CLOUD_LIVEKIT.url : "ws://localhost:7880"),
        room: null,
        languages: ["en", "fr", "ar"],
        retention_seconds: RETENTION_S,
        max_kept_fps: 1,
        tts: "elevenlabs",
        door_alerts: true,
      });
    }
    if (path === "/api/status") return send(res, 200, status());
    if (path.startsWith("/api/live/hls/")) {
      state.hlsRequests.push(path);
      return send(res, 404, { detail: cloud ? "no replay on this server" : "not streaming" });
    }
    if (path === "/api/livekit/token" && method === "POST") {
      // One room per account (docs/STREAMING.md): the dashboard names the account it watches.
      const body = await readJson(req);
      const userId = typeof body.user_id === "string" ? body.user_id : url.searchParams.get("user_id");
      state.tokenRooms.push(userId);
      if (!userId) return send(res, 422, { detail: "user_id is required: which account's camera to watch" });
      const identity = `dashboard-${randomUUID().slice(0, 6)}`;
      const token = liveKitToken(identity, `person-${userId}`);
      if (!token) return send(res, 503, { detail: "LiveKit is not configured on the mock server." });
      return send(res, 200, tokenBody(token, `person-${userId}`, identity));
    }

    if (path === "/api/frames" && method === "GET") {
      const limit = Math.min(200, Number(url.searchParams.get("limit") ?? 50));
      const before = url.searchParams.get("before");
      const q = (url.searchParams.get("q") ?? "").toLowerCase();
      const userId = url.searchParams.get("user_id");
      let items = [...state.frames].sort((a, b) => b.captured_at.localeCompare(a.captured_at));
      if (userId) items = items.filter((f) => f.user_id === userId);
      if (q) items = items.filter((f) => f.ocr_text.toLowerCase().includes(q));
      if (before) items = items.filter((f) => f.captured_at < before);
      const page = items.slice(0, limit);
      const next = items.length > limit ? page[page.length - 1].captured_at : null;
      return send(res, 200, { items: page, next_before: next });
    }
    const frameMatch = /^\/api\/frames\/([\w-]+)(\/image)?$/.exec(path);
    if (frameMatch && method === "GET") {
      const f = state.frames.find((x) => x.id === frameMatch[1]);
      if (!f) return send(res, 404, { detail: "Frame not found (deleted?)" });
      if (frameMatch[2]) {
        res.writeHead(200, { "Content-Type": "image/svg+xml", "Cache-Control": "private, max-age=600" });
        return res.end(frameSvg(f));
      }
      return send(res, 200, f);
    }

    if (path === "/api/questions" && method === "GET") {
      const limit = Math.min(200, Number(url.searchParams.get("limit") ?? 50));
      const before = url.searchParams.get("before");
      const userId = url.searchParams.get("user_id");
      let items = [...state.questions].sort((a, b) => b.asked_at.localeCompare(a.asked_at));
      if (userId) items = items.filter((x) => x.user_id === userId);
      if (before) items = items.filter((x) => x.asked_at < before);
      const ids = new Set(state.frames.map((f) => f.id));
      const page = items
        .slice(0, limit)
        .map((qq) => ({ ...qq, frames: qq.frames.filter((f) => ids.has(f.id)) }));
      const next = items.length > limit ? page[page.length - 1].asked_at : null;
      return send(res, 200, { items: page, next_before: next });
    }

    if (path === "/api/alerts" && method === "GET") {
      const limit = Math.min(200, Number(url.searchParams.get("limit") ?? 50));
      const userId = url.searchParams.get("user_id");
      const items = userId ? state.alerts.filter((a) => a.user_id === userId) : state.alerts;
      return send(res, 200, { items: items.slice(0, limit) });
    }

    if (path === "/api/danger-alerts" && method === "GET") {
      return send(res, 200, { items: [] });
    }

    if (path === "/api/accounts" && method === "GET") {
      const items = [...state.accounts]
        .sort((a, b) => b.created_at.localeCompare(a.created_at))
        .map(accountJson);
      return send(res, 200, { items });
    }
    const accountMatch = /^\/api\/accounts\/([\w-]+)(\/password|\/signout)?$/.exec(path);
    if (accountMatch) {
      const account = state.accounts.find((a) => a.id === accountMatch[1]);
      if (!account) return send(res, 404, { detail: "no such account" });
      const action = accountMatch[2];
      if (!action && method === "PATCH") {
        const body = await readJson(req);
        if (typeof body.disabled === "boolean") {
          account.disabled = body.disabled;
          if (body.disabled) account.devices = 0; // disabling signs out every phone
        }
        return send(res, 200, accountJson(account));
      }
      if (action === "/password" && method === "POST") {
        const body = await readJson(req);
        if (typeof body.password !== "string" || body.password.length < 8)
          return send(res, 422, { detail: "password must be at least 8 characters" });
        state.passwordResets += 1;
        account.devices = 0;
        if (account.email && !account.sign_in.includes("password")) account.sign_in.push("password");
        return send(res, 204);
      }
      if (action === "/signout" && method === "POST") {
        account.devices = 0;
        return send(res, 204);
      }
      if (!action && method === "DELETE") {
        // Everything from the account goes at once; dashboards hear about the frames.
        const gone = state.frames.filter((f) => f.user_id === account.id).map((f) => f.id);
        state.frames = state.frames.filter((f) => f.user_id !== account.id);
        state.questions = state.questions.filter((q) => q.user_id !== account.id);
        state.alerts = state.alerts.filter((a) => a.user_id !== account.id);
        state.accounts = state.accounts.filter((a) => a.id !== account.id);
        if (gone.length) broadcast({ type: "frames.deleted", ids: gone, count: gone.length });
        return send(res, 204);
      }
    }

    if (path === "/api/feedback" && method === "GET") {
      const items = state.feedback as { ratings: Record<string, number> }[];
      const avg: Record<string, number> = {};
      for (const k of ["usefulness", "speed", "clarity", "trust"]) {
        avg[k] = items.length ? items.reduce((s, i) => s + (i.ratings[k] ?? 0), 0) / items.length : 0;
      }
      return send(res, 200, { items: state.feedback, summary: { count: items.length, avg } });
    }

    if (path === "/api/ask" && method === "POST") {
      const body = await readJson(req);
      const question = String(body.question ?? "").trim();
      if (!question || question.length > 500)
        return send(res, 422, { detail: "question must be 1-500 characters" });
      const userId = typeof body.user_id === "string" ? body.user_id : null;
      if (!userId) return send(res, 422, { detail: "the dashboard must say which account: user_id" });
      if (!state.accounts.some((a) => a.id === userId)) return send(res, 404, { detail: "no such account" });
      const lang = (body.language as Question["language"] | null) ?? (/[؀-ۿ]/.test(question) ? "ar" : "en");
      const unseen = /bakery|never|unseen|boulangerie/i.test(question);
      const qid = randomUUID();
      const used = unseen ? [] : state.frames.filter((f) => f.user_id === userId).slice(0, 2);
      res.writeHead(200, { "Content-Type": "application/x-ndjson", "Cache-Control": "no-store" });
      const lines: [number, Json][] = [
        [
          60,
          {
            type: "meta",
            question_id: qid,
            language: lang,
            intent: unseen ? "find" : "read",
            window: { from: iso(30_000), to: iso(0) },
            confidence: unseen ? 0.17 : 0.78,
            said_not_sure: unseen,
            frame_ids: used.map((f) => f.id),
            model: unseen ? null : "claude-sonnet-5-5",
            tts: body.audio !== false,
          },
        ],
      ];
      if (unseen) {
        lines.push([40, { type: "text", text: NOT_SURE[lang] }]);
      } else {
        lines.push([500, { type: "text", text: "The sign on the left says “Pharmacie”." }]);
        lines.push([300, { type: "text", text: "Below it: “Open 8 to 20”." }]);
      }
      lines.push([
        60,
        {
          type: "done",
          answer: unseen
            ? NOT_SURE[lang]
            : "The sign on the left says “Pharmacie”. Below it: “Open 8 to 20”.",
          latency_ms: unseen
            ? { parse: 3, embed: 40, search: 19, total: 70 }
            : {
                parse: 3,
                embed: 41,
                search: 18,
                images: 28,
                llm_first_token: 520,
                llm_total: 860,
                first_sentence: 700,
                total: 1000,
              },
          safety_hits: 0,
        },
      ]);
      for (const [delay, line] of lines) {
        await new Promise((r) => setTimeout(r, delay));
        res.write(`${JSON.stringify(line)}\n`);
      }
      res.end();
      const q: Question = {
        id: qid,
        user_id: userId,
        asked_at: new Date().toISOString(),
        language: lang,
        question,
        answer: (lines[lines.length - 1][1] as { answer: string }).answer,
        intent: unseen ? "find" : "read",
        frame_ids: used.map((f) => f.id),
        frames: used.map((f) => ({ id: f.id, captured_at: f.captured_at, image_url: f.image_url })),
        confidence: unseen ? 0.17 : 0.78,
        said_not_sure: unseen,
        model_used: unseen ? null : "claude-sonnet-5-5",
        latency_ms: (lines[lines.length - 1][1] as { latency_ms: Record<string, number> }).latency_ms,
        client_timing: null,
        safety_hits: 0,
        error: null,
      };
      state.questions.unshift(q);
      broadcast({ type: "question", question: q });
      return;
    }

    return send(res, 404, { detail: `No mock route for ${method} ${path}` });
  } catch (err) {
    return send(res, 500, { detail: err instanceof Error ? err.message : "mock error" });
  }
});

server.on("upgrade", (req, socket, head) => {
  const url = new URL(req.url ?? "/", `http://localhost:${PORT}`);
  if (url.pathname !== "/api/ws" || !authed(req)) {
    socket.write("HTTP/1.1 401 Unauthorized\r\nConnection: close\r\n\r\n");
    socket.destroy();
    return;
  }
  wss.handleUpgrade(req, socket, head, (ws) => wss.emit("connection", ws, req));
});

server.listen(PORT, () => {
  console.log(`Blinder mock API on http://localhost:${PORT} (password: ${PASSWORD})`);
});
