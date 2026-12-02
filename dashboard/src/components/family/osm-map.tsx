"use client";

// A small OpenStreetMap map, written here on purpose (no map package): raster tiles from
// tile.openstreetmap.org in Web Mercator, drag to pan, wheel / buttons / keys to zoom, click to pick
// a point, and an SVG overlay for circles (in metres) and a trail. Whole zoom levels only, so the
// tiles stay sharp. The attribution is required by the OpenStreetMap tile policy.

import { MinusIcon, PlusIcon } from "lucide-react";
import {
  useCallback,
  useEffect,
  useRef,
  useState,
  type KeyboardEvent,
  type PointerEvent,
  type ReactNode,
} from "react";
import { cn } from "@/lib/utils";

const TILE = 256;
export const MIN_ZOOM = 3;
export const MAX_ZOOM = 19;
const DRAG_SLOP_PX = 5;

export interface LatLng {
  lat: number;
  lng: number;
}

export interface MapCircle extends LatLng {
  id: string;
  radiusM: number;
  /** Stroke and fill colour (CSS). */
  color: string;
  label?: string;
  dashed?: boolean;
}

export interface MapMarker extends LatLng {
  id: string;
  kind: "person" | "pin";
  label?: string;
}

export interface MapView extends LatLng {
  zoom: number;
}

// ---------------------------------------------------------------- Web Mercator
function worldSize(zoom: number): number {
  return TILE * 2 ** zoom;
}

export function project(p: LatLng, zoom: number): { x: number; y: number } {
  const size = worldSize(zoom);
  const lat = Math.max(-85.05112878, Math.min(85.05112878, p.lat));
  const sin = Math.sin((lat * Math.PI) / 180);
  return {
    x: ((p.lng + 180) / 360) * size,
    y: (0.5 - Math.log((1 + sin) / (1 - sin)) / (4 * Math.PI)) * size,
  };
}

export function unproject(x: number, y: number, zoom: number): LatLng {
  const size = worldSize(zoom);
  const lng = (x / size) * 360 - 180;
  const n = Math.PI - (2 * Math.PI * y) / size;
  const lat = (180 / Math.PI) * Math.atan(0.5 * (Math.exp(n) - Math.exp(-n)));
  return { lat, lng: ((((lng + 180) % 360) + 360) % 360) - 180 };
}

/** Metres covered by one screen pixel at this latitude and zoom. */
export function metresPerPixel(lat: number, zoom: number): number {
  return (156543.03392 * Math.cos((lat * Math.PI) / 180)) / 2 ** zoom;
}

/** The highest zoom at which all `points` (plus a margin) fit in a box of `width` × `height`. */
export function fitZoom(points: LatLng[], width: number, height: number, max = 17): number {
  if (points.length < 2 || width <= 0 || height <= 0) return max;
  for (let z = max; z > MIN_ZOOM; z--) {
    const xy = points.map((p) => project(p, z));
    const w = Math.max(...xy.map((p) => p.x)) - Math.min(...xy.map((p) => p.x));
    const h = Math.max(...xy.map((p) => p.y)) - Math.min(...xy.map((p) => p.y));
    if (w <= width * 0.8 && h <= height * 0.8) return z;
  }
  return MIN_ZOOM;
}

function clampZoom(z: number): number {
  return Math.max(MIN_ZOOM, Math.min(MAX_ZOOM, Math.round(z)));
}

// ---------------------------------------------------------------- the map
export function OsmMap({
  view,
  onViewChange,
  circles = [],
  markers = [],
  trail = [],
  onPick,
  label,
  className,
  children,
}: {
  view: MapView;
  onViewChange: (view: MapView) => void;
  circles?: MapCircle[];
  markers?: MapMarker[];
  trail?: LatLng[];
  /** A click (not a drag) on the map: the point under the pointer. */
  onPick?: (point: LatLng) => void;
  /** The accessible name of the map region. */
  label: string;
  className?: string;
  children?: ReactNode;
}) {
  const box = useRef<HTMLDivElement>(null);
  const [size, setSize] = useState({ w: 0, h: 0 });
  const drag = useRef<{ id: number; x: number; y: number; cx: number; cy: number; moved: boolean } | null>(
    null,
  );
  const viewRef = useRef(view);
  useEffect(() => {
    viewRef.current = view;
  }, [view]);

  useEffect(() => {
    const el = box.current;
    if (!el) return;
    const measure = () => setSize({ w: el.clientWidth, h: el.clientHeight });
    measure();
    const ro = new ResizeObserver(measure);
    ro.observe(el);
    return () => ro.disconnect();
  }, []);

  const zoomAround = useCallback(
    (delta: number, px?: number, py?: number) => {
      const v = viewRef.current;
      const z = clampZoom(v.zoom + delta);
      if (z === v.zoom) return;
      const el = box.current;
      const w = el?.clientWidth ?? 0;
      const h = el?.clientHeight ?? 0;
      // Keep the point under the pointer where it is (or the centre, from the buttons).
      const ox = (px ?? w / 2) - w / 2;
      const oy = (py ?? h / 2) - h / 2;
      const c = project(v, v.zoom);
      const under = unproject(c.x + ox, c.y + oy, v.zoom);
      const u = project(under, z);
      const next = unproject(u.x - ox, u.y - oy, z);
      onViewChange({ ...next, zoom: z });
    },
    [onViewChange],
  );

  // Wheel zoom needs a non-passive listener to keep the page from scrolling.
  useEffect(() => {
    const el = box.current;
    if (!el) return;
    let acc = 0;
    let last = 0;
    const onWheel = (e: WheelEvent) => {
      e.preventDefault();
      acc += e.deltaY;
      const now = performance.now();
      if (Math.abs(acc) < 60 || now - last < 180) return;
      last = now;
      const rect = el.getBoundingClientRect();
      zoomAround(acc < 0 ? 1 : -1, e.clientX - rect.left, e.clientY - rect.top);
      acc = 0;
    };
    el.addEventListener("wheel", onWheel, { passive: false });
    return () => el.removeEventListener("wheel", onWheel);
  }, [zoomAround]);

  const center = project(view, view.zoom);
  const left = center.x - size.w / 2;
  const top = center.y - size.h / 2;
  const toScreen = (p: LatLng) => {
    const q = project(p, view.zoom);
    return { x: q.x - left, y: q.y - top };
  };

  // Tiles covering the box
  const tiles: { key: string; src: string; x: number; y: number }[] = [];
  if (size.w > 0) {
    const n = 2 ** view.zoom;
    const x0 = Math.floor(left / TILE);
    const x1 = Math.floor((left + size.w) / TILE);
    const y0 = Math.max(0, Math.floor(top / TILE));
    const y1 = Math.min(n - 1, Math.floor((top + size.h) / TILE));
    for (let ty = y0; ty <= y1; ty++) {
      for (let tx = x0; tx <= x1; tx++) {
        const wx = ((tx % n) + n) % n;
        tiles.push({
          key: `${view.zoom}/${tx}/${ty}`,
          src: `https://tile.openstreetmap.org/${view.zoom}/${wx}/${ty}.png`,
          x: tx * TILE - left,
          y: ty * TILE - top,
        });
      }
    }
  }

  function onPointerDown(e: PointerEvent<HTMLDivElement>) {
    if (e.button !== 0 || drag.current) return;
    const c = project(view, view.zoom);
    drag.current = { id: e.pointerId, x: e.clientX, y: e.clientY, cx: c.x, cy: c.y, moved: false };
  }

  function onPointerMove(e: PointerEvent<HTMLDivElement>) {
    const d = drag.current;
    if (!d || d.id !== e.pointerId) return;
    const dx = e.clientX - d.x;
    const dy = e.clientY - d.y;
    if (!d.moved && Math.hypot(dx, dy) < DRAG_SLOP_PX) return;
    if (!d.moved) {
      d.moved = true;
      e.currentTarget.setPointerCapture(e.pointerId);
    }
    onViewChange({ ...unproject(d.cx - dx, d.cy - dy, view.zoom), zoom: view.zoom });
  }

  function onPointerUp(e: PointerEvent<HTMLDivElement>) {
    const d = drag.current;
    if (!d || d.id !== e.pointerId) return;
    drag.current = null;
    if (d.moved || !onPick) return;
    // Clicks on the zoom buttons, labels or attribution are not map picks.
    if ((e.target as HTMLElement).closest("[data-map-control]")) return;
    const rect = e.currentTarget.getBoundingClientRect();
    onPick(unproject(left + e.clientX - rect.left, top + e.clientY - rect.top, view.zoom));
  }

  function onKeyDown(e: KeyboardEvent<HTMLDivElement>) {
    const step = 96;
    const c = project(view, view.zoom);
    const pan = (dx: number, dy: number) =>
      onViewChange({ ...unproject(c.x + dx, c.y + dy, view.zoom), zoom: view.zoom });
    if (e.key === "ArrowLeft") pan(-step, 0);
    else if (e.key === "ArrowRight") pan(step, 0);
    else if (e.key === "ArrowUp") pan(0, -step);
    else if (e.key === "ArrowDown") pan(0, step);
    else if (e.key === "+" || e.key === "=") zoomAround(1);
    else if (e.key === "-" || e.key === "_") zoomAround(-1);
    else return;
    e.preventDefault();
  }

  const mpp = metresPerPixel(view.lat, view.zoom);
  const trailPath = trail
    .map((p, i) => {
      const s = toScreen(p);
      return `${i ? "L" : "M"}${s.x.toFixed(1)} ${s.y.toFixed(1)}`;
    })
    .join(" ");

  return (
    <div
      ref={box}
      role="application"
      aria-label={label}
      aria-roledescription="map"
      tabIndex={0}
      onPointerDown={onPointerDown}
      onPointerMove={onPointerMove}
      onPointerUp={onPointerUp}
      onPointerCancel={() => (drag.current = null)}
      onKeyDown={onKeyDown}
      className={cn(
        "relative touch-none overflow-hidden bg-[#e9e5dc] outline-none select-none focus-visible:ring-2 focus-visible:ring-primary dark:bg-[#2b2b2d]",
        onPick ? "cursor-crosshair active:cursor-grabbing" : "cursor-grab active:cursor-grabbing",
        className,
      )}
    >
      <div className="absolute inset-0 dark:brightness-[0.78] dark:contrast-[1.05] dark:saturate-[0.85]">
        {tiles.map((t) => (
          // eslint-disable-next-line @next/next/no-img-element -- OpenStreetMap raster tiles, not our assets
          <img
            key={t.key}
            src={t.src}
            alt=""
            draggable={false}
            width={TILE}
            height={TILE}
            className="pointer-events-none absolute max-w-none"
            style={{ left: t.x, top: t.y, width: TILE, height: TILE }}
          />
        ))}
      </div>

      <svg className="pointer-events-none absolute inset-0 size-full" aria-hidden="true">
        {trailPath && (
          <path
            d={trailPath}
            fill="none"
            stroke="#0071e3"
            strokeOpacity={0.55}
            strokeWidth={4}
            strokeLinecap="round"
            strokeLinejoin="round"
          />
        )}
        {circles.map((c) => {
          const s = toScreen(c);
          const r = Math.max(4, c.radiusM / metresPerPixel(c.lat, view.zoom));
          return (
            <circle
              key={c.id}
              cx={s.x}
              cy={s.y}
              r={r}
              fill={c.color}
              fillOpacity={0.14}
              stroke={c.color}
              strokeOpacity={0.85}
              strokeWidth={2}
              strokeDasharray={c.dashed ? "6 5" : undefined}
            />
          );
        })}
      </svg>

      {circles
        .filter((c) => c.label)
        .map((c) => {
          const s = toScreen(c);
          return (
            <span
              key={`l-${c.id}`}
              data-map-control
              className="pointer-events-none absolute -translate-x-1/2 -translate-y-1/2 rounded-full bg-card/90 px-2 py-0.5 text-xs font-semibold whitespace-nowrap text-foreground shadow-card"
              style={{ left: s.x, top: s.y }}
            >
              {c.label}
            </span>
          );
        })}

      {markers.map((m) => {
        const s = toScreen(m);
        return m.kind === "person" ? (
          <span
            key={m.id}
            className="pointer-events-none absolute -translate-x-1/2 -translate-y-1/2"
            style={{ left: s.x, top: s.y }}
          >
            <span className="absolute inset-0 animate-ping rounded-full bg-[#0071e3]/40 motion-reduce:hidden" />
            <span className="relative block size-4 rounded-full border-[3px] border-white bg-[#0071e3] shadow-[0_1px_4px_rgb(0_0_0/0.35)]" />
            {m.label && <span className="sr-only">{m.label}</span>}
          </span>
        ) : (
          <span
            key={m.id}
            className="pointer-events-none absolute -translate-x-1/2 -translate-y-full"
            style={{ left: s.x, top: s.y }}
          >
            <svg width="26" height="34" viewBox="0 0 26 34" aria-hidden="true">
              <path
                d="M13 33s11-11.2 11-19.5C24 6.6 19.1 2 13 2S2 6.6 2 13.5C2 21.8 13 33 13 33Z"
                fill="#ff9500"
                stroke="white"
                strokeWidth="2"
              />
              <circle cx="13" cy="13.5" r="4" fill="white" />
            </svg>
            {m.label && <span className="sr-only">{m.label}</span>}
          </span>
        );
      })}

      {children}

      <div
        data-map-control
        className="absolute top-3 right-3 flex flex-col overflow-hidden rounded-xl bg-card/95 shadow-card ring-1 ring-black/[0.06] dark:ring-white/[0.08]"
      >
        <button
          type="button"
          aria-label="Zoom in"
          onPointerDown={(e) => e.stopPropagation()}
          onClick={() => zoomAround(1)}
          disabled={view.zoom >= MAX_ZOOM}
          className="grid size-9 place-items-center text-foreground hover:bg-secondary disabled:opacity-40"
        >
          <PlusIcon className="size-4" aria-hidden="true" />
        </button>
        <span className="h-px bg-border" />
        <button
          type="button"
          aria-label="Zoom out"
          onPointerDown={(e) => e.stopPropagation()}
          onClick={() => zoomAround(-1)}
          disabled={view.zoom <= MIN_ZOOM}
          className="grid size-9 place-items-center text-foreground hover:bg-secondary disabled:opacity-40"
        >
          <MinusIcon className="size-4" aria-hidden="true" />
        </button>
      </div>

      <ScaleBar metresPerPixel={mpp} />

      <div
        data-map-control
        onPointerDown={(e) => e.stopPropagation()}
        className="absolute right-0 bottom-0 rounded-tl-md bg-white/80 px-1.5 py-0.5 text-[0.6875rem] text-[#333] dark:bg-black/60 dark:text-white/80"
      >
        ©{" "}
        <a
          href="https://www.openstreetmap.org/copyright"
          target="_blank"
          rel="noreferrer"
          className="underline-offset-2 hover:underline"
        >
          OpenStreetMap contributors
        </a>
      </div>
    </div>
  );
}

/** A small scale bar (bottom left): a round distance about 80 px long. */
function ScaleBar({ metresPerPixel: mpp }: { metresPerPixel: number }) {
  const target = mpp * 80;
  const steps = [5, 10, 20, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000, 50000, 100000, 200000];
  const metres = steps.reduce((best, s) => (s <= target ? s : best), steps[0]);
  const px = metres / mpp;
  return (
    <div
      data-map-control
      aria-hidden="true"
      className="pointer-events-none absolute bottom-2 left-2 rounded-md bg-white/80 px-1.5 pt-0.5 pb-1 text-[0.6875rem] font-medium text-[#333] dark:bg-black/60 dark:text-white/80"
    >
      {metres >= 1000 ? `${metres / 1000} km` : `${metres} m`}
      <div className="mt-0.5 h-1 border-x-2 border-b-2 border-current" style={{ width: px }} />
    </div>
  );
}
