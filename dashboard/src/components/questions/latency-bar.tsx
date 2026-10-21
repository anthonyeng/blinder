import { ms } from "@/lib/format";
import { FIRST_AUDIO_TARGET_MS, type LatencyMs } from "@/lib/types";
import { cn } from "@/lib/utils";

/**
 * How one answer's time was spent, laid out from the moment the server got the
 * question. Server keys (blinder/ask/pipeline.py):
 * - parse, embed, search, images: step durations, one after another;
 * - llm_first_token: model call start → first token (a duration);
 * - tts_first_audio: voice call start → first audio chunk (a duration);
 * - first_audio, first_sentence, total: offsets from the start of the request.
 * The voice step is placed so it ends at first_audio; the gap before it is the
 * model finishing the first sentence.
 */
export interface LatencySegment {
  key: string;
  label: string;
  start: number;
  duration: number;
  colorClass: string;
}

export function latencySegments(l: LatencyMs): LatencySegment[] {
  const segs: LatencySegment[] = [];
  let t = 0;
  const push = (key: string, label: string, duration: number | undefined, colorClass: string) => {
    if (duration == null || !(duration > 0)) return;
    segs.push({ key, label, start: t, duration, colorClass });
    t += duration;
  };
  push("parse", "Parse question", l.parse, "bg-chart-1");
  push("embed", "Embed (SigLIP 2)", l.embed, "bg-chart-2");
  push("search", "Search", l.search, "bg-chart-3");
  push("images", "Prepare frames", l.images, "bg-chart-3/60");
  push("llm", "Model → first words", l.llm_first_token, "bg-chart-4");
  if (l.tts_first_audio != null) {
    const voiceStart = l.first_audio != null ? l.first_audio - l.tts_first_audio : t;
    push("sentence", "Model → first sentence", voiceStart - t, "bg-chart-4/50");
    push("tts", "Voice → first audio", l.tts_first_audio, "bg-chart-5");
  }
  if (l.total != null) push("rest", "Rest of answer", l.total - t, "bg-track");
  return segs;
}

/** When the first audio left the server (from the request's start), else the total. */
export function headlineLatency(l: LatencyMs): { label: string; value: number | undefined } {
  if (l.first_audio != null) return { label: "first audio", value: l.first_audio };
  return { label: "total", value: l.total };
}

export function LatencyBar({
  latency,
  className,
  scaleMs,
  fill = false,
}: {
  latency: LatencyMs;
  className?: string;
  /** Width of the bar in ms; defaults to max(total, target). */
  scaleMs?: number;
  /** Stretch the bar across its container (detail view) instead of a fixed table width. */
  fill?: boolean;
}) {
  const segs = latencySegments(latency);
  const end = segs.length ? segs[segs.length - 1].start + segs[segs.length - 1].duration : 0;
  const scale = scaleMs ?? Math.max(end, FIRST_AUDIO_TARGET_MS) * 1.05;
  const head = headlineLatency(latency);
  const overTarget = latency.first_audio != null && latency.first_audio > FIRST_AUDIO_TARGET_MS;
  const description = segs.map((s) => `${s.label} ${ms(s.duration)}`).join(", ");

  return (
    <div className={cn("flex items-center gap-2", className)}>
      <div
        className={cn(
          "relative h-2.5 overflow-hidden rounded-sm bg-muted",
          fill ? "min-w-0 flex-1" : "w-28 shrink-0",
        )}
        role="img"
        aria-label={segs.length ? `Latency: ${description}` : "No latency recorded"}
      >
        {segs.map((s) => (
          <div
            key={s.key}
            className={cn("absolute inset-y-0", s.colorClass)}
            style={{ left: `${(s.start / scale) * 100}%`, width: `${(s.duration / scale) * 100}%` }}
          />
        ))}
        <div
          className="absolute inset-y-0 w-px bg-foreground/60"
          style={{ left: `${(FIRST_AUDIO_TARGET_MS / scale) * 100}%` }}
          aria-hidden="true"
        />
      </div>
      <span
        className={cn(
          "tabular font-mono text-xs whitespace-nowrap",
          overTarget ? "text-signal" : "text-muted-foreground",
        )}
      >
        {ms(head.value)}
      </span>
    </div>
  );
}

export function LatencyLegend({ latency }: { latency: LatencyMs }) {
  const segs = latencySegments(latency);
  if (!segs.length) return <p className="text-sm text-muted-foreground">No timing recorded.</p>;
  return (
    <ul className="grid gap-1 text-sm">
      {segs.map((s) => (
        <li key={s.key} className="flex items-center gap-2">
          <span className={cn("size-2.5 shrink-0 rounded-[2px]", s.colorClass)} aria-hidden="true" />
          <span className="min-w-0 text-muted-foreground">{s.label}</span>
          <span className="tabular ms-auto font-mono whitespace-nowrap">{ms(s.duration)}</span>
        </li>
      ))}
    </ul>
  );
}
