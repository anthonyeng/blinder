"use client";

import { useEffect, useState, type ReactNode } from "react";
import { accountLabel, pickPhone, useAccounts } from "@/lib/accounts";
import { ago, clock, mmss, num, secondsBetween } from "@/lib/format";
import type { Status } from "@/lib/types";
import { useNow } from "@/lib/use-now";
import { cn } from "@/lib/utils";
import { useLiveStatus } from "@/lib/ws";

/** Status arrives about every 2 s: 60 samples is the last two minutes. */
const HISTORY = 60;

interface Sample {
  sentFps: number | null;
  cameraFps: number | null;
  receivedFps: number | null;
  frames: number | null;
}

/** The last two minutes of a few readings, kept in the browser from the live status. */
function useHistory(status: Status | null, phoneIdentity: string | null): Sample[] {
  const [samples, setSamples] = useState<Sample[]>([]);
  useEffect(() => {
    if (!status) return;
    const phone = status.phones?.find((p) => p.identity === phoneIdentity);
    const sample: Sample = {
      sentFps: phone?.connected ? (phone.stats?.sent_fps ?? null) : null,
      cameraFps: phone?.connected ? (phone.stats?.camera_fps ?? null) : null,
      receivedFps: status.pipeline.received_fps ?? null,
      frames: status.storage.frames ?? null,
    };
    // One sample per status message; the history is display-only.
    // eslint-disable-next-line react-hooks/set-state-in-effect
    setSamples((s) => [...s, sample].slice(-HISTORY));
  }, [status, phoneIdentity]);
  return samples;
}

/** A small line of the last readings, scaled to their own range. Hidden from screen readers. */
function Sparkline({ values, className }: { values: (number | null)[]; className?: string }) {
  const known = values.filter((v): v is number => v != null).map((v) => ({ v }));
  if (known.length < 2) {
    return <div className={cn("h-9", className)} aria-hidden="true" />;
  }
  const max = Math.max(...known.map((p) => p.v));
  const min = Math.min(...known.map((p) => p.v));
  const span = max - min;
  const w = 120;
  const h = 32;
  // Spread what we have across the width; a steady reading sits in the middle.
  const x = (k: number) => (k / (known.length - 1)) * w;
  const y = (v: number) => (span === 0 ? h / 2 : h - 4 - ((v - min) / span) * (h - 9));
  const line = known.map((p, k) => `${k ? "L" : "M"}${x(k).toFixed(1)} ${y(p.v).toFixed(1)}`).join(" ");
  const area = `${line} L${w} ${h} L0 ${h} Z`;
  return (
    <svg
      viewBox={`0 0 ${w} ${h}`}
      preserveAspectRatio="none"
      className={cn("h-9 w-full", className)}
      aria-hidden="true"
    >
      <path d={area} className="fill-tactile/15" />
      <path
        d={line}
        fill="none"
        className="stroke-tactile-ink"
        strokeWidth={1.5}
        vectorEffect="non-scaling-stroke"
      />
    </svg>
  );
}

/** The share of the retention window the oldest stored frame has used, as a ring. */
function MemoryRing({ fill, label }: { fill: number; label: string }) {
  const r = 26;
  const c = 2 * Math.PI * r;
  return (
    <div className="relative size-[4.5rem] shrink-0">
      <svg viewBox="0 0 64 64" className="size-full -rotate-90" aria-hidden="true">
        <circle cx={32} cy={32} r={r} fill="none" className="stroke-track" strokeWidth={6} />
        <circle
          cx={32}
          cy={32}
          r={r}
          fill="none"
          className="stroke-tactile transition-[stroke-dashoffset] duration-1000 ease-linear"
          strokeWidth={6}
          strokeLinecap="round"
          strokeDasharray={c}
          strokeDashoffset={c * (1 - fill)}
        />
      </svg>
      <span className="tabular absolute inset-0 grid place-items-center font-mono text-[0.8rem] font-medium">
        {label}
      </span>
    </div>
  );
}

function Instrument({
  title,
  state,
  children,
  testId,
}: {
  title: string;
  state?: { tone: "ok" | "warn" | "off"; label: string };
  children: ReactNode;
  testId?: string;
}) {
  return (
    <section
      className="flex min-w-0 flex-col gap-3 rounded-2xl bg-card p-5 shadow-card"
      aria-label={title}
      data-testid={testId}
    >
      <div className="flex min-h-5 items-center justify-between gap-2">
        <h2 className="text-[1.0625rem] font-semibold tracking-[-0.01em]">{title}</h2>
        {state && (
          <span
            className={cn(
              "inline-flex items-center gap-1.5 rounded-full px-2 py-0.5 text-xs font-medium",
              state.tone === "ok" && "bg-ok/12 text-ok",
              state.tone === "warn" && "bg-warn/15 text-warn",
              state.tone === "off" && "bg-muted text-muted-foreground",
            )}
          >
            <span
              className={cn(
                "size-1.5 rounded-full",
                state.tone === "ok" ? "bg-ok" : state.tone === "warn" ? "bg-warn" : "bg-muted-foreground/60",
              )}
              aria-hidden="true"
            />
            {state.label}
          </span>
        )}
      </div>
      {children}
    </section>
  );
}

/** A big number with a label underneath. */
function Reading({
  value,
  unit,
  label,
  size = "lg",
}: {
  value: ReactNode;
  unit?: string;
  label: string;
  size?: "lg" | "md" | "sm";
}) {
  return (
    <div className="min-w-0">
      <p
        className={cn(
          "tabular leading-none font-semibold tracking-[-0.02em]",
          size === "lg" ? "text-[2rem]" : size === "md" ? "text-[1.6rem]" : "text-[1.15rem]",
        )}
      >
        {value}
        {unit && (
          <span className="ms-1 text-sm font-medium tracking-normal text-muted-foreground">{unit}</span>
        )}
      </p>
      <p className="mt-1.5 text-xs text-muted-foreground first-letter:uppercase">{label}</p>
    </div>
  );
}

function Line({ label, children }: { label: string; children: ReactNode }) {
  return (
    <div className="flex items-baseline justify-between gap-3 text-[0.82rem]">
      <dt className="text-muted-foreground">{label}</dt>
      <dd className="tabular min-w-0 text-end text-[0.82rem]">{children}</dd>
    </div>
  );
}

/** A heartbeat is late after 15 s, or after 45 s for cleanup, which only runs every 30 s. */
function workerAge(iso: string | null | undefined, now: number, lateAfter = 15): string {
  const s = secondsBetween(iso, now);
  if (s == null) return "—";
  return s < lateAfter ? "ok" : `${ago(iso, now)}`;
}

const GRID = "grid gap-4 md:grid-cols-2";

export function StatusPanel() {
  const status = useLiveStatus();
  const now = useNow();
  if (!status) {
    return (
      <div className={GRID} aria-busy="true">
        {["Phone", "Camera", "Pipeline", "Memory"].map((t) => (
          <Instrument key={t} title={t}>
            <div className="h-[8.5rem] animate-pulse rounded-lg bg-raised" />
            <p className="sr-only">Waiting for live status…</p>
          </Instrument>
        ))}
      </div>
    );
  }
  return <StatusGrid status={status} now={now} />;
}

function StatusGrid({ status, now }: { status: Status; now: number }) {
  const { pipeline, storage } = status;
  const { accountId, accountById } = useAccounts();
  const phones = status.phones ?? [];
  const phone = pickPhone(phones, accountId);
  const history = useHistory(status, phone?.identity ?? null);
  const connected = Boolean(phone?.connected);
  const stats = phone?.stats ?? {};
  const streaming = phones.filter((p) => p.connected).length;
  const owner = phone?.user_id ? accountById(phone.user_id) : undefined;
  const ownerLabel = !phone
    ? accountId
      ? "No phone streaming"
      : "—"
    : owner
      ? accountLabel(owner)
      : phone.user_id
        ? `Account ${phone.user_id.slice(0, 8)}`
        : "—";
  const oldest = secondsBetween(storage.oldest_at, now);
  const lag = pipeline.lag ?? {};
  const maxLag = Math.max(0, ...Object.values(lag).map((v) => v ?? 0));
  const retention = status.retention_seconds;
  const fill = oldest != null && retention ? Math.min(1, Math.max(0, oldest / retention)) : 0;

  return (
    <div className={GRID} data-testid="status-panel">
      <Instrument
        title="Phone"
        testId="status-phone"
        state={connected ? { tone: "ok", label: "Connected" } : { tone: "off", label: "Not connected" }}
      >
        <div className="flex items-end justify-between gap-3">
          <Reading value={now ? ago(phone?.last_frame_at, now) : "—"} label="last frame" size="md" />
          <Reading value={num(stats.sent_fps, 1)} unit="fps" label="uploading" size="sm" />
        </div>
        <Sparkline values={history.map((h) => h.sentFps)} />
        <dl className="space-y-1">
          <Line label="Account">
            <span className="block max-w-[11rem] truncate font-sans" title={ownerLabel}>
              {ownerLabel}
            </span>
          </Line>
          <Line label="Device">{phone?.identity ?? "—"}</Line>
          <Line label="Thermal">{stats.thermal ?? "—"}</Line>
          <Line label="Mode">{status.mode}</Line>
        </dl>
        {!accountId && streaming > 1 && (
          <p className="text-xs text-muted-foreground">
            {streaming} phones streaming; pick an account to see one in particular.
          </p>
        )}
      </Instrument>

      <Instrument title="Camera" testId="status-camera">
        <div className="flex items-end justify-between gap-3">
          <Reading value={num(stats.camera_fps, 0)} unit="fps" label="camera" />
          <Reading value={num(stats.sent_fps, 1)} unit="fps" label="sent after filter" size="sm" />
        </div>
        <Sparkline values={history.map((h) => h.cameraFps)} />
        <dl className="space-y-1">
          <Line label="Dropped · blurry / repeated">
            {stats.dropped_blurry ?? "—"} / {stats.dropped_repeat ?? "—"}
          </Line>
          <Line label="Faces blurred · brightened">
            {stats.faces_blurred ?? "—"} · {stats.enhanced ?? "—"}
          </Line>
        </dl>
      </Instrument>

      <Instrument
        title="Pipeline"
        testId="status-pipeline"
        state={maxLag > 5 ? { tone: "warn", label: `Lag ${maxLag}` } : { tone: "ok", label: "Keeping up" }}
      >
        <div className="flex items-end justify-between gap-3">
          <Reading value={num(pipeline.received_fps, 1)} unit="fps" label="received" />
          <Reading value={num(pipeline.kept_fps, 2)} unit="fps" label="kept" size="sm" />
        </div>
        <Sparkline values={history.map((h) => h.receivedFps)} />
        <dl className="space-y-1">
          <Line label="Kept · last minute">{pipeline.kept_last_minute}</Line>
          <Line label="Queued · OCR / obj / embed">
            {lag.ocr ?? "—"} / {lag.objects ?? "—"} / {lag.embed ?? "—"}
          </Line>
        </dl>
        <ul className="flex flex-wrap gap-1" aria-label="Worker heartbeats">
          {(["ingest", "ocr", "objects", "embed", "cleanup"] as const).map((w) => {
            const beat = status.workers[w] ?? status.workers[`worker-${w}`];
            if (w === "cleanup" && beat === undefined) return null;
            const age = workerAge(beat, now, w === "cleanup" ? 45 : 15);
            return (
              <li
                key={w}
                className={cn(
                  "rounded-full border px-2 py-0.5 text-[0.7rem]",
                  age === "ok"
                    ? "border-border text-muted-foreground"
                    : "border-warn/60 bg-warn/10 text-foreground",
                )}
                title={`Last heartbeat: ${clock(beat)}`}
              >
                {w} {age === "ok" ? "✓" : `· ${age}`}
              </li>
            );
          })}
        </ul>
      </Instrument>

      <Instrument title="Memory" testId="status-memory">
        <div className="flex items-center gap-4">
          <MemoryRing fill={fill} label={oldest == null ? "—" : mmss(oldest)} />
          <Reading value={storage.frames} label={`frames stored · each deleted at ${mmss(retention)}`} />
        </div>
        <Sparkline values={history.map((h) => h.frames)} />
        <dl className="space-y-1">
          <Line label="Newest frame">{clock(storage.newest_at)}</Line>
          <Line label="Last cleanup">
            {status.last_cleanup
              ? `${clock(status.last_cleanup.at)} · ${status.last_cleanup.deleted} deleted`
              : "not yet"}
          </Line>
        </dl>
      </Instrument>
    </div>
  );
}
