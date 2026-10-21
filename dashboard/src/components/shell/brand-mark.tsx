/**
 * Blinder's mark: one braille cell spelling "b" (dots 1 and 2 raised).
 * Raised dots use the tactile-paving yellow; flat dots are faint outlines.
 */
export function BrandMark({ className = "size-7" }: { className?: string }) {
  const dots = [
    { cx: 7, cy: 6, on: true }, // dot 1
    { cx: 7, cy: 14, on: true }, // dot 2
    { cx: 7, cy: 22, on: false }, // dot 3
    { cx: 17, cy: 6, on: false }, // dot 4
    { cx: 17, cy: 14, on: false }, // dot 5
    { cx: 17, cy: 22, on: false }, // dot 6
  ];
  return (
    <svg viewBox="0 0 24 28" className={className} aria-hidden="true" focusable="false">
      {dots.map((d) =>
        d.on ? (
          <circle key={`${d.cx}-${d.cy}`} cx={d.cx} cy={d.cy} r={3.4} className="fill-tactile" />
        ) : (
          <circle
            key={`${d.cx}-${d.cy}`}
            cx={d.cx}
            cy={d.cy}
            r={2.6}
            className="fill-none stroke-current opacity-35"
            strokeWidth={1.2}
          />
        ),
      )}
    </svg>
  );
}

export function Wordmark() {
  return (
    <span className="flex items-center gap-2.5">
      <BrandMark />
      <span className="text-[1.05rem] font-bold tracking-tight">Blinder</span>
    </span>
  );
}
