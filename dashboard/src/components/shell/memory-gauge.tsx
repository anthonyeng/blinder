"use client";

import { mmss, secondsBetween } from "@/lib/format";
import { useNow } from "@/lib/use-now";
import { useLiveStatus } from "@/lib/ws";

/**
 * Blinder's memory: how far back the stored frames reach, against the retention
 * window. Everything older than the window has been deleted (frames, vectors, images).
 */
export function MemoryGauge() {
  const status = useLiveStatus();
  const now = useNow();
  const retention = status?.retention_seconds ?? null;
  const age = status && now ? secondsBetween(status.storage.oldest_at, now) : null;
  const frames = status?.storage.frames ?? null;
  const fill = retention && age != null ? Math.min(1, Math.max(0, age / retention)) : 0;

  return (
    <div className="space-y-1.5" data-testid="memory-gauge">
      <div className="flex items-baseline justify-between gap-2 text-sm">
        <span className="font-medium">Memory</span>
        <span className="tabular font-mono text-xs text-muted-foreground">
          {age != null && retention
            ? `${mmss(age)} / ${mmss(retention)}`
            : retention
              ? `— / ${mmss(retention)}`
              : "—"}
        </span>
      </div>
      <div
        className="h-1.5 overflow-hidden rounded-full bg-track"
        role="meter"
        aria-label="Oldest stored frame, as a share of the retention window"
        aria-valuemin={0}
        aria-valuemax={100}
        aria-valuenow={Math.round(fill * 100)}
      >
        <div className="decay h-full rounded-full bg-tactile" style={{ width: `${fill * 100}%` }} />
      </div>
      <p className="text-xs text-muted-foreground">
        {frames == null
          ? "Waiting for status…"
          : `${frames} frame${frames === 1 ? "" : "s"} stored · older ones are deleted`}
      </p>
    </div>
  );
}
