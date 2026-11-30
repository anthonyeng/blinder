"use client";

import { useEffect, useRef } from "react";
import {
  itemName,
  opacityAt,
  useDetections,
  useItemNameLanguage,
  type DetectionItem,
  type Received,
} from "@/lib/detections";
import type { Box, Language } from "@/lib/types";

/** Calm, distinct colours that read on top of video; an item keeps its colour. */
const PALETTE = ["#7cc4b5", "#e0b46a", "#9fb4e8", "#d99a8f", "#a9cf8e", "#c7a3d9", "#e3d27a", "#8fc9e3"];

function colourFor(id: string): string {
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

/** One object followed across packets, eased between them. */
interface Track {
  item: DetectionItem;
  target: Box;
  shown: Box;
  born: number;
  /** performance.now() when it vanished from the packets; null while present. */
  gone: number | null;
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
 * `object-fit: contain`, so they line up with the picture. YOLO boxes are solid, MobileCLIP
 * regions dashed, signs Apple Vision read show their text. Each box glides between packets at
 * the screen's frame rate; everything fades out about a second after the last packet.
 */
export function DetectionsOverlay({ identity }: { identity: string | null }) {
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const received = useDetections(identity);
  const lang = useItemNameLanguage();
  const tracksRef = useRef<Track[]>([]);
  const receivedRef = useRef<Received | null>(null);
  const langRef = useRef<Language>(lang);
  const kickRef = useRef<() => void>(() => undefined);

  // A different phone: start over.
  useEffect(() => {
    tracksRef.current = [];
  }, [identity]);

  // A new packet: move the targets, then make sure the drawing loop runs.
  useEffect(() => {
    receivedRef.current = received;
    if (received) tracksRef.current = updateTracks(tracksRef.current, received, performance.now());
    kickRef.current();
  }, [received]);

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
        const colour = colourFor(t.item.id);
        ctx.globalAlpha = alpha;
        ctx.strokeStyle = colour;
        ctx.lineWidth = 2;
        ctx.setLineDash(t.item.src === "clip" ? [7, 5] : []);
        ctx.strokeRect(x, y, w, h);
        ctx.setLineDash([]);

        const label = t.item.text
          ? `“${t.item.text}”`
          : `${itemName(t.item.id, langRef.current)} ${Math.round(t.item.conf * 100)}%`;
        if (t.gone === null) labels.push(label);
        const textWidth = ctx.measureText(label).width;
        const labelY = y >= 20 ? y - 20 : y + 2;
        ctx.fillStyle = "rgba(10, 12, 14, 0.72)";
        ctx.fillRect(x, labelY, textWidth + 10, 18);
        ctx.fillStyle = colour;
        ctx.fillText(label, x + 5, labelY + 2);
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
