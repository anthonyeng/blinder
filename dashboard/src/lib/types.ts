// Shapes from docs/API.md — the contract shared with the server and the iPhone app.

export type Language = "en" | "fr" | "ar";
/** "chat": person mode, talk not about the camera (answered without frames). */
export type Intent = "describe" | "read" | "find" | "chat";
/** Normalized [x1, y1, x2, y2] in 0..1, origin top-left. */
export type Box = [number, number, number, number];

export interface OcrLine {
  text: string;
  confidence: number;
  box: Box;
}

export interface DetectedObject {
  label: string;
  confidence: number;
  box: Box;
}

export interface Frame {
  id: string;
  /** The account whose phone filmed it (null only for frames stored before accounts existed). */
  user_id: string | null;
  session_id: string;
  captured_at: string;
  expires_at: string;
  image_url: string;
  ocr_text: string;
  ocr_confidence: number | null;
  ocr_lines: OcrLine[];
  objects: DetectedObject[];
  sharpness: number | null;
  brightness: number | null;
  novelty: number | null;
  enhanced: boolean;
  faces_blurred: number;
  ready: boolean;
}

/** What `frame.kept` carries before the workers finish. */
export interface KeptFrame {
  id: string;
  user_id?: string | null;
  captured_at: string;
  image_url: string;
}

export interface Page<T> {
  items: T[];
  next_before: string | null;
}

/** Server timings in ms (see latency-bar.tsx for which are durations and which are offsets). */
export interface LatencyMs {
  parse?: number;
  embed?: number;
  search?: number;
  images?: number;
  llm_first_token?: number;
  llm_total?: number;
  first_sentence?: number;
  tts_first_audio?: number;
  first_audio?: number;
  total?: number;
  [step: string]: number | undefined;
}

export interface ClientTiming {
  speech_end_to_first_audio_ms?: number;
  request_to_first_audio_ms?: number;
  stt_ms?: number;
}

export interface QuestionFrameRef {
  id: string;
  captured_at: string;
  image_url: string;
}

export interface Question {
  id: string;
  user_id: string | null;
  asked_at: string;
  language: Language;
  question: string;
  answer: string;
  intent: Intent | null;
  frame_ids: string[];
  frames: QuestionFrameRef[];
  confidence: number | null;
  said_not_sure: boolean;
  model_used: string | null;
  latency_ms: LatencyMs;
  client_timing: ClientTiming | null;
  safety_hits: number;
  error: string | null;
}

export interface PhoneStats {
  t?: number;
  camera_fps?: number;
  sent_fps?: number;
  dropped_blurry?: number;
  dropped_repeat?: number;
  faces_blurred?: number;
  avg_sharpness?: number;
  avg_brightness?: number;
  enhanced?: number;
  thermal?: string;
}

/** One phone streaming right now (or in the last few seconds), any account. */
export interface PhoneStatus {
  /** LiveKit identity: "phone-<device_id>". */
  identity: string;
  device_id: string | null;
  user_id: string | null;
  connected: boolean;
  last_frame_at: string | null;
  stats: PhoneStats | null;
}

export interface Status {
  mode: "full" | "lite" | "cloud";
  phones: PhoneStatus[];
  pipeline: {
    received_fps: number;
    kept_fps: number;
    kept_last_minute: number;
    lag: Partial<Record<"ocr" | "objects" | "embed", number>>;
  };
  storage: { frames: number; oldest_at: string | null; newest_at: string | null };
  retention_seconds: number;
  last_cleanup: { at: string; deleted: number } | null;
  /** Last heartbeat per service. API.md names them ingest/ocr/objects/embed; the server
   *  currently sends ingest/worker-ocr/worker-objects/worker-embed/cleanup. Both are read. */
  workers: Record<string, string | null | undefined>;
}

export interface Alert {
  id: string;
  user_id?: string | null;
  kind: string;
  confidence: number;
  box: Box | null;
  at: string;
}

/** WebSocket `danger_alert`: a danger alert was created, acknowledged or cancelled. */
export interface DangerAlertEvent {
  event: "created" | "acknowledged" | "cancelled";
  id: string;
  person_user_id: string;
  kind: string;
  status: string;
  at: string;
}

export type SignInMethod = "apple" | "password";

/** A person's account in the iPhone app (Sign in with Apple, or email + password). */
export interface Account {
  id: string;
  /** null when Apple hid the email (or gave none on a later sign-in). */
  email: string | null;
  name: string | null;
  sign_in: SignInMethod[];
  /** Reserved for payments (added later); "free" for everyone now. */
  plan: string;
  created_at: string;
}

/** Account + what the dashboard needs (GET /api/accounts). */
export interface AccountAdmin extends Account {
  last_login_at: string | null;
  /** Last API call from any of its phones. */
  last_seen_at: string | null;
  /** Phones signed in right now. */
  devices: number;
  disabled: boolean;
  frames: number;
  questions: number;
}

export interface PublicConfig {
  mode: "full" | "lite" | "cloud";
  /** "livekit+http": cloud mode with LiveKit Cloud (live video for this page, frames for answers). */
  stream: "livekit" | "http" | "livekit+http";
  livekit_url: string;
  room: string | null;
  languages: Language[];
  retention_seconds: number;
  max_kept_fps: number;
  tts: "elevenlabs" | "device";
  door_alerts: boolean;
  /** Not in API.md yet — read if the server sends it, else DEFAULT_CONFIDENCE_THRESHOLD. */
  confidence_threshold?: number;
}

export interface LiveKitToken {
  /** Where to connect: the local LiveKit, or LiveKit Cloud's wss:// address in cloud mode. */
  url: string;
  token: string;
  room: string;
  identity: string;
  /** Whether the LL-HLS backup/replay player exists (false in cloud mode). Older servers: absent. */
  hls?: boolean;
}

export type RatingKey = "usefulness" | "speed" | "clarity" | "trust";

export interface FeedbackInput {
  consent: true;
  language: Language;
  alias?: string;
  ratings: Record<RatingKey, number>;
  would_use_again: boolean;
  comments?: string;
}

export interface FeedbackItem extends Omit<FeedbackInput, "consent"> {
  id?: string;
  submitted_at?: string;
  consent?: boolean;
}

export interface FeedbackList {
  items: FeedbackItem[];
  summary: { count: number; avg: Partial<Record<RatingKey, number>> };
}

/** Claude's "what's around" check of one account's camera (WebSocket `scene`). */
export interface Scene {
  user_id: string;
  at: string;
  language: Language;
  summary: string;
  items: { id: string | null; name: string; where: string }[];
  focus: string[];
  model: string | null;
}

/** NDJSON events streamed by POST /api/ask. */
export type AskEvent =
  | {
      type: "meta";
      question_id: string;
      language: Language;
      intent: Intent;
      window: { from: string; to: string } | null;
      confidence: number;
      said_not_sure: boolean;
      frame_ids: string[];
      model: string | null;
      tts: boolean;
    }
  | { type: "text"; text: string }
  | { type: "audio"; seq: number; format: string; data: string }
  | { type: "tts_unavailable"; from_text_index: number }
  | { type: "done"; answer: string; latency_ms: LatencyMs; safety_hits: number }
  | { type: "error"; code: string; text: string };

/** Messages pushed on GET /api/ws. */
export type WsMessage =
  | { type: "hello"; mode: "full" | "lite" | "cloud"; retention_seconds: number }
  | ({ type: "status" } & Status)
  | { type: "frame.kept"; frame: KeptFrame }
  | { type: "frame.ready"; frame: Frame }
  | { type: "frames.deleted"; ids: string[]; count: number }
  | { type: "alert"; alert: Alert }
  | { type: "danger_alert"; alert: DangerAlertEvent }
  | { type: "question"; question: Question }
  | { type: "scene"; scene: Scene }
  | { type: "pong" };

export type WsMessageType = WsMessage["type"];
export type WsMessageOf<T extends WsMessageType> = Extract<WsMessage, { type: T }>;

/** From .env.example: CONFIDENCE_THRESHOLD=0.45 (calibrated on the test set). */
export const DEFAULT_CONFIDENCE_THRESHOLD = 0.45;
/** Course target: end of question to first audio under 2.5 s. */
export const FIRST_AUDIO_TARGET_MS = 2500;
