"use client";

import { ChevronRightIcon, RadioIcon, VideoOffIcon } from "lucide-react";
import Link from "next/link";
import { DangerAlertsPanel } from "@/components/dashboard/danger-alerts-panel";
import { AlertsList, RecentQuestions } from "@/components/live/live-feeds";
import { StatusPanel } from "@/components/live/status-panel";
import { PageHeader } from "@/components/shell/console-shell";
import { accountLabel, pickPhone, useAccounts } from "@/lib/accounts";
import { ago, secondsBetween } from "@/lib/format";
import type { Status } from "@/lib/types";
import { useNow } from "@/lib/use-now";
import { cn } from "@/lib/utils";
import { useLiveStatus } from "@/lib/ws";

/** A heartbeat older than this means the service has stopped. */
const STALE_SECONDS = 30;
const SERVICES: { name: string; keys: string[] }[] = [
  { name: "ingest", keys: ["ingest"] },
  { name: "text reading", keys: ["worker-ocr", "ocr"] },
  { name: "object detection", keys: ["worker-objects", "objects"] },
  { name: "search", keys: ["worker-embed", "embed"] },
];

type Health = { tone: "ok" | "warn" | "off"; text: string };

/** One sentence about the whole system, the way Settings sums up a device. */
function health(status: Status | null, now: number): Health {
  if (!status || !now) return { tone: "off", text: "Checking the server…" };
  const down = SERVICES.filter(({ keys }) => {
    const beat = keys.map((k) => status.workers[k]).find(Boolean);
    const age = secondsBetween(beat, now);
    return age == null || age > STALE_SECONDS;
  }).map((s) => s.name);
  if (down.length) {
    return { tone: "warn", text: `Not running: ${down.join(", ")}.` };
  }
  const cleanupAge = secondsBetween(status.last_cleanup?.at, now);
  if (status.storage.frames > 0 && (cleanupAge == null || cleanupAge > status.retention_seconds)) {
    return { tone: "warn", text: "Old frames are not being deleted on time." };
  }
  const streaming = status.phones.filter((p) => p.connected).length;
  return {
    tone: "ok",
    text:
      streaming === 0
        ? "Everything is running. No phone is streaming."
        : `Everything is running. ${streaming} phone${streaming === 1 ? " is" : "s are"} streaming.`,
  };
}

function HealthLine() {
  const status = useLiveStatus();
  const now = useNow();
  const h = health(status, now);
  return (
    <span className="inline-flex items-center gap-2" role="status" data-testid="health">
      <span
        aria-hidden="true"
        className={cn(
          "size-2 shrink-0 rounded-full",
          h.tone === "ok" ? "bg-ok" : h.tone === "warn" ? "bg-warn" : "bg-muted-foreground/50",
        )}
      />
      {h.text}
    </span>
  );
}

/** A card that leads to the Live tab, saying whose camera is on. */
function LivePreview() {
  const status = useLiveStatus();
  const now = useNow();
  const { accountId, accountById } = useAccounts();
  const phone = pickPhone(status?.phones ?? [], accountId);
  const owner = phone?.user_id ? accountById(phone.user_id) : undefined;
  const on = Boolean(phone?.connected);
  return (
    <Link
      href="/live"
      className="group flex items-center gap-4 rounded-2xl bg-card p-4 shadow-card transition-colors hover:bg-raised/60"
      data-testid="live-preview"
    >
      <span
        className={cn(
          "grid size-14 shrink-0 place-items-center rounded-xl",
          on ? "bg-stage text-white" : "bg-raised text-muted-foreground",
        )}
        aria-hidden="true"
      >
        {on ? <RadioIcon className="size-6" /> : <VideoOffIcon className="size-6" />}
      </span>
      <span className="min-w-0 flex-1">
        <span className="block text-[1.0625rem] font-semibold tracking-[-0.01em]">Live camera</span>
        <span className="block text-sm text-balance text-muted-foreground sm:truncate">
          {on
            ? `${owner ? accountLabel(owner) : "A phone"} · last frame ${now ? ago(phone?.last_frame_at, now) : "—"}`
            : "No phone is streaming right now"}
        </span>
      </span>
      <span className="flex items-center gap-1 text-[0.9375rem] font-medium text-primary">
        Open Live
        <ChevronRightIcon
          className="size-4 transition-transform group-hover:translate-x-0.5"
          aria-hidden="true"
        />
      </span>
    </Link>
  );
}

/** The overview: is everything running, what is the camera doing, what happened lately. */
export function Overview() {
  const { accountId, ready } = useAccounts();
  const key = accountId ?? "all";
  return (
    <>
      <PageHeader title="Dashboard" description={<HealthLine />} />
      <div className="mx-auto flex w-full max-w-[72rem] flex-col gap-6 px-3 pt-3 pb-10 sm:px-6">
        <LivePreview />
        <section aria-label="Key numbers">
          <StatusPanel />
        </section>
        {ready && <DangerAlertsPanel key={`danger-${key}`} />}
        {ready && (
          <div className="grid gap-4 lg:grid-cols-2 lg:items-start">
            <RecentQuestions key={`questions-${key}`} />
            <AlertsList key={`alerts-${key}`} />
          </div>
        )}
      </div>
    </>
  );
}
