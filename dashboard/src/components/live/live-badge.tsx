/** The live picture's box: tall on its own, and as tall as the column beside it on wide screens. */
export const STAGE_SIZE =
  "relative h-[min(64dvh,38rem)] min-h-72 overflow-hidden rounded-xl bg-stage ring-1 ring-border xl:h-auto xl:min-h-[36rem] xl:flex-1";

/** "LIVE" with sound waves leaving it: the one moving thing on the page. */
export function LiveBadge({ label = "LIVE" }: { label?: string }) {
  return (
    <span className="inline-flex items-center gap-2 rounded-full bg-black/55 py-1 ps-2 pe-3 text-xs font-bold tracking-[0.08em] text-white backdrop-blur-sm">
      <span className="relative grid size-3.5 place-items-center" aria-hidden="true">
        <span className="sonar absolute inset-0 rounded-full border-2 border-signal" />
        <span className="sonar sonar-2 absolute inset-0 rounded-full border-2 border-signal" />
        <span className="size-2 rounded-full bg-signal" />
      </span>
      {label}
    </span>
  );
}
