"use client";

import { useSyncExternalStore } from "react";
import vocabulary from "@/lib/vocabulary.json";
import type { Box, Language } from "@/lib/types";

// ------------------------------------------------------------------ vocabulary
// shared/vocabulary.json (copied into src/lib by scripts/sync-vocabulary.mjs): the items the
// phone can name, with English, French and Arabic names.

interface VocabularyItem {
  id: string;
  en: string;
  fr: string;
  ar: string;
  coco?: string;
}

const ITEMS = new Map<string, VocabularyItem>(
  (vocabulary.items as VocabularyItem[]).map((item) => [item.id, item]),
);

/** The item's name in `lang`; unknown ids are shown as they are. */
export function itemName(id: string, lang: Language): string {
  const item = ITEMS.get(id);
  return item ? item[lang] || item.en : id.replace(/_/g, " ");
}

// ------------------------------------------------------------------ packets

/** One item in a phone's `detections` data packet (docs/API.md, "Item detection"). */
export interface DetectionItem {
  id: string;
  conf: number;
  /** Normalized [x1, y1, x2, y2] on the portrait frame; null for a whole-scene match. */
  box: Box | null;
  /** "yolo": object box; "open": YOLOE-Blinder open-vocabulary box (1,360 names; id may be
   * outside the vocabulary, e.g. "door_handle"); "clip": MobileCLIP whole-scene name; "vision":
   * Apple Vision scene label (no box) or a sign it read (box + `text`). */
  src: "yolo" | "open" | "clip" | "vision";
  /** What a sign says ("EXIT"), when Apple Vision read it. */
  text?: string;
}

export interface DetectionPacket {
  t: number;
  lang?: Language;
  items: DetectionItem[];
}

export interface Received {
  packet: DetectionPacket;
  /** performance.now() when it arrived: boxes fade after about a second without updates. */
  at: number;
}

/** Boxes stay fully visible this long after the last packet, then fade out. */
export const HOLD_MS = 1000;
export const FADE_MS = 500;

/** 1 while fresh, then fading to 0. */
export function opacityAt(received: Received, now: number): number {
  const age = now - received.at;
  if (age <= HOLD_MS) return 1;
  return Math.max(0, 1 - (age - HOLD_MS) / FADE_MS);
}

export function parsePacket(raw: unknown): DetectionPacket | null {
  if (!raw || typeof raw !== "object" || !Array.isArray((raw as DetectionPacket).items)) return null;
  const packet = raw as DetectionPacket;
  const items = packet.items.filter(
    (i): i is DetectionItem =>
      Boolean(i) &&
      typeof i.id === "string" &&
      typeof i.conf === "number" &&
      (i.box === null || i.box === undefined || (Array.isArray(i.box) && i.box.length === 4)),
  );
  return {
    t: Number(packet.t) || Date.now(),
    lang: packet.lang,
    items: items.map((i) => ({ ...i, box: i.box ?? null })),
  };
}

/** Rough position from the box centre, as the phone would say it. */
export function where(box: Box | null): "left" | "ahead" | "right" | "around" {
  if (!box) return "around";
  const centre = (box[0] + box[2]) / 2;
  return centre < 1 / 3 ? "left" : centre > 2 / 3 ? "right" : "ahead";
}

// ------------------------------------------------------------------ store
// The newest packet per phone (LiveKit identity), fed by the LiveKit room on the Live page
// and, in the end-to-end tests, by a test hook.

const latest = new Map<string, Received>();
const listeners = new Set<() => void>();

export function pushDetections(identity: string, raw: unknown): void {
  const packet = parsePacket(raw);
  if (!packet) return;
  latest.set(identity, { packet, at: performance.now() });
  listeners.forEach((l) => l());
}

function subscribe(listener: () => void) {
  listeners.add(listener);
  return () => {
    listeners.delete(listener);
  };
}

/** The newest packet from one phone (null until one arrives). */
export function useDetections(identity: string | null | undefined): Received | null {
  return useSyncExternalStore(
    subscribe,
    () => (identity ? (latest.get(identity) ?? null) : null),
    () => null,
  );
}

// ------------------------------------------------------------------ Claude's verified labels
// The server's live verifier (`blinder verify`, docs/API.md "Claude's verified labels") sends,
// about every 2 s per phone, what Claude says each box really is, plus objects no box covers.

/** One item of a "verified" packet. `was` is the phone's id for the box Claude judged, or null
 * for an object Claude found that the phone did not box. */
export interface VerifiedItem {
  box: Box;
  label: string;
  conf: number;
  was: string | null;
  src?: DetectionItem["src"] | null;
  /** Whether the phone's name was right; null for missed objects. */
  correct?: boolean | null;
}

export interface VerifiedPacket {
  /** The `t` of the detections packet Claude checked. */
  t: number;
  /** The phone (LiveKit identity) whose boxes these are. */
  phone: string;
  model?: string;
  items: VerifiedItem[];
}

export interface ReceivedVerified {
  packet: VerifiedPacket;
  /** performance.now() when it arrived. */
  at: number;
}

export function parseVerified(raw: unknown): VerifiedPacket | null {
  if (!raw || typeof raw !== "object") return null;
  const packet = raw as VerifiedPacket;
  if (typeof packet.phone !== "string" || !Array.isArray(packet.items)) return null;
  const items = packet.items.filter(
    (i): i is VerifiedItem =>
      Boolean(i) &&
      typeof i.label === "string" &&
      i.label.length > 0 &&
      Array.isArray(i.box) &&
      i.box.length === 4 &&
      (i.was === null || typeof i.was === "string"),
  );
  return { t: Number(packet.t) || 0, phone: packet.phone, model: packet.model, items };
}

/** Overlap of two normalized boxes (intersection over union), 0..1. */
export function iou(a: Box, b: Box): number {
  const w = Math.min(a[2], b[2]) - Math.max(a[0], b[0]);
  const h = Math.min(a[3], b[3]) - Math.max(a[1], b[1]);
  if (w <= 0 || h <= 0) return 0;
  const shared = w * h;
  const union = (a[2] - a[0]) * (a[3] - a[1]) + (b[2] - b[0]) * (b[3] - b[1]) - shared;
  return union > 0 ? shared / union : 0;
}

const latestVerified = new Map<string, ReceivedVerified>();
const verifiedListeners = new Set<() => void>();

/** A "verified" packet; it names its phone itself (the verifier is a hidden participant). */
export function pushVerified(raw: unknown): void {
  const packet = parseVerified(raw);
  if (!packet) return;
  latestVerified.set(packet.phone, { packet, at: performance.now() });
  verifiedListeners.forEach((l) => l());
}

/** Claude's newest verdict on one phone's boxes (null until one arrives). */
export function useVerified(identity: string | null | undefined): ReceivedVerified | null {
  return useSyncExternalStore(
    (l) => {
      verifiedListeners.add(l);
      return () => {
        verifiedListeners.delete(l);
      };
    },
    () => (identity ? (latestVerified.get(identity) ?? null) : null),
    () => null,
  );
}

declare global {
  interface Window {
    /** End-to-end tests only (NEXT_PUBLIC_TEST_HOOKS=1): inject a packet without LiveKit. */
    __blinderTest?: {
      detections: (identity: string, packet: unknown) => void;
      verified: (packet: unknown) => void;
    };
  }
}

if (typeof window !== "undefined" && process.env.NEXT_PUBLIC_TEST_HOOKS === "1") {
  window.__blinderTest = { detections: pushDetections, verified: pushVerified };
}

// ------------------------------------------------------------------ name language
// Which language the dashboard names items in (EN by default), remembered in the browser.

const LANG_KEY = "blinder.itemNames";
let nameLang: Language | undefined;
const langListeners = new Set<() => void>();

function readLang(): Language {
  if (nameLang === undefined) {
    try {
      const stored = window.localStorage.getItem(LANG_KEY);
      nameLang = stored === "fr" || stored === "ar" ? stored : "en";
    } catch {
      nameLang = "en";
    }
  }
  return nameLang;
}

export function setItemNameLanguage(lang: Language): void {
  nameLang = lang;
  try {
    window.localStorage.setItem(LANG_KEY, lang);
  } catch {
    // not remembered; still applied
  }
  langListeners.forEach((l) => l());
}

export function useItemNameLanguage(): Language {
  return useSyncExternalStore(
    (l) => {
      langListeners.add(l);
      return () => {
        langListeners.delete(l);
      };
    },
    readLang,
    () => "en",
  );
}
