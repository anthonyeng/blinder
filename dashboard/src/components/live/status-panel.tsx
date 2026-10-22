"use client";

import type { ReactNode } from "react";
import { accountLabel, pickPhone, useAccounts } from "@/lib/accounts";
import { ago, clock, mmss, num, secondsBetween } from "@/lib/format";
import type { Status } from "@/lib/types";
import { useNow } from "@/lib/use-now";
import { cn } from "@/lib/utils";
import { useLiveStatus } from "@/lib/ws";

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
      className="min-w-0 rounded-lg border border-border bg-card p-4"
      aria-label={title}
      data-testid={testId}
    >
      <div className="mb-3 flex items-center justify-between gap-2">
        <h2 className="text-sm font-semibold tracking-wide text-muted-foreground uppercase">{title}</h2>
        {state && (
          <span className="inline-flex items-center gap-1.5 text-xs font-medium">
            <span
              className={cn(
                "size-2 rounded-full",
                state.tone === "ok" ? "bg-ok" : state.tone === "warn" ? "bg-warn" : "bg-muted-foreground/50",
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
function Reading({ value, unit, label }: { value: ReactNode; unit?: string; label: string }) {
  return (
    <div className="min-w-0">
      <p className="tabular font-mono text-[1.45rem] leading-none font-medium">
        {value}
        {unit && <span className="ms-1 text-sm text-muted-foreground">{unit}</span>}
      </p>
      <p className="mt-1 text-xs text-muted-foreground">{label}</p>
    </div>
  );
}

function Line({ label, children }: { label: string; children: ReactNode }) {
  return (
    <div className="flex items-baseline justify-between gap-3 text-sm">
      <dt className="text-muted-foreground">{label}</dt>
      <dd className="tabular text-end font-mono text-[0.85rem]">{children}</dd>
    </div>
  );
}

function workerAge(iso: string | null | undefined, now: number): string {
  const s = secondsBetween(iso, now);
  if (s == null) return "—";
  return s < 15 ? "ok" : `${ago(iso, now)}`;
}

export function StatusPanel() {
  const status = useLiveStatus();
  const now = useNow();
  if (!status) {
    return (
      <div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-4" aria-busy="true">
        {["Phone", "Camera", "Pipeline", "Memory"].map((t) => (
          <Instrument key={t} title={t}>
            <p className="text-sm text-muted-foreground">Waiting for live status…</p>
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

  return (
    <div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-4" data-testid="status-panel">
      <Instrument
        title="Phone"
        testId="status-phone"
        state={connected ? { tone: "ok", label: "Connected" } : { tone: "off", label: "Not connected" }}
      >
        <dl className="space-y-1">
          <Line label="Account">
            <span className="block max-w-[11rem] truncate font-sans" title={ownerLabel}>
              {ownerLabel}
            </span>
          </Line>
          <Line label="Device">{phone?.identity ?? "—"}</Line>
          <Line label="Last frame">{now ? ago(phone?.last_frame_at, now) : "—"}</Line>
          <Line label="Thermal">{stats.thermal ?? "—"}</Line>
          <Line label="Mode">{status.mode}</Line>
        </dl>
        {!accountId && streaming > 1 && (
          <p className="mt-2 text-xs text-muted-foreground">
            {streaming} phones streaming; pick an account to see one in particular.
          </p>
        )}
      </Instrument>

      <Instrument title="Camera" testId="status-camera">
        <div className="mb-3 grid grid-cols-2 gap-3">
          <Reading value={num(stats.camera_fps, 0)} unit="fps" label="camera" />
          <Reading value={num(stats.sent_fps, 1)} unit="fps" label="sent (after Metal filter)" />
        </div>
        <dl className="space-y-1">
          <Line label="Dropped · blurry">{stats.dropped_blurry ?? "—"}</Line>
          <Line label="Dropped · repeated">{stats.dropped_repeat ?? "—"}</Line>
          <Line label="Faces blurred">{stats.faces_blurred ?? "—"}</Line>
          <Line label="Brightened">{stats.enhanced ?? "—"}</Line>
        </dl>
      </Instrument>

      <Instrument
        title="Pipeline"
        testId="status-pipeline"
        state={maxLag > 5 ? { tone: "warn", label: `Lag ${maxLag}` } : { tone: "ok", label: "Keeping up" }}
      >
        <div className="mb-3 grid grid-cols-2 gap-3">
          <Reading value={num(pipeline.received_fps, 1)} unit="fps" label="received" />
          <Reading value={num(pipeline.kept_fps, 2)} unit="fps" label="kept (OpenCV pick)" />
        </div>
        <dl className="space-y-1">
          <Line label="Kept · last minute">{pipeline.kept_last_minute}</Line>
          <Line label="Waiting · OCR">{lag.ocr ?? "—"}</Line>
          <Line label="Waiting · objects">{lag.objects ?? "—"}</Line>
          <Line label="Waiting · embedding">{lag.embed ?? "—"}</Line>
        </dl>
        <ul className="mt-2 flex flex-wrap gap-1.5" aria-label="Worker heartbeats">
          {(["ingest", "ocr", "objects", "embed", "cleanup"] as const).map((w) => {
            const beat = status.workers[w] ?? status.workers[`worker-${w}`];
            if (w === "cleanup" && beat === undefined) return null;
            const age = workerAge(beat, now);
            return (
              <li
                key={w}
                className={cn(
                  "rounded-sm border px-1.5 py-0.5 text-[0.72rem]",
                  age === "ok" ? "border-border text-muted-foreground" : "border-warn/60 text-foreground",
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
        <div className="mb-3 grid grid-cols-2 gap-3">
          <Reading value={storage.frames} label="frames stored" />
          <Reading
            value={oldest == null ? "—" : mmss(oldest)}
            label={`oldest · deleted at ${mmss(status.retention_seconds)}`}
          />
        </div>
        <dl className="space-y-1">
          <Line label="Newest frame">{clock(storage.newest_at)}</Line>
          <Line label="Last cleanup">{status.last_cleanup ? clock(status.last_cleanup.at) : "not yet"}</Line>
          <Line label="Deleted by it">{status.last_cleanup ? status.last_cleanup.deleted : "—"}</Line>
        </dl>
      </Instrument>
    </div>
  );
}
