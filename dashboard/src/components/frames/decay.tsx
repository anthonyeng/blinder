"use client";

import { mmss } from "@/lib/format";
import { useNow } from "@/lib/use-now";
import { cn } from "@/lib/utils";

/**
 * How long until the cleanup job deletes this frame. The bar drains from full
 * (just captured) to empty (expires_at).
 */
export function Decay({
  capturedAt,
  expiresAt,
  className,
  showLabel = true,
}: {
  capturedAt: string;
  expiresAt: string;
  className?: string;
  showLabel?: boolean;
}) {
  const now = useNow();
  const start = new Date(capturedAt).getTime();
  const end = new Date(expiresAt).getTime();
  const valid = now > 0 && Number.isFinite(start) && Number.isFinite(end) && end > start;
  const left = valid ? (end - now) / 1000 : null;
  const fraction = valid ? Math.min(1, Math.max(0, (end - now) / (end - start))) : 1;
  const expired = left != null && left <= 0;

  return (
    <div className={cn("space-y-1", className)}>
      <div className="h-1 overflow-hidden rounded-full bg-track" aria-hidden="true">
        <div
          className={cn("decay h-full rounded-full", fraction < 0.15 ? "bg-signal" : "bg-tactile")}
          style={{ width: `${fraction * 100}%` }}
        />
      </div>
      {showLabel && (
        <p className="tabular text-xs text-muted-foreground">
          {left == null ? "—" : expired ? "Expired · awaiting cleanup" : `Deleted in ${mmss(left)}`}
        </p>
      )}
    </div>
  );
}
