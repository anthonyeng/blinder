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

/* The logo keeps its own colours in both themes: the brand lives here and nowhere else. */
const NAVY = "#17214a";
const YELLOW = "#ffcc00";

/** Sighter's mark: an eye inside a disc, with sound waves on both sides — it sees, then says. */
export function BrandMark({
  className = "h-7 w-10",
  waves = true,
  disc = NAVY,
}: {
  className?: string;
  waves?: boolean;
  /** Colour of the disc and pupil. White on the navy app icon. */
  disc?: string;
}) {
  const eye = disc === NAVY ? "#ffffff" : NAVY;
  return (
    <svg
      viewBox={waves ? "6 3 36 26" : "12 4 24 24"}
      className={cn("shrink-0", className)}
      aria-hidden="true"
      focusable="false"
    >
      {waves &&
        WAVES.map((d) => (
          <path key={d} d={d} fill="none" stroke={YELLOW} strokeWidth={2.6} strokeLinecap="round" />
        ))}
      <circle cx={24} cy={16} r={11} fill={disc} />
      <path d="M15.2 16 Q24 6.2 32.8 16 Q24 25.8 15.2 16 Z" fill={eye} />
      <circle cx={24} cy={16} r={4.3} fill={disc} />
      <path
        d="M24.7 13.4 A2.7 2.7 0 0 1 26.6 15.3"
        fill="none"
        stroke={YELLOW}
        strokeWidth={1.3}
        strokeLinecap="round"
      />
    </svg>
  );
}

/** The app icon (the speaking eye: a speech bubble with an eye cut out), as on the home screen. */
export function AppIcon({ className = "size-8" }: { className?: string }) {
  return (
    <span
      className={cn(
        "inline-block shrink-0 overflow-hidden rounded-[22.5%] shadow-[0_1px_2px_rgb(0_0_0/0.16),inset_0_0_0_0.5px_rgb(0_0_0/0.06)]",
        className,
      )}
      aria-hidden="true"
    >
      {/* eslint-disable-next-line @next/next/no-img-element -- a static SVG, nothing to optimise */}
      <img src="/app-icon.svg" alt="" className="size-full" draggable={false} />
    </span>
  );
}

export function Wordmark() {
  return (
    <span className="flex items-center gap-2.5">
      <AppIcon className="size-7" />
      <span className="text-[1.05rem] leading-none font-semibold tracking-[-0.01em]">Sighter</span>
    </span>
  );
}
