"use client";

import { useEffect, useRef } from "react";
import {
  FADE_MS,
  iou,
  itemName,
  opacityAt,
  useDetections,
  useItemNameLanguage,
  useVerified,
  type DetectionItem,
  type Received,
  type ReceivedVerified,
  type VerifiedItem,
} from "@/lib/detections";
import type { Box, Language } from "@/lib/types";

/** Calm, distinct colours that read on top of video; an item keeps its colour. */
const PALETTE = ["#7cc4b5", "#e0b46a", "#9fb4e8", "#d99a8f", "#a9cf8e", "#c7a3d9", "#e3d27a", "#8fc9e3"];

/** YOLOE-Blinder's open-vocabulary boxes are orange, as on the phone's own overlay. */
const OPEN_COLOUR = "#ff9f43";
/** Objects Claude found that the phone did not box: dashed, in this colour. */
const CLAUDE_COLOUR = "#f4f1ea";

function colourFor(item: DetectionItem): string {
  if (item.src === "open") return OPEN_COLOUR;
  const id = item.id;
  let h = 0;
  for (let i = 0; i < id.length; i++) h = (h * 31 + id.charCodeAt(i)) | 0;
  return PALETTE[Math.abs(h) % PALETTE.length];
}

/** Portrait phone video until the real size is known. */
const FALLBACK_ASPECT = 9 / 16;
/** How fast a box glides to its newest position (time constant, ms): packets come ~5 times a
 * second, the video 30, so without this the boxes would jump every 200 ms. */
const GLIDE_MS = 70;
/** New boxes fade in, lost ones fade out, this fast (ms). */
const APPEAR_MS = 120;
/** A box this far from every box of the same kind in the last packet is a new object. */
const MATCH_DISTANCE = 0.25;
/** Claude's label stays on a box this long after its verdict (the verifier looks every ~2 s). */
const VERIFIED_MS = 6000;
/** Claude's missed objects are drawn this long, then fade like the boxes. */
const MISSED_MS = 4000;
/** A verdict belongs to a drawn box of the same id that overlaps its box at least this much. */
const VERIFIED_IOU = 0.5;

/** One object followed across packets, eased between them. */
interface Track {
  item: DetectionItem;
  target: Box;
  shown: Box;
  born: number;
  /** performance.now() when it vanished from the packets; null while present. */
  gone: number | null;
  /** Claude's verdict on this object (from the "verified" packets), and when it came. */
  verified?: { label: string; correct: boolean; at: number };
}

/** Put Claude's verdicts on the drawn boxes they are about: same phone id, overlapping box. The
 * label then travels with the box as it is tracked. Returns the objects no box covered. */
function applyVerified(tracks: Track[], received: ReceivedVerified, now: number): VerifiedItem[] {
  const missed: VerifiedItem[] = [];
  for (const v of received.packet.items) {
    if (v.was === null) {
      missed.push(v);
      continue;
    }
    let best: Track | null = null;
    let bestOverlap = VERIFIED_IOU;
    for (const t of tracks) {
      if (t.gone !== null || t.item.id !== v.was) continue;
      const overlap = iou(t.target, v.box);
      if (overlap >= bestOverlap) {
        best = t;
        bestOverlap = overlap;
      }
    }
    if (best) best.verified = { label: v.label, correct: v.correct === true, at: now };
  }
  return missed;
}

function centre(b: Box): [number, number] {
  return [(b[0] + b[2]) / 2, (b[1] + b[3]) / 2];
}

/** Follow each boxed item of the new packet from the nearest box of the same kind before. */
function updateTracks(tracks: Track[], received: Received, now: number): Track[] {
  const items = received.packet.items.filter((i) => i.box !== null);
  const free = new Set(tracks.filter((t) => t.gone === null));
  const next: Track[] = [];
  for (const item of items) {
    const box = item.box!;
    const [cx, cy] = centre(box);
    let best: Track | null = null;
    let bestDistance = MATCH_DISTANCE;
    for (const t of free) {
      if (t.item.id !== item.id || t.item.src !== item.src) continue;
      const [tx, ty] = centre(t.target);
      const d = Math.hypot(cx - tx, cy - ty);
      if (d < bestDistance) {
        best = t;
        bestDistance = d;
      }
    }
    if (best) {
      free.delete(best);
      next.push({ ...best, item, target: box });
    } else {
      next.push({ item, target: box, shown: box, born: now, gone: null });
    }
  }
  // Objects no longer seen fade out from where they were; already-fading ones keep fading.
  for (const t of tracks) {
    if (free.has(t)) next.push({ ...t, gone: now });
    else if (t.gone !== null && now - t.gone < APPEAR_MS) next.push(t);
  }
  return next;
}

/**
 * The phone's boxes (LiveKit topic "detections") drawn over the live video. The canvas covers
 * the whole panel; boxes are placed inside the rectangle the video actually occupies with
 * `object-fit: contain`, so they line up with the picture. YOLO boxes are solid, YOLOE ("open")
 * boxes orange, signs Apple Vision read show their text. Each box glides between packets at
 * the screen's frame rate; everything fades out about a second after the last packet.
 * Claude's live verifier (topic "verified") relabels the boxes it checked ("wallet ✓") and adds
 * dashed boxes for objects the phone missed.
 */
export function DetectionsOverlay({ identity }: { identity: string | null }) {
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const received = useDetections(identity);
  const verified = useVerified(identity);
  const lang = useItemNameLanguage();
  const tracksRef = useRef<Track[]>([]);
  const missedRef = useRef<{ items: VerifiedItem[]; at: number } | null>(null);
  const receivedRef = useRef<Received | null>(null);
  const langRef = useRef<Language>(lang);
  const kickRef = useRef<() => void>(() => undefined);

  // A different phone: start over.
  useEffect(() => {
    tracksRef.current = [];
    missedRef.current = null;
  }, [identity]);

  // A new packet: move the targets, then make sure the drawing loop runs.
  useEffect(() => {
    receivedRef.current = received;
    if (received) tracksRef.current = updateTracks(tracksRef.current, received, performance.now());
    kickRef.current();
  }, [received]);

  // Claude's verdict: relabel the boxes it is about, remember what it found unboxed.
  useEffect(() => {
    if (!verified) return;
    const now = performance.now();
    missedRef.current = { items: applyVerified(tracksRef.current, verified, now), at: now };
    kickRef.current();
  }, [verified]);

  useEffect(() => {
    langRef.current = lang;
    kickRef.current();
  }, [lang]);

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    const ctx = canvas.getContext("2d");
    if (!ctx) return;
    let frame = 0;
    let last = performance.now();
    const font = `600 13px ${getComputedStyle(canvas).fontFamily || "system-ui, sans-serif"}`;

    const draw = (now: number) => {
      frame = 0;
      const parent = canvas.parentElement;
      if (!parent) return;
      const width = parent.clientWidth;
      const height = parent.clientHeight;
      const dpr = window.devicePixelRatio || 1;
      if (canvas.width !== Math.round(width * dpr) || canvas.height !== Math.round(height * dpr)) {
        canvas.width = Math.round(width * dpr);
        canvas.height = Math.round(height * dpr);
      }
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
      ctx.clearRect(0, 0, width, height);

      const dt = Math.min(100, Math.max(0, now - last));
      last = now;
      const ease = 1 - Math.exp(-dt / GLIDE_MS);
      const received = receivedRef.current;
      const overall = received ? opacityAt(received, now) : 0;

      // Where the video picture sits inside the panel (object-fit: contain).
      const video = parent.querySelector("video");
      const aspect = video && video.videoWidth > 0 ? video.videoWidth / video.videoHeight : FALLBACK_ASPECT;
      const fitWidth = Math.min(width, height * aspect);
      const fitHeight = fitWidth / aspect;
      const left = (width - fitWidth) / 2;
      const top = (height - fitHeight) / 2;

      ctx.font = font;
      ctx.textBaseline = "top";
      const labels: string[] = [];
      let moving = false;
      tracksRef.current = tracksRef.current.filter((t) => t.gone === null || now - t.gone < APPEAR_MS);
      for (const t of tracksRef.current) {
        // Glide towards the newest position.
        t.shown = t.shown.map((v, k) => v + (t.target[k] - v) * ease) as Box;
        if (t.shown.some((v, k) => Math.abs(v - t.target[k]) > 0.0005)) moving = true;

        const appear = Math.min(1, (now - t.born) / APPEAR_MS);
        const vanish = t.gone === null ? 1 : Math.max(0, 1 - (now - t.gone) / APPEAR_MS);
        const alpha = overall * appear * vanish;
        if (alpha <= 0) continue;
        if (appear < 1 || vanish < 1) moving = true;

        const [x1, y1, x2, y2] = t.shown;
        const x = left + x1 * fitWidth;
        const y = top + y1 * fitHeight;
        const w = Math.max(0, x2 - x1) * fitWidth;
        const h = Math.max(0, y2 - y1) * fitHeight;
        const colour = colourFor(t.item);
        ctx.globalAlpha = alpha;
        ctx.strokeStyle = colour;
        ctx.lineWidth = 2;
        ctx.setLineDash(t.item.src === "clip" ? [7, 5] : []);
        ctx.strokeRect(x, y, w, h);
        ctx.setLineDash([]);

        // Claude's verdict, while fresh: its own word when the phone's name was wrong
        // ("wallet ✓" on a box the phone called "phone"), the phone's name when it was right.
        const check = t.verified && now - t.verified.at < VERIFIED_MS ? t.verified : null;
        const label = t.item.text
          ? `“${t.item.text}”`
          : check
            ? check.correct
              ? `${itemName(t.item.id, langRef.current)} ✓`
              : check.label === "nothing"
                ? `${itemName(t.item.id, langRef.current)} ?` // Claude sees no clear object there
                : `${check.label} ✓`
            : `${itemName(t.item.id, langRef.current)} ${Math.round(t.item.conf * 100)}%`;
        if (t.gone === null) labels.push(label);
        const textWidth = ctx.measureText(label).width;
        const labelY = y >= 20 ? y - 20 : y + 2;
        ctx.fillStyle = "rgba(10, 12, 14, 0.72)";
        ctx.fillRect(x, labelY, textWidth + 10, 18);
        ctx.fillStyle = colour;
        ctx.fillText(label, x + 5, labelY + 2);
      }
      // Objects Claude found that the phone did not box: dashed, where Claude saw them.
      const missed = missedRef.current;
      const missedAge = missed ? now - missed.at : Infinity;
      const missedAlpha =
        overall * (missedAge <= MISSED_MS ? 1 : Math.max(0, 1 - (missedAge - MISSED_MS) / FADE_MS));
      if (missed && missedAlpha > 0) {
        for (const m of missed.items) {
          const [x1, y1, x2, y2] = m.box;
          const x = left + x1 * fitWidth;
          const y = top + y1 * fitHeight;
          ctx.globalAlpha = missedAlpha;
          ctx.strokeStyle = CLAUDE_COLOUR;
          ctx.lineWidth = 2;
          ctx.setLineDash([6, 4]);
          ctx.strokeRect(x, y, Math.max(0, x2 - x1) * fitWidth, Math.max(0, y2 - y1) * fitHeight);
          ctx.setLineDash([]);
          const label = `${m.label} ✓`;
          labels.push(label);
          const textWidth = ctx.measureText(label).width;
          const labelY = y >= 20 ? y - 20 : y + 2;
          ctx.fillStyle = "rgba(10, 12, 14, 0.72)";
          ctx.fillRect(x, labelY, textWidth + 10, 18);
          ctx.fillStyle = CLAUDE_COLOUR;
          ctx.fillText(label, x + 5, labelY + 2);
        }
        if (missedAlpha < 1) moving = true;
      }
      ctx.globalAlpha = 1;
      // What is drawn, for the end-to-end tests (a canvas has no DOM to look at).
      canvas.dataset.boxes = String(overall > 0 ? labels.length : 0);
      canvas.dataset.labels = overall > 0 ? labels.join("|") : "";
      // Where the first box is drawn right now (normalised x1), to test the gliding.
      const first = tracksRef.current.find((t) => t.gone === null);
      canvas.dataset.firstX = first && overall > 0 ? first.shown[0].toFixed(3) : "";

      // Keep drawing while a box moves, appears, vanishes or the whole overlay fades.
      if (moving || (overall > 0 && overall < 1) || (received && now - received.at < 1600)) {
        frame = requestAnimationFrame(draw);
      }
    };

    const kick = () => {
      if (!frame) {
        last = performance.now();
        frame = requestAnimationFrame(draw);
      }
    };
    kickRef.current = kick;
    kick();
    const resize = new ResizeObserver(kick);
    if (canvas.parentElement) resize.observe(canvas.parentElement);
    return () => {
      kickRef.current = () => undefined;
      if (frame) cancelAnimationFrame(frame);
      resize.disconnect();
    };
  }, []);

  return (
    <canvas
      ref={canvasRef}
      className="pointer-events-none absolute inset-0 size-full"
      aria-hidden="true"
      data-testid="detections-overlay"
      data-boxes="0"
    />
  );
}
