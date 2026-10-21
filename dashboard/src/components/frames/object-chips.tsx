import type { DetectedObject } from "@/lib/types";
import { cn } from "@/lib/utils";

/** Detected objects as compact chips, highest confidence first. */
export function ObjectChips({
  objects,
  max = 6,
  className,
}: {
  objects: DetectedObject[];
  max?: number;
  className?: string;
}) {
  if (!objects.length) return <span className="text-sm text-muted-foreground">No objects</span>;
  const sorted = [...objects].sort((a, b) => b.confidence - a.confidence);
  const shown = sorted.slice(0, max);
  const rest = sorted.length - shown.length;
  return (
    <ul className={cn("flex flex-wrap gap-1.5", className)} aria-label="Detected objects">
      {shown.map((o, i) => (
        <li
          key={`${o.label}-${i}`}
          className={cn(
            "inline-flex items-center gap-1.5 rounded-sm border px-1.5 py-0.5 text-[0.8rem] leading-5",
            o.label === "door" ? "border-tactile-ink/50 bg-tactile/15" : "border-border bg-raised",
          )}
        >
          <span className="font-medium">{o.label}</span>
          <span className="tabular font-mono text-[0.72rem] text-muted-foreground">
            {Math.round(o.confidence * 100)}%
          </span>
        </li>
      ))}
      {rest > 0 && (
        <li className="inline-flex items-center px-1 text-[0.8rem] text-muted-foreground">+{rest} more</li>
      )}
    </ul>
  );
}
