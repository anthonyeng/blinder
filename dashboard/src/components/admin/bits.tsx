"use client";

import { RefreshCwIcon } from "lucide-react";
import type { ReactNode } from "react";
import { Button } from "@/components/ui/button";
import { shortDay } from "@/lib/admin";
import { cn } from "@/lib/utils";

/** Title block at the top of each admin page (same type scale as the console). */
export function AdminHeader({
  title,
  description,
  actions,
  onRefresh,
}: {
  title: string;
  description?: ReactNode;
  actions?: ReactNode;
  onRefresh?: () => void;
}) {
  return (
    <div className="flex flex-wrap items-end justify-between gap-x-6 gap-y-3 px-4 pt-6 pb-2 sm:px-6 lg:pt-8">
      <div className="min-w-0">
        <h1 className="text-[2.125rem] leading-[1.1] font-bold tracking-[-0.025em]">{title}</h1>
        {description && <p className="mt-1 max-w-prose text-muted-foreground">{description}</p>}
      </div>
      <div className="flex flex-wrap items-center gap-2">
        {actions}
        {onRefresh && (
          <Button variant="outline" onClick={onRefresh}>
            <RefreshCwIcon /> Refresh
          </Button>
        )}
      </div>
    </div>
  );
}

export function PageBody({ children, className }: { children: ReactNode; className?: string }) {
  return (
    <div
      className={cn("mx-auto flex w-full max-w-[76rem] flex-col gap-6 px-3 pt-3 pb-12 sm:px-6", className)}
    >
      {children}
    </div>
  );
}

export function LoadError({ error, onRetry }: { error: string | null; onRetry: () => void }) {
  if (!error) return null;
  return (
    <p role="alert" className="text-destructive">
      {error}{" "}
      <Button variant="link" className="h-auto p-0" onClick={onRetry}>
        Retry
      </Button>
    </p>
  );
}

/** A white card with a heading, like a group in Settings. */
export function Panel({
  title,
  description,
  aside,
  children,
  className,
  testId,
}: {
  title: string;
  description?: ReactNode;
  aside?: ReactNode;
  children: ReactNode;
  className?: string;
  testId?: string;
}) {
  return (
    <section
      className={cn("flex min-w-0 flex-col gap-4 rounded-2xl bg-card p-5 shadow-card", className)}
      aria-label={title}
      data-testid={testId}
    >
      <div className="flex flex-wrap items-start justify-between gap-2">
        <div className="min-w-0">
          <h2 className="text-[1.0625rem] font-semibold tracking-[-0.01em]">{title}</h2>
          {description && <p className="mt-0.5 text-sm text-muted-foreground">{description}</p>}
        </div>
        {aside}
      </div>
      {children}
    </section>
  );
}

/** A big number with a label: one key figure. */
export function Tile({
  label,
  value,
  hint,
  tone,
  testId,
}: {
  label: string;
  value: ReactNode;
  hint?: ReactNode;
  tone?: "ok" | "warn" | "bad";
  testId?: string;
}) {
  return (
    <div className="min-w-0 rounded-2xl bg-card p-4 shadow-card" data-testid={testId}>
      <p className="text-[0.8125rem] font-medium text-muted-foreground">{label}</p>
      <p
        className={cn(
          "tabular mt-1 text-[1.75rem] leading-tight font-semibold tracking-[-0.02em]",
          tone === "ok" && "text-ok",
          tone === "warn" && "text-warn",
          tone === "bad" && "text-destructive",
        )}
      >
        {value}
      </p>
      {hint && <p className="mt-1 text-xs text-muted-foreground">{hint}</p>}
    </div>
  );
}

export function Dot({ tone }: { tone: "ok" | "warn" | "bad" | "off" }) {
  return (
    <span
      aria-hidden="true"
      className={cn(
        "inline-block size-2 shrink-0 rounded-full",
        tone === "ok" && "bg-ok",
        tone === "warn" && "bg-warn",
        tone === "bad" && "bg-destructive",
        tone === "off" && "bg-muted-foreground/50",
      )}
    />
  );
}

export function Pill({
  tone,
  children,
}: {
  tone: "ok" | "warn" | "bad" | "off" | "info";
  children: ReactNode;
}) {
  return (
    <span
      className={cn(
        "inline-flex items-center gap-1.5 rounded-full px-2 py-0.5 text-xs font-medium whitespace-nowrap",
        tone === "ok" && "bg-ok/12 text-ok",
        tone === "warn" && "bg-warn/15 text-warn",
        tone === "bad" && "bg-destructive/10 text-destructive",
        tone === "off" && "bg-muted text-muted-foreground",
        tone === "info" && "bg-primary/10 text-primary",
      )}
    >
      {children}
    </span>
  );
}

export interface Series {
  key: string;
  label: string;
  /** A Tailwind background class for the bars, e.g. "bg-chart-1". */
  color: string;
}

/**
 * Bars per day, stacked when there are several series. Days run left to right; the table
 * underneath is what screen readers get (the bars are hidden from them).
 */
export function DayBars<T extends { day: string }>({
  data,
  series,
  format = (v) => String(v),
  caption,
  height = 120,
}: {
  data: T[];
  series: Series[];
  format?: (value: number) => string;
  caption: string;
  height?: number;
}) {
  const value = (row: T, key: string) => Number((row as Record<string, unknown>)[key] ?? 0);
  const totals = data.map((row) => series.reduce((sum, s) => sum + value(row, s.key), 0));
  const max = Math.max(...totals, 0);
  const total = totals.reduce((a, b) => a + b, 0);
  return (
    <figure className="min-w-0">
      <div className="flex items-end gap-[3px]" style={{ height }} aria-hidden="true">
        {data.map((row, i) => (
          <div
            key={row.day}
            className="group relative flex h-full min-w-0 flex-1 flex-col-reverse"
            title={`${shortDay(row.day)}: ${series.map((s) => `${s.label} ${format(value(row, s.key))}`).join(", ")}`}
          >
            {series.map((s) => {
              const v = value(row, s.key);
              const h = max > 0 ? (v / max) * 100 : 0;
              return v > 0 ? (
                <div
                  key={s.key}
                  className={cn("w-full first:rounded-b-[3px] last:rounded-t-[3px]", s.color)}
                  style={{ height: `${Math.max(h, 2)}%` }}
                />
              ) : null;
            })}
            {totals[i] === 0 && <div className="h-[2px] w-full rounded-full bg-track" />}
          </div>
        ))}
      </div>
      <div className="mt-1.5 flex justify-between text-[0.7rem] text-muted-foreground" aria-hidden="true">
        <span>{data[0] ? shortDay(data[0].day) : ""}</span>
        <span>{data.length ? shortDay(data[data.length - 1].day) : ""}</span>
      </div>
      {series.length > 1 && (
        <ul className="mt-2 flex flex-wrap gap-3 text-xs text-muted-foreground" aria-hidden="true">
          {series.map((s) => (
            <li key={s.key} className="inline-flex items-center gap-1.5">
              <span className={cn("size-2.5 rounded-[3px]", s.color)} />
              {s.label}
            </li>
          ))}
        </ul>
      )}
      <figcaption className="sr-only">
        {caption}. Total {format(total)} over {data.length} days.
      </figcaption>
      <table className="sr-only">
        <caption>{caption}</caption>
        <thead>
          <tr>
            <th scope="col">Day</th>
            {series.map((s) => (
              <th key={s.key} scope="col">
                {s.label}
              </th>
            ))}
          </tr>
        </thead>
        <tbody>
          {data.map((row) => (
            <tr key={row.day}>
              <th scope="row">{shortDay(row.day)}</th>
              {series.map((s) => (
                <td key={s.key}>{format(value(row, s.key))}</td>
              ))}
            </tr>
          ))}
        </tbody>
      </table>
    </figure>
  );
}

/** A horizontal meter (e.g. characters used of the month's allowance). */
export function Meter({
  value,
  max,
  label,
  tone,
}: {
  value: number;
  max: number;
  label: string;
  tone: "ok" | "warn" | "bad";
}) {
  const share = max > 0 ? Math.min(1, value / max) : 0;
  return (
    <div
      role="meter"
      aria-label={label}
      aria-valuemin={0}
      aria-valuemax={max}
      aria-valuenow={value}
      className="h-2.5 w-full overflow-hidden rounded-full bg-track"
    >
      <div
        className={cn(
          "h-full rounded-full transition-[width] duration-500",
          tone === "ok" && "bg-ok",
          tone === "warn" && "bg-warn",
          tone === "bad" && "bg-destructive",
        )}
        style={{ width: `${share * 100}%` }}
      />
    </div>
  );
}
