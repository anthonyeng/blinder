import { CircleHelpIcon, ShieldAlertIcon, TriangleAlertIcon } from "lucide-react";
import { FrameImage } from "@/components/frames/frame-image";
import { clock } from "@/lib/format";
import type { Question } from "@/lib/types";
import { cn } from "@/lib/utils";

/** Short model name: "claude-sonnet-5-5" → "Sonnet 5.5". */
export function modelName(model: string | null): string {
  if (!model) return "—";
  const m = /claude-(\w+)-(\d+)-(\d+)/.exec(model);
  if (!m) return model;
  return `${m[1][0].toUpperCase()}${m[1].slice(1)} ${m[2]}.${m[3]}`;
}

/** How the answer was produced: the "not sure" shortcut, an error, or a model. */
export function OutcomeBadge({ q }: { q: Question }) {
  if (q.error) {
    return (
      <span className="inline-flex items-center gap-1 rounded-sm bg-signal/10 px-1.5 py-0.5 text-xs font-medium text-signal">
        <TriangleAlertIcon className="size-3" aria-hidden="true" /> Error
      </span>
    );
  }
  if (q.said_not_sure) {
    return (
      <span
        className="inline-flex items-center gap-1 rounded-sm border border-tactile-ink/50 bg-tactile/15 px-1.5 py-0.5 text-xs font-semibold whitespace-nowrap"
        data-testid="not-sure-badge"
      >
        <CircleHelpIcon className="size-3" aria-hidden="true" /> I&apos;m not sure
      </span>
    );
  }
  return (
    <span className="inline-flex items-center rounded-sm border border-border px-1.5 py-0.5 text-xs whitespace-nowrap text-muted-foreground">
      {modelName(q.model_used)}
    </span>
  );
}

export function SafetyHits({ hits }: { hits: number }) {
  if (!hits) return null;
  return (
    <span
      className="inline-flex items-center gap-1 text-xs text-signal"
      title="Sentences removed by the 'safe' filter before speaking"
    >
      <ShieldAlertIcon className="size-3" aria-hidden="true" />
      {hits} filtered
    </span>
  );
}

/** The frames an answer was based on; deleted ones are shown as "deleted". */
export function UsedFrames({ q, size = "sm" }: { q: Question; size?: "sm" | "lg" }) {
  const present = new Map(q.frames.map((f) => [f.id, f]));
  if (!q.frame_ids.length) return <span className="text-xs text-muted-foreground">none</span>;
  return (
    <ul className="flex gap-1.5" aria-label="Frames used">
      {q.frame_ids.map((id) => {
        const f = present.get(id);
        return (
          <li key={id}>
            {f ? (
              <FrameImage
                src={f.image_url}
                alt={`Frame from ${clock(f.captured_at)}`}
                className={cn("rounded-sm", size === "sm" ? "size-9" : "size-28 sm:size-36")}
              />
            ) : (
              <div
                className={cn(
                  "flex items-center justify-center rounded-sm border border-dashed border-border text-[0.65rem] text-muted-foreground",
                  size === "sm" ? "size-9" : "size-28 sm:size-36",
                )}
                title="Deleted by the retention job"
              >
                deleted
              </div>
            )}
          </li>
        );
      })}
    </ul>
  );
}
