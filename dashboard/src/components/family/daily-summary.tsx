"use client";

import { SparklesIcon } from "lucide-react";
import { useCallback, useState } from "react";
import { PanelCard, Quiet } from "@/components/family/panel-card";
import { FormError, PrimaryButton, SecondaryButton } from "@/components/family/ui";
import { browserLanguage, panel, possessive, usePolled, type DaySummary } from "@/lib/family-panel";
import { cn } from "@/lib/utils";

const SUMMARY_POLL_MS = 60_000;

function dayLabel(day: string, today: string): string {
  if (day === today) return "Today";
  const d = new Date(`${day}T12:00:00`);
  const t = new Date(`${today}T12:00:00`);
  if (Math.round((t.getTime() - d.getTime()) / 86400_000) === 1) return "Yesterday";
  return new Intl.DateTimeFormat(undefined, { weekday: "long", month: "short", day: "numeric" }).format(d);
}

function Stats({ s }: { s: DaySummary["stats"] }) {
  const chips: string[] = [];
  if (typeof s.minutes_active === "number" && s.minutes_active > 0)
    chips.push(`${Math.round(s.minutes_active)} min with Sighter`);
  if (typeof s.questions === "number" && s.questions > 0)
    chips.push(`${s.questions} question${s.questions === 1 ? "" : "s"}`);
  if (Array.isArray(s.places_visited) && s.places_visited.length) chips.push(s.places_visited.join(", "));
  if (typeof s.messages === "number" && s.messages > 0)
    chips.push(`${s.messages} message${s.messages === 1 ? "" : "s"}`);
  if (typeof s.danger_alerts === "number" && s.danger_alerts > 0)
    chips.push(`${s.danger_alerts} alert${s.danger_alerts === 1 ? "" : "s"}`);
  if (!chips.length) return null;
  return (
    <ul className="mt-4 flex flex-wrap gap-2" aria-label="From the day">
      {chips.map((c) => (
        <li
          key={c}
          className="rounded-full bg-secondary px-3 py-1 text-[0.8125rem] font-medium text-foreground/80"
        >
          {c}
        </li>
      ))}
    </ul>
  );
}

/** "<Name>'s day": a short summary Claude writes from what Sighter kept (questions, alerts,
 * places, messages; never camera pictures), today's on demand and every evening, last 7 days. */
export function DailySummaryCard({ personId, name }: { personId: string; name: string }) {
  const fetcher = useCallback(() => panel.summaries(personId), [personId]);
  const data = usePolled(fetcher, SUMMARY_POLL_MS);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const id = `summary-${personId}`;

  const today = data.data?.today ?? null;
  const list = data.data?.summaries ?? [];
  const todays = today ? list.find((s) => s.day === today) : undefined;
  const earlier = list.filter((s) => s.day !== today);

  async function write() {
    setBusy(true);
    setError(null);
    try {
      const fresh = await panel.writeSummary(personId, browserLanguage());
      data.setData((prev) =>
        prev
          ? {
              ...prev,
              summaries: [fresh, ...prev.summaries.filter((s) => s.day !== fresh.day)].sort((a, b) =>
                b.day.localeCompare(a.day),
              ),
            }
          : prev,
      );
    } catch (err) {
      setError(err instanceof Error ? err.message : "The summary could not be written.");
    } finally {
      setBusy(false);
    }
  }

  return (
    <PanelCard
      icon={<SparklesIcon className="size-5" />}
      title={`${possessive(name)} day`}
      labelledBy={id}
      action={
        todays ? (
          <SecondaryButton type="button" onClick={write} disabled={busy}>
            {busy ? "Writing…" : "Write again"}
          </SecondaryButton>
        ) : undefined
      }
    >
      {data.data === null ? (
        data.error ? (
          <Quiet role="alert">{data.error}</Quiet>
        ) : (
          <div className="h-24 animate-pulse rounded-2xl bg-black/[0.04] dark:bg-white/[0.06]" />
        )
      ) : (
        <>
          <div aria-live="polite" aria-busy={busy}>
            {todays ? (
              <>
                <p
                  dir="auto"
                  lang={todays.language}
                  className={cn("text-[1.0625rem] leading-relaxed", busy && "opacity-50")}
                >
                  {todays.summary}
                </p>
                <Stats s={todays.stats} />
              </>
            ) : (
              <div className="space-y-4">
                <Quiet>
                  A few sentences about {possessive(name)} day, written every evening from what Sighter keeps:
                  questions, alerts, places and messages. Never from camera pictures.
                </Quiet>
                <PrimaryButton type="button" busy={busy} onClick={write}>
                  Write today’s summary
                </PrimaryButton>
              </div>
            )}
          </div>
          <FormError>{error}</FormError>

          {earlier.length > 0 && (
            <div className="mt-6 border-t border-border pt-5">
              <h4 className="mb-3 text-[0.8125rem] font-semibold tracking-wide text-muted-foreground uppercase">
                Earlier
              </h4>
              <ol className="space-y-4">
                {earlier.map((s) => (
                  <li key={s.day}>
                    <p className="text-[0.9375rem] font-medium">{dayLabel(s.day, today ?? s.day)}</p>
                    <p dir="auto" lang={s.language} className="mt-0.5 text-[0.9375rem] text-muted-foreground">
                      {s.summary}
                    </p>
                  </li>
                ))}
              </ol>
            </div>
          )}
          <p className="mt-5 text-xs text-muted-foreground">
            Written by Claude from what Sighter kept that day, never from camera pictures.
          </p>
        </>
      )}
    </PanelCard>
  );
}
