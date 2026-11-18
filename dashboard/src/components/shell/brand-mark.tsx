import { cn } from "@/lib/utils";

/** Points on the sound-wave arcs: centre (24, 16), ±35° from horizontal. */
function arc(r: number, side: "left" | "right"): string {
  const dx = r * Math.cos((35 * Math.PI) / 180);
  const dy = r * Math.sin((35 * Math.PI) / 180);
  const x = side === "left" ? 24 - dx : 24 + dx;
  const sweep = side === "left" ? 0 : 1;
  return `M${x.toFixed(2)} ${(16 - dy).toFixed(2)} A${r} ${r} 0 0 ${sweep} ${x.toFixed(2)} ${(16 + dy).toFixed(2)}`;
}

const WAVES = [arc(14.5, "left"), arc(19.5, "left"), arc(14.5, "right"), arc(19.5, "right")];

/**
 * Sighter's mark: an eye inside a disc, with sound waves on both sides — it sees, then says.
 * `tone="paper"` is the logo as drawn (navy disc) for light backgrounds; `tone="ink"` inverts
 * the disc for the navy sidebar so it never disappears into it.
 */
export function BrandMark({
  className = "h-7 w-10",
  tone = "ink",
  waves = true,
}: {
  className?: string;
  tone?: "ink" | "paper";
  waves?: boolean;
}) {
  const disc = tone === "ink" ? "fill-sidebar-foreground" : "fill-primary";
  const eye = tone === "ink" ? "fill-sidebar" : "fill-background";
  return (
    <svg
      viewBox={waves ? "6 3 36 26" : "12 4 24 24"}
      className={cn("shrink-0", className)}
      aria-hidden="true"
      focusable="false"
    >
      {waves &&
        WAVES.map((d) => (
          <path
            key={d}
            d={d}
            fill="none"
            className="stroke-tactile"
            strokeWidth={2.6}
            strokeLinecap="round"
          />
        ))}
      <circle cx={24} cy={16} r={11} className={disc} />
      <path d="M15.2 16 Q24 6.2 32.8 16 Q24 25.8 15.2 16 Z" className={eye} />
      <circle cx={24} cy={16} r={4.3} className={disc} />
      <path
        d="M24.7 13.4 A2.7 2.7 0 0 1 26.6 15.3"
        fill="none"
        className="stroke-tactile"
        strokeWidth={1.3}
        strokeLinecap="round"
      />
    </svg>
  );
}

export function Wordmark({ tone = "ink" }: { tone?: "ink" | "paper" }) {
  return (
    <span className="flex items-center gap-2">
      <BrandMark tone={tone} />
      <span className="text-[1.2rem] leading-none font-bold tracking-[-0.02em]">Sighter</span>
    </span>
  );
}
