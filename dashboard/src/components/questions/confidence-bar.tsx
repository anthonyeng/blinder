import { cn } from "@/lib/utils";

/**
 * Retrieval confidence (0–1) with the "I'm not sure" threshold marked.
 * Below the line the server answers "not sure" without calling Claude.
 */
export function ConfidenceBar({
  value,
  threshold,
  className,
}: {
  value: number | null;
  threshold: number;
  className?: string;
}) {
  const v = value == null ? null : Math.min(1, Math.max(0, value));
  const below = v != null && v < threshold;
  return (
    <div className={cn("flex items-center gap-2", className)}>
      <div
        className="relative h-2 w-20 shrink-0 rounded-full bg-track"
        role="meter"
        aria-label={`Confidence${v == null ? " unknown" : ""}, threshold ${Math.round(threshold * 100)}%`}
        aria-valuemin={0}
        aria-valuemax={100}
        aria-valuenow={v == null ? undefined : Math.round(v * 100)}
      >
        {v != null && (
          <div
            className={cn("h-full rounded-full", below ? "bg-muted-foreground/60" : "bg-foreground/80")}
            style={{ width: `${v * 100}%` }}
          />
        )}
        <div
          className="absolute -inset-y-1 w-0.5 rounded-full bg-tactile-ink"
          style={{ left: `calc(${threshold * 100}% - 1px)` }}
          title={`Threshold ${Math.round(threshold * 100)}%`}
          aria-hidden="true"
        />
      </div>
      <span className="tabular w-9 font-mono text-xs text-muted-foreground">
        {v == null ? "—" : `${Math.round(v * 100)}%`}
      </span>
    </div>
  );
}
