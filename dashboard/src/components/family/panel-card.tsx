"use client";

import type { ReactNode } from "react";
import { cn } from "@/lib/utils";

/** A card of the family home: white rounded panel with a title row (as on the rest of /home). */
export function PanelCard({
  icon,
  title,
  action,
  children,
  className,
  labelledBy,
}: {
  icon: ReactNode;
  title: ReactNode;
  action?: ReactNode;
  children: ReactNode;
  className?: string;
  labelledBy?: string;
}) {
  return (
    <section
      aria-labelledby={labelledBy}
      className={cn("rounded-3xl bg-card p-6 shadow-card sm:p-7", className)}
    >
      <div className="mb-5 flex flex-wrap items-center justify-between gap-3">
        <h3
          id={labelledBy}
          className="flex items-center gap-2.5 text-[1.125rem] font-semibold tracking-[-0.01em]"
        >
          <span className="text-primary">{icon}</span>
          {title}
        </h3>
        {action}
      </div>
      {children}
    </section>
  );
}

/** An iOS-style switch. */
export function Toggle({
  checked,
  onChange,
  label,
  disabled,
  className,
}: {
  checked: boolean;
  onChange: (next: boolean) => void;
  label: string;
  disabled?: boolean;
  className?: string;
}) {
  return (
    <label className={cn("flex cursor-pointer items-center justify-between gap-4", className)}>
      <span className="text-[0.9375rem]">{label}</span>
      <button
        type="button"
        role="switch"
        aria-checked={checked}
        aria-label={label}
        disabled={disabled}
        onClick={() => onChange(!checked)}
        className={cn(
          "relative h-[1.9rem] w-[3.1rem] shrink-0 rounded-full transition-colors duration-200 disabled:opacity-50",
          checked ? "bg-[#34c759]" : "bg-black/[0.12] dark:bg-white/[0.16]",
        )}
      >
        <span
          aria-hidden="true"
          className={cn(
            "absolute top-[0.15rem] left-[0.15rem] size-[1.6rem] rounded-full bg-white shadow-[0_2px_6px_rgb(0_0_0/0.2)] transition-transform duration-200",
            checked && "translate-x-[1.2rem]",
          )}
        />
      </button>
    </label>
  );
}

/** A quiet note inside a card (empty states, errors). */
export function Quiet({ children, role }: { children: ReactNode; role?: "alert" | "status" }) {
  return (
    <p role={role} className="text-[0.9375rem] leading-relaxed text-muted-foreground">
      {children}
    </p>
  );
}
