"use client";

// Danger alerts (docs/API.md "Danger alerts"): the phone says its person may be in danger (SOS, a
// fall, a car or stairs seen by the camera, not moving). The family website polls
// GET /api/family/alerts every 5 s and, on a new open alert, beeps (WebAudio), flashes the tab
// title and shows a browser notification. The team dashboard lists them all.

import { useCallback, useEffect, useRef, useState } from "react";
import { apiJson } from "@/lib/api";
import { firstName } from "@/lib/family";
import { listenFamilySocket } from "@/lib/family-ws";

export type DangerKind = "sos" | "fall" | "camera_danger" | "not_moving";
export type DangerStatus = "open" | "acknowledged" | "cancelled";

export interface DangerAlert {
  id: string;
  person: { id: string; name: string | null; email?: string | null };
  kind: DangerKind;
  trigger: string | null;
  details: Record<string, unknown>;
  created_at: string;
  status: DangerStatus;
  acknowledged_at: string | null;
  acknowledged_by_name: string | null;
  /** Family list only: this family member pressed "I'm on it". */
  acknowledged_by_me?: boolean;
  cancelled_at: string | null;
  has_snapshot: boolean;
  latitude: number | null;
  longitude: number | null;
  accuracy_m: number | null;
  maps_url: string | null;
}

export const POLL_MS = 5000;

export const danger = {
  familyList: (limit = 20) => apiJson<DangerAlert[]>(`/api/family/alerts?limit=${limit}`),
  ack: (id: string) => apiJson<DangerAlert>(`/api/family/alerts/${id}/ack`, { method: "POST" }),
  familySnapshot: (id: string) => `/api/family/alerts/${id}/snapshot`,
  adminSnapshot: (id: string) => `/api/danger-alerts/${id}/snapshot`,
};

// ---------------------------------------------------------------- wording
function detailNumber(details: Record<string, unknown>, keys: string[]): number | null {
  for (const k of keys) {
    const v = details[k];
    if (typeof v === "number" && Number.isFinite(v) && v > 0) return v;
  }
  return null;
}

/** How long a "not moving" person has been still, in minutes, if the phone said. */
function stillMinutes(details: Record<string, unknown>): number | null {
  const minutes = detailNumber(details, ["minutes", "still_minutes", "duration_minutes"]);
  if (minutes) return Math.round(minutes);
  const seconds = detailNumber(details, ["seconds", "still_seconds", "duration_s", "duration_seconds"]);
  return seconds ? Math.max(1, Math.round(seconds / 60)) : null;
}

/** The alert in plain words: "Georges asked for help". */
export function headline(a: DangerAlert, name = firstName(a.person.name)): string {
  switch (a.kind) {
    case "sos":
      return `${name} asked for help`;
    case "fall":
      return `${name} may have fallen`;
    case "camera_danger":
      if (a.trigger === "stairs_ahead") return `Stairs right ahead of ${name}`;
      if (a.trigger === "vehicle_approaching" || !a.trigger) return `A car came very close to ${name}`;
      return `The camera saw danger near ${name}`;
    case "not_moving": {
      const m = stillMinutes(a.details);
      return m
        ? `${name} hasn't moved for ${m} minute${m === 1 ? "" : "s"}`
        : `${name} hasn't moved for a while`;
    }
    default:
      return `${name} may need help`;
  }
}

const TRIGGERS: Record<string, string> = {
  voice: "Asked out loud",
  long_press: "Pressed and held the help button",
  no_answer: "Didn’t answer “Are you OK?”",
  shake: "Shook the phone",
};

/** A short second line about how the alert started (nothing when the headline says it all). */
export function triggerText(a: DangerAlert): string | null {
  if (!a.trigger || a.trigger === "vehicle_approaching" || a.trigger === "stairs_ahead") return null;
  return TRIGGERS[a.trigger] ?? a.trigger.replace(/_/g, " ").replace(/^\w/, (c) => c.toUpperCase());
}

/** What happened after the alert: "You're on it", "Nadia is on it", "Georges said “I'm OK”". */
export function statusText(a: DangerAlert, name = firstName(a.person.name)): string {
  if (a.status === "cancelled") return `${name} said “I’m OK”`;
  if (a.status === "acknowledged") {
    if (a.acknowledged_by_me) return "You’re on it";
    return `${firstName(a.acknowledged_by_name) === "them" ? "Someone" : firstName(a.acknowledged_by_name)} is on it`;
  }
  return "Waiting for someone to help";
}

/** "just now", "4 min ago", "2 h ago", then the date. `now` is ms (0 = unknown). */
export function when(iso: string, now: number): string {
  const t = new Date(iso).getTime();
  if (!now || Number.isNaN(t)) return "";
  const s = Math.max(0, (now - t) / 1000);
  if (s < 60) return "just now";
  if (s < 3600) return `${Math.floor(s / 60)} min ago`;
  if (s < 86400) return `${Math.floor(s / 3600)} h ago`;
  return new Intl.DateTimeFormat(undefined, {
    month: "short",
    day: "numeric",
    hour: "2-digit",
    minute: "2-digit",
  }).format(new Date(t));
}

// ---------------------------------------------------------------- sound, notifications, title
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

/** Browsers keep sound off until the person interacts with the page: call this on a click. */
export async function unlockSound(): Promise<boolean> {
  const ctx = audioContext();
  if (!ctx) return false;
  try {
    await ctx.resume();
  } catch {
    // still blocked
  }
  return ctx.state === "running";
}

export function soundIsOn(): boolean {
  return audio?.state === "running";
}

function beep(ctx: AudioContext, start: number, freq: number, length: number, volume: number) {
  const osc = ctx.createOscillator();
  const gain = ctx.createGain();
  osc.type = "square";
  osc.frequency.value = freq;
  gain.gain.setValueAtTime(0.0001, start);
  gain.gain.exponentialRampToValueAtTime(volume, start + 0.012);
  gain.gain.setValueAtTime(volume, start + length - 0.03);
  gain.gain.exponentialRampToValueAtTime(0.0001, start + length);
  osc.connect(gain).connect(ctx.destination);
  osc.start(start);
  osc.stop(start + length + 0.02);
}

/** The alarm: three high-low beeps, about 1.5 s, made on the fly (no sound file). */
export function playAlarm(): void {
  const ctx = audioContext();
  if (!ctx) return;
  if (ctx.state !== "running") void ctx.resume().catch(() => undefined);
  const t0 = ctx.currentTime + 0.03;
  for (let i = 0; i < 3; i++) {
    beep(ctx, t0 + i * 0.5, 988, 0.18, 0.18);
    beep(ctx, t0 + i * 0.5 + 0.2, 740, 0.18, 0.18);
  }
}

/** A soft single tone that confirms the sound works. */
export function playChime(): void {
  const ctx = audioContext();
  if (!ctx || ctx.state !== "running") return;
  beep(ctx, ctx.currentTime + 0.02, 880, 0.16, 0.08);
}

export type NotifyPermission = NotificationPermission | "unsupported";

export function notificationPermission(): NotifyPermission {
  if (typeof window === "undefined" || !("Notification" in window)) return "unsupported";
  return Notification.permission;
}

export async function askNotificationPermission(): Promise<NotifyPermission> {
  if (notificationPermission() === "default") {
    try {
      await Notification.requestPermission();
    } catch {
      // old Safari: callback form only; ignore
    }
  }
  return notificationPermission();
}

export function notify(a: DangerAlert): void {
  if (notificationPermission() !== "granted") return;
  try {
    const n = new Notification(headline(a), {
      body: a.maps_url ? "Open Blinder to see the picture and the map." : "Open Blinder to see the picture.",
      tag: `danger-${a.id}`,
      requireInteraction: true,
      icon: "/app-icon.svg",
    });
    n.onclick = () => {
      window.focus();
      n.close();
    };
  } catch {
    // some browsers only allow notifications from a service worker
  }
}

let flashTimer: ReturnType<typeof setInterval> | null = null;
let restoreTitle = "";

/** Flash the tab title until the person comes back to the page (or a minute passes). */
export function flashTitle(text: string): void {
  if (typeof document === "undefined") return;
  stopFlashingTitle();
  restoreTitle = document.title;
  const until = Date.now() + 60_000;
  let on = false;
  flashTimer = setInterval(() => {
    if (Date.now() > until) return stopFlashingTitle();
    on = !on;
    document.title = on ? `⚠ ${text}` : restoreTitle;
  }, 900);
}

export function stopFlashingTitle(): void {
  if (flashTimer === null) return;
  clearInterval(flashTimer);
  flashTimer = null;
  document.title = restoreTitle;
}

// ---------------------------------------------------------------- the family's live list
export interface FamilyAlerts {
  alerts: DangerAlert[] | null;
  error: string | null;
  /** Put the server's answer for one alert into the list (after "I'm on it"). */
  replace: (alert: DangerAlert) => void;
  /** The last new open alert, for the screen-reader announcement. */
  announcement: string;
}

/**
 * GET /api/family/alerts every 5 s while the page is open. An open alert that was not in the
 * list before rings the alarm, flashes the title and shows a notification. Alerts already there
 * when the page opens do not ring (the page shows them).
 */
export function useFamilyAlerts(enabled: boolean): FamilyAlerts {
  const [alerts, setAlerts] = useState<DangerAlert[] | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [announcement, setAnnouncement] = useState("");
  const seen = useRef<Set<string> | null>(null);
  const busy = useRef(false);
  const busySince = useRef(0);

  const load = useCallback(async () => {
    // A request that never comes back must not stop the polling: after 10 s, ask again.
    if (busy.current && Date.now() - busySince.current < 10_000) return;
    busy.current = true;
    busySince.current = Date.now();
    try {
      const list = await danger.familyList(20);
      setAlerts(list);
      setError(null);
      const first = seen.current === null;
      const known = seen.current ?? new Set<string>();
      const fresh = list.filter((a) => a.status === "open" && !known.has(a.id));
      for (const a of list) known.add(a.id);
      seen.current = known;
      if (!first && fresh.length) {
        const newest = fresh[0];
        playAlarm();
        flashTitle(headline(newest));
        fresh.forEach(notify);
        setAnnouncement(`Alert: ${headline(newest)}.`);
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
    const timer = setInterval(() => void load(), POLL_MS);
    return () => clearInterval(timer);
  }, [enabled, load]);

  // Live: the server pushes `danger_alert` on the family WebSocket the moment an alert is created,
  // acknowledged or cancelled, so reload at once. Also reload when the window comes back into view
  // (Chrome slows timers in a hidden or covered window).
  useEffect(() => {
    if (!enabled) return;
    const stop = listenFamilySocket((msg) => {
      if (msg.type === "danger_alert") void load();
    });
    const onVisible = () => {
      if (document.visibilityState === "visible") void load();
    };
    document.addEventListener("visibilitychange", onVisible);
    window.addEventListener("focus", onVisible);
    return () => {
      stop();
      document.removeEventListener("visibilitychange", onVisible);
      window.removeEventListener("focus", onVisible);
    };
  }, [enabled, load]);

  // Coming back to the tab (or clicking/typing on it) stops the flashing title, and the first
  // interaction also unlocks the sound for the next alert.
  useEffect(() => {
    const back = () => {
      if (document.visibilityState === "visible") stopFlashingTitle();
    };
    const touched = () => {
      stopFlashingTitle();
      void unlockSound();
    };
    document.addEventListener("visibilitychange", back);
    window.addEventListener("pointerdown", touched);
    window.addEventListener("keydown", touched);
    return () => {
      document.removeEventListener("visibilitychange", back);
      window.removeEventListener("pointerdown", touched);
      window.removeEventListener("keydown", touched);
      stopFlashingTitle();
    };
  }, []);

  const replace = useCallback((alert: DangerAlert) => {
    setAlerts((list) => (list ?? []).map((a) => (a.id === alert.id ? alert : a)));
  }, []);

  return { alerts, error, replace, announcement };
}
