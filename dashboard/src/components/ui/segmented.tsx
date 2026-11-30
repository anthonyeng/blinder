"use client";

import { cn } from "@/lib/utils";

/**
 * Apple's segmented control: a grey track with a raised white segment for the choice.
 * Built on native radio inputs, so arrow keys and screen readers work as for any radio group.
 */
export function Segmented<T extends string>({
  name,
  legend,
  options,
  value,
  onChange,
  inputLabel,
  className,
  size = "sm",
}: {
  name: string;
  /** Read by screen readers (and shown when `showLegend`). */
  legend: string;
  options: { value: T; label: string }[];
  value: T;
  onChange: (value: T) => void;
  /** Accessible name per option; defaults to its label. */
  inputLabel?: (option: { value: T; label: string }) => string;
  className?: string;
  size?: "sm" | "md";
}) {
  return (
    <fieldset
      className={cn(
        "inline-flex items-center rounded-[0.6rem] bg-black/[0.06] p-0.5 dark:bg-white/[0.1]",
        className,
      )}
    >
      <legend className="sr-only">{legend}</legend>
      {options.map((o) => {
        const active = o.value === value;
        return (
          <label
            key={o.value}
            className={cn(
              "relative cursor-pointer rounded-[0.5rem] text-center font-medium transition-[background-color,box-shadow,color] duration-200",
              size === "sm"
                ? "min-w-9 px-2.5 py-[0.2rem] text-[0.78rem]"
                : "min-w-12 px-3.5 py-1 text-[0.85rem]",
              "has-[:focus-visible]:outline-2 has-[:focus-visible]:outline-offset-1 has-[:focus-visible]:outline-ring",
              active
                ? "bg-card text-foreground shadow-[0_1px_2px_rgb(0_0_0/0.12),0_0_0_0.5px_rgb(0_0_0/0.04)] dark:bg-[#636366]"
                : "text-muted-foreground hover:text-foreground",
            )}
          >
            <input
              type="radio"
              name={name}
              value={o.value}
              checked={active}
              onChange={() => onChange(o.value)}
              className="sr-only"
              aria-label={inputLabel ? inputLabel(o) : undefined}
            />
            {o.label}
          </label>
        );
      })}
    </fieldset>
  );
}
