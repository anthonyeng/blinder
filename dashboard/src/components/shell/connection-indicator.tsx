"use client";

import { cn } from "@/lib/utils";
import { useConnectionState } from "@/lib/ws";

const LABELS = {
  open: "Live updates on",
  connecting: "Connecting…",
  reconnecting: "Reconnecting…",
} as const;

/** Shows whether the dashboard's WebSocket to the server is up. */
export function ConnectionIndicator({ className }: { className?: string }) {
  const state = useConnectionState();
  return (
    <div
      className={cn("flex items-center gap-2 text-sm", className)}
      role="status"
      aria-live="polite"
      data-testid="ws-state"
      data-state={state}
    >
      <span
        aria-hidden="true"
        className={cn("size-2.5 shrink-0 rounded-full", state === "open" ? "bg-ok" : "animate-pulse bg-warn")}
      />
      <span className="truncate whitespace-nowrap text-muted-foreground">{LABELS[state]}</span>
    </div>
  );
}
