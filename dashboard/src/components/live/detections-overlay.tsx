"use client";

import { useEffect, useRef } from "react";
import {
  itemName,
  opacityAt,
  useDetections,
  useItemNameLanguage,
  type DetectionItem,
} from "@/lib/detections";

/** Calm, distinct colours that read on top of video; an item keeps its colour. */
const PALETTE = ["#7cc4b5", "#e0b46a", "#9fb4e8", "#d99a8f", "#a9cf8e", "#c7a3d9", "#e3d27a", "#8fc9e3"];

function colourFor(id: string): string {
  let h = 0;
  for (let i = 0; i < id.length; i++) h = (h * 31 + id.charCodeAt(i)) | 0;
  return PALETTE[Math.abs(h) % PALETTE.length];
}

/** Portrait phone video until the real size is known. */
const FALLBACK_ASPECT = 9 / 16;

/**
 * The phone's boxes (LiveKit topic "detections") drawn over the live video. The canvas covers
 * the whole panel; boxes are placed inside the rectangle the video actually occupies with
 * `object-fit: contain`, so they line up with the picture. YOLO boxes are solid, MobileCLIP
 * regions dashed. Boxes fade out about a second after the last packet.
 */
export function DetectionsOverlay({ identity }: { identity: string | null }) {
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const received = useDetections(identity);
  const lang = useItemNameLanguage();

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    let frame = 0;

    const draw = () => {
      frame = 0;
      const parent = canvas.parentElement;
      const ctx = canvas.getContext("2d");
      if (!parent || !ctx) return;
      const width = parent.clientWidth;
      const height = parent.clientHeight;
      const dpr = window.devicePixelRatio || 1;
      if (canvas.width !== Math.round(width * dpr) || canvas.height !== Math.round(height * dpr)) {
        canvas.width = Math.round(width * dpr);
        canvas.height = Math.round(height * dpr);
      }
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
      ctx.clearRect(0, 0, width, height);

      const alpha = received ? opacityAt(received, performance.now()) : 0;
      const boxed: DetectionItem[] =
        received && alpha > 0 ? received.packet.items.filter((i) => i.box !== null) : [];

      // Where the video picture sits inside the panel (object-fit: contain).
      const video = parent.querySelector("video");
      const aspect = video && video.videoWidth > 0 ? video.videoWidth / video.videoHeight : FALLBACK_ASPECT;
      const fitWidth = Math.min(width, height * aspect);
      const fitHeight = fitWidth / aspect;
      const left = (width - fitWidth) / 2;
      const top = (height - fitHeight) / 2;

      ctx.globalAlpha = alpha;
      ctx.font = `600 13px ${getComputedStyle(canvas).fontFamily || "system-ui, sans-serif"}`;
      ctx.textBaseline = "top";
      const labels: string[] = [];
      for (const item of boxed) {
        const [x1, y1, x2, y2] = item.box!;
        const x = left + x1 * fitWidth;
        const y = top + y1 * fitHeight;
        const w = Math.max(0, x2 - x1) * fitWidth;
        const h = Math.max(0, y2 - y1) * fitHeight;
        const colour = colourFor(item.id);
        ctx.strokeStyle = colour;
        ctx.lineWidth = 2;
        ctx.setLineDash(item.src === "clip" ? [7, 5] : []);
        ctx.strokeRect(x, y, w, h);
        ctx.setLineDash([]);

        const label = item.text
          ? `“${item.text}”`
          : `${itemName(item.id, lang)} ${Math.round(item.conf * 100)}%`;
        labels.push(label);
        const textWidth = ctx.measureText(label).width;
        const labelY = y >= 20 ? y - 20 : y + 2;
        ctx.fillStyle = "rgba(10, 12, 14, 0.72)";
        ctx.fillRect(x, labelY, textWidth + 10, 18);
        ctx.fillStyle = colour;
        ctx.fillText(label, x + 5, labelY + 2);
      }
      ctx.globalAlpha = 1;
      // What is drawn, for the end-to-end tests (a canvas has no DOM to look at).
      canvas.dataset.boxes = String(labels.length);
      canvas.dataset.labels = labels.join("|");

      if (alpha > 0) frame = requestAnimationFrame(draw); // keep fading until gone
    };

    draw();
    const resize = new ResizeObserver(() => {
      if (!frame) frame = requestAnimationFrame(draw);
    });
    if (canvas.parentElement) resize.observe(canvas.parentElement);
    return () => {
      if (frame) cancelAnimationFrame(frame);
      resize.disconnect();
    };
  }, [received, lang]);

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
