"use client";

import { ExternalLinkIcon } from "lucide-react";
import Link from "next/link";
import { useEffect, useState } from "react";
import { PageHeader } from "@/components/shell/console-shell";
import { Skeleton } from "@/components/ui/skeleton";
import { apiJson } from "@/lib/api";
import { dateTime, LANGUAGE_NAMES, quote } from "@/lib/format";
import type { FeedbackList, RatingKey } from "@/lib/types";

const RATING_LABELS: Record<RatingKey, string> = {
  usefulness: "Useful",
  speed: "Fast enough",
  clarity: "Clear",
  trust: "Honest",
};
const KEYS = Object.keys(RATING_LABELS) as RatingKey[];

function AverageBar({ label, value }: { label: string; value: number | undefined }) {
  const v = value ?? 0;
  return (
    <div className="space-y-1">
      <div className="flex items-baseline justify-between gap-2">
        <span className="font-medium">{label}</span>
        <span className="tabular font-mono text-sm">
          {value == null ? "—" : v.toFixed(1)} <span className="text-muted-foreground">/ 5</span>
        </span>
      </div>
      <div
        className="h-2 overflow-hidden rounded-full bg-track"
        role="meter"
        aria-label={`${label}: average ${value == null ? "unknown" : v.toFixed(1)} out of 5`}
        aria-valuemin={1}
        aria-valuemax={5}
        aria-valuenow={value == null ? undefined : Number(v.toFixed(1))}
      >
        <div className="h-full rounded-full bg-foreground/80" style={{ width: `${(v / 5) * 100}%` }} />
      </div>
    </div>
  );
}

export function FeedbackResultsView() {
  const [data, setData] = useState<FeedbackList | null>(null);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    apiJson<FeedbackList>("/api/feedback")
      .then(setData)
      .catch((e: unknown) => setError(e instanceof Error ? e.message : "Could not load feedback."));
  }, []);

  const items = data?.items ?? [];
  const yes = items.filter((i) => i.would_use_again).length;

  return (
    <>
      <PageHeader
        title="Participant feedback"
        description="Answers from people who agreed to take part. Stored without names."
        actions={
          <Link
            href="/feedback"
            target="_blank"
            className="inline-flex items-center gap-1.5 rounded-full bg-secondary px-3.5 py-1.5 text-sm font-medium text-primary hover:bg-accent"
          >
            Open the participant form <ExternalLinkIcon className="size-3.5" aria-hidden="true" />
            <span className="sr-only">(opens in a new tab)</span>
          </Link>
        }
      />
      <div className="space-y-4 px-3 py-4 sm:px-6">
        {error && (
          <p role="alert" className="text-destructive">
            {error}
          </p>
        )}
        {!data && !error ? (
          <Skeleton className="h-48 w-full" />
        ) : data ? (
          <>
            <div className="grid gap-4 lg:grid-cols-[16rem_minmax(0,1fr)]">
              <section className="rounded-2xl bg-card p-5 shadow-card" aria-label="Totals">
                <p className="tabular font-mono text-[2.4rem] leading-none font-medium">
                  {data.summary.count}
                </p>
                <p className="mt-1 text-muted-foreground">
                  form{data.summary.count === 1 ? "" : "s"} received
                </p>
                <p className="tabular mt-5 font-mono text-[1.6rem] leading-none font-medium">
                  {items.length ? `${Math.round((yes / items.length) * 100)}%` : "—"}
                </p>
                <p className="mt-1 text-muted-foreground">would use Sighter again</p>
              </section>
              <section
                className="grid gap-4 rounded-2xl bg-card p-5 shadow-card sm:grid-cols-2"
                aria-label="Average ratings"
              >
                {KEYS.map((k) => (
                  <AverageBar key={k} label={RATING_LABELS[k]} value={data.summary.avg[k]} />
                ))}
              </section>
            </div>
            <section
              className="overflow-hidden rounded-2xl bg-card shadow-card"
              aria-labelledby="entries-title"
            >
              <h2 id="entries-title" className="border-b border-border px-5 py-3 font-semibold">
                Individual answers
              </h2>
              {items.length === 0 ? (
                <p className="px-5 py-8 text-muted-foreground">No forms yet.</p>
              ) : (
                <ul className="divide-y divide-border">
                  {items.map((f, i) => (
                    <li key={f.id ?? i} className="grid gap-2 px-5 py-4 md:grid-cols-[11rem_minmax(0,1fr)]">
                      <div className="text-sm">
                        <p className="font-medium">{f.alias || "Anonymous"}</p>
                        <p className="text-muted-foreground">
                          {LANGUAGE_NAMES[f.language] ?? f.language}
                          {f.submitted_at ? ` · ${dateTime(f.submitted_at)}` : ""}
                        </p>
                      </div>
                      <div className="min-w-0 space-y-1.5">
                        <p className="tabular flex flex-wrap gap-x-4 gap-y-1 font-mono text-sm">
                          {KEYS.map((k) => (
                            <span key={k}>
                              <span className="font-sans text-muted-foreground">{RATING_LABELS[k]}</span>{" "}
                              {f.ratings[k] ?? "—"}
                            </span>
                          ))}
                          <span>
                            <span className="font-sans text-muted-foreground">Again</span>{" "}
                            {f.would_use_again ? "yes" : "no"}
                          </span>
                        </p>
                        {f.comments && (
                          <p className="break-words" lang={f.language} dir="auto">
                            {quote(f.comments, f.language)}
                          </p>
                        )}
                      </div>
                    </li>
                  ))}
                </ul>
              )}
            </section>
          </>
        ) : null}
      </div>
    </>
  );
}
