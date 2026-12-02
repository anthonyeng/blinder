"use client";

// The family panel on /home (docs/API.md "Family panel"): the phone's status, where the person is
// (with the family's places and left / arrived notices), messages both ways, and a short summary
// of the day. Everything is polled; only the people linked to the family member are reachable.

import { useCallback, useEffect, useRef, useState } from "react";
import { apiJson } from "@/lib/api";
import { firstName } from "@/lib/family";

// ---------------------------------------------------------------- types
export type BatteryState = "unplugged" | "charging" | "full" | "unknown";
export type Thermal = "nominal" | "fair" | "serious" | "critical";
export type Network = "wifi" | "cellular" | "wired" | "none";

export interface PhoneStatus {
  device_id: string;
  device_name: string | null;
  battery_level: number | null;
  battery_state: BatteryState | null;
  camera_on: boolean;
  streaming: boolean;
  thermal: Thermal | null;
  network: Network | null;
  app_version: string | null;
  reported_at: string;
  /** Reported within the last 3 minutes. */
  online: boolean;
}

export interface LocationPoint {
  latitude: number;
  longitude: number;
  accuracy_m: number | null;
  recorded_at: string;
}

export interface Locations {
  latest: LocationPoint | null;
  points: LocationPoint[];
}

export type PlaceKind = "home" | "work" | "school" | "health" | "shop" | "other";

export interface Place {
  id: string;
  name: string;
  kind: PlaceKind;
  latitude: number;
  longitude: number;
  radius_m: number;
  notify_leave: boolean;
  notify_arrive: boolean;
  is_inside: boolean | null;
  state_changed_at: string | null;
  created_at: string;
}

export type PlaceInput = Pick<
  Place,
  "name" | "kind" | "latitude" | "longitude" | "radius_m" | "notify_leave" | "notify_arrive"
>;

export interface Message {
  id: string;
  direction: "to_person" | "from_person";
  text: string;
  language: string | null;
  created_at: string;
  delivered_at: string | null;
  spoken_at: string | null;
  read_at: string | null;
  sender_name: string | null;
  mine: boolean;
}

export interface DaySummary {
  day: string;
  summary: string;
  stats: {
    questions?: number;
    places_visited?: string[];
    messages?: number;
    minutes_active?: number;
    danger_alerts?: number;
    [key: string]: unknown;
  };
  language: string;
  model: string | null;
  generated_at: string;
}

export interface Summaries {
  today: string;
  timezone: string;
  summaries: DaySummary[];
}

export type NoticeKind = "left_place" | "arrived_place" | "phone_offline" | "phone_back" | "low_battery";

export interface FamilyNotice {
  id: string;
  person: { id: string; name: string | null };
  kind: NoticeKind;
  place_name: string | null;
  details: Record<string, unknown>;
  created_at: string;
}

export const PLACE_KINDS: { value: PlaceKind; label: string }[] = [
  { value: "home", label: "Home" },
  { value: "work", label: "Work" },
  { value: "school", label: "School" },
  { value: "health", label: "Health" },
  { value: "shop", label: "Shop" },
  { value: "other", label: "Other" },
];

export const MESSAGE_MAX = 500;

// ---------------------------------------------------------------- API
const person = (pid: string) => `/api/family/people/${pid}`;

export const panel = {
  status: (pid: string) => apiJson<{ devices: PhoneStatus[] }>(`${person(pid)}/status`),
  locations: (pid: string, since: string) =>
    apiJson<Locations>(`${person(pid)}/locations?since=${encodeURIComponent(since)}`),
  places: (pid: string) => apiJson<{ places: Place[] }>(`${person(pid)}/places`),
  addPlace: (pid: string, body: PlaceInput) =>
    apiJson<Place>(`${person(pid)}/places`, { method: "POST", json: body }),
  updatePlace: (pid: string, id: string, body: Partial<PlaceInput>) =>
    apiJson<Place>(`${person(pid)}/places/${id}`, { method: "PATCH", json: body }),
  deletePlace: (pid: string, id: string) =>
    apiJson<void>(`${person(pid)}/places/${id}`, { method: "DELETE" }),
  messages: (pid: string, limit = 50) =>
    apiJson<{ messages: Message[] }>(`${person(pid)}/messages?limit=${limit}`),
  send: (pid: string, text: string, language?: string) =>
    apiJson<Message>(`${person(pid)}/messages`, {
      method: "POST",
      json: language ? { text, language } : { text },
    }),
  markRead: (pid: string) => apiJson<{ marked: number }>(`${person(pid)}/messages/read`, { method: "POST" }),
  summaries: (pid: string) => apiJson<Summaries>(`${person(pid)}/summaries`),
  writeSummary: (pid: string, language?: string) =>
    apiJson<DaySummary>(`${person(pid)}/summaries`, {
      method: "POST",
      json: language ? { language } : {},
    }),
  notifications: (limit = 30) => apiJson<FamilyNotice[]>(`/api/family/notifications?limit=${limit}`),
};

// ---------------------------------------------------------------- helpers
/** Today's local midnight as an ISO string (the start of "today's trail"). */
export function localMidnightIso(now = new Date()): string {
  const d = new Date(now);
  d.setHours(0, 0, 0, 0);
  return d.toISOString();
}

/** The browser's language if the server speaks it (en, fr, ar), else undefined. */
export function browserLanguage(): "en" | "fr" | "ar" | undefined {
  if (typeof navigator === "undefined") return undefined;
  const code = (navigator.language || "").slice(0, 2).toLowerCase();
  return code === "en" || code === "fr" || code === "ar" ? code : undefined;
}

/** "Georges's" / "Charles'" */
export function possessive(name: string): string {
  return name.endsWith("s") ? `${name}’` : `${name}’s`;
}

/** A notice in plain words: "Georges left Home". */
export function noticeText(n: FamilyNotice, names?: Record<string, string>): string {
  // The preferred name the rest of the page uses (`displayName`), when the page knows the person.
  const name = names?.[n.person.id] ?? firstName(n.person.name);
  const place = n.place_name ?? "a place";
  switch (n.kind) {
    case "left_place":
      return `${name} left ${place}`;
    case "arrived_place":
      return `${name} arrived at ${place}`;
    case "phone_offline":
      return `${possessive(name)} iPhone stopped reporting`;
    case "phone_back": {
      return `${possessive(name)} iPhone is back`;
    }
    case "low_battery": {
      const level = n.details.battery_level;
      const pct = typeof level === "number" ? ` (${Math.round(level * 100)} %)` : "";
      return `${possessive(name)} battery is low${pct}`;
    }
    default:
      return `${name}: ${String(n.kind).replace(/_/g, " ")}`;
  }
}

/** A quiet second line, when there is something useful to add. */
export function noticeDetail(n: FamilyNotice): string | null {
  if (n.kind === "phone_offline") return "Blinder was in use and has not reported for 10 minutes.";
  if (n.kind === "phone_back") {
    const m = n.details.offline_minutes;
    return typeof m === "number" && m > 0 ? `After about ${Math.round(m)} min without news.` : null;
  }
  if (n.kind === "low_battery") return "Not charging.";
  return null;
}

// ---------------------------------------------------------------- gentle sound
let audio: AudioContext | null = null;

function audioContext(): AudioContext | null {
  if (typeof window === "undefined") return null;
  const Ctor =
    window.AudioContext ??
    (window as unknown as { webkitAudioContext?: typeof AudioContext }).webkitAudioContext;
  if (!Ctor) return null;
  audio ??= new Ctor();
  return audio;
}

function tone(ctx: AudioContext, start: number, freq: number, length: number, volume: number) {
  const osc = ctx.createOscillator();
  const gain = ctx.createGain();
  osc.type = "sine";
  osc.frequency.value = freq;
  gain.gain.setValueAtTime(0.0001, start);
  gain.gain.exponentialRampToValueAtTime(volume, start + 0.04);
  gain.gain.exponentialRampToValueAtTime(0.0001, start + length);
  osc.connect(gain).connect(ctx.destination);
  osc.start(start);
  osc.stop(start + length + 0.05);
}

/** A soft two-note chime (sine, low volume): calm news, not the danger alarm. */
export function playGentleChime(): void {
  const ctx = audioContext();
  if (!ctx) return;
  if (ctx.state !== "running") void ctx.resume().catch(() => undefined);
  const t0 = ctx.currentTime + 0.03;
  tone(ctx, t0, 659.25, 0.55, 0.06); // E5
  tone(ctx, t0 + 0.18, 987.77, 0.8, 0.05); // B5
}

// ---------------------------------------------------------------- polling
export interface Polled<T> {
  data: T | null;
  error: string | null;
  reload: () => Promise<void>;
  setData: (next: T | null | ((prev: T | null) => T | null)) => void;
}

/** Call `fetcher` now and every `ms` while `enabled`; one request at a time. */
export function usePolled<T>(fetcher: () => Promise<T>, ms: number, enabled = true): Polled<T> {
  const [data, setData] = useState<T | null>(null);
  const [error, setError] = useState<string | null>(null);
  const busy = useRef(false);
  const busySince = useRef(0);
  const latest = useRef(fetcher);
  useEffect(() => {
    latest.current = fetcher;
  }, [fetcher]);

  const reload = useCallback(async () => {
    // A request that never comes back must not stop the polling: after 10 s, ask again.
    if (busy.current && Date.now() - busySince.current < 10_000) return;
    busy.current = true;
    busySince.current = Date.now();
    try {
      setData(await latest.current());
      setError(null);
    } catch (err) {
      setError(err instanceof Error ? err.message : "Cannot reach the Blinder server.");
    } finally {
      busy.current = false;
    }
  }, []);

  useEffect(() => {
    if (!enabled) return;
    void reload();
    const timer = setInterval(() => void reload(), ms);
    return () => clearInterval(timer);
  }, [enabled, ms, reload]);

  // Reload as soon as the window is back in view (Chrome slows timers in a hidden or covered window).
  useEffect(() => {
    if (!enabled) return;
    const onVisible = () => {
      if (document.visibilityState === "visible") void reload();
    };
    document.addEventListener("visibilitychange", onVisible);
    window.addEventListener("focus", onVisible);
    return () => {
      document.removeEventListener("visibilitychange", onVisible);
      window.removeEventListener("focus", onVisible);
    };
  }, [enabled, reload]);

  return { data, error, reload, setData };
}

export const NOTICE_POLL_MS = 5000;
const CHIME_KINDS: NoticeKind[] = ["left_place", "arrived_place", "phone_offline"];

export interface FamilyNotices {
  notices: FamilyNotice[] | null;
  error: string | null;
  /** The newest notice that arrived while the page was open, for the screen-reader announcement. */
  announcement: string;
}

/**
 * GET /api/family/notifications every 5 s. Notices already there when the page opens stay quiet;
 * a new "left", "arrived" or "phone offline" plays the gentle chime.
 */
export function useFamilyNotices(enabled: boolean, names?: Record<string, string>): FamilyNotices {
  const [notices, setNotices] = useState<FamilyNotice[] | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [announcement, setAnnouncement] = useState("");
  const seen = useRef<Set<string> | null>(null);
  const busy = useRef(false);
  const busySince = useRef(0);
  const namesRef = useRef(names);
  useEffect(() => {
    namesRef.current = names;
  }, [names]);

  const load = useCallback(async () => {
    // A request that never comes back must not stop the polling: after 10 s, ask again.
    if (busy.current && Date.now() - busySince.current < 10_000) return;
    busy.current = true;
    busySince.current = Date.now();
    try {
      const list = await panel.notifications(30);
      setNotices(list);
      setError(null);
      const first = seen.current === null;
      const known = seen.current ?? new Set<string>();
      const fresh = list.filter((n) => !known.has(n.id));
      for (const n of list) known.add(n.id);
      seen.current = known;
      if (!first && fresh.length) {
        if (fresh.some((n) => CHIME_KINDS.includes(n.kind))) playGentleChime();
        setAnnouncement(noticeText(fresh[0], namesRef.current));
      }
    } catch (err) {
      setError(err instanceof Error ? err.message : "Cannot reach the Blinder server.");
    } finally {
      busy.current = false;
    }
  }, []);

  useEffect(() => {
    if (!enabled) return;
    // eslint-disable-next-line react-hooks/set-state-in-effect -- the state is set after the request resolves
    void load();
    const timer = setInterval(() => void load(), NOTICE_POLL_MS);
    return () => clearInterval(timer);
  }, [enabled, load]);

  // Reload as soon as the window is back in view (Chrome slows timers in a hidden or covered window).
  useEffect(() => {
    if (!enabled) return;
    const onVisible = () => {
      if (document.visibilityState === "visible") void load();
    };
    document.addEventListener("visibilitychange", onVisible);
    window.addEventListener("focus", onVisible);
    return () => {
      document.removeEventListener("visibilitychange", onVisible);
      window.removeEventListener("focus", onVisible);
    };
  }, [enabled, load]);

  // Browsers keep sound off until the page is touched: the first click or key unlocks the chime.
  useEffect(() => {
    const unlock = () => {
      const ctx = audioContext();
      if (ctx && ctx.state !== "running") void ctx.resume().catch(() => undefined);
    };
    window.addEventListener("pointerdown", unlock);
    window.addEventListener("keydown", unlock);
    return () => {
      window.removeEventListener("pointerdown", unlock);
      window.removeEventListener("keydown", unlock);
    };
  }, []);

  return { notices, error, announcement };
}
