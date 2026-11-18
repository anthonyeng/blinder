"use client";

import { ArrowRightIcon, DoorOpenIcon, TriangleAlertIcon } from "lucide-react";
import Link from "next/link";
import { useCallback, useEffect, useState, type SetStateAction } from "react";
import { FrameDetail } from "@/components/frames/frame-detail";
import { FrameImage } from "@/components/frames/frame-image";
import { OutcomeBadge } from "@/components/questions/question-bits";
import { belongsTo, useAccounts, withAccount } from "@/lib/accounts";
import { apiJson } from "@/lib/api";
import { ago, clock, ms } from "@/lib/format";
import type { Alert, Frame, KeptFrame, Page, Question } from "@/lib/types";
import { useNow } from "@/lib/use-now";
import { cn } from "@/lib/utils";
import { useWsEvent } from "@/lib/ws";

/** GET `path` once (again when it changes); the data of an older path is never shown. */
function useInitial<T>(path: string): [T | null, (update: SetStateAction<T | null>) => void, string | null] {
  const [state, setState] = useState<{ path: string | null; data: T | null; error: string | null }>({
    path: null,
    data: null,
    error: null,
  });
  useEffect(() => {
    let alive = true;
    apiJson<T>(path)
      .then((d) => alive && setState({ path, data: d, error: null }))
      .catch(
        (e: unknown) =>
          alive && setState({ path, data: null, error: e instanceof Error ? e.message : "Could not load." }),
      );
    return () => {
      alive = false;
    };
  }, [path]);
  const setData = useCallback((update: SetStateAction<T | null>) => {
    setState((s) => ({
      ...s,
      data: typeof update === "function" ? (update as (prev: T | null) => T | null)(s.data) : update,
    }));
  }, []);
  const current = state.path === path;
  return [current ? state.data : null, setData, current ? state.error : null];
}

function Panel({
  title,
  action,
  children,
  testId,
}: {
  title: string;
  action?: React.ReactNode;
  children: React.ReactNode;
  testId?: string;
}) {
  return (
    <section
      className="min-w-0 rounded-xl border border-border bg-card p-4"
      aria-label={title}
      data-testid={testId}
    >
      <div className="mb-3 flex items-center justify-between gap-2">
        <h2 className="font-semibold">{title}</h2>
        {action}
      </div>
      {children}
    </section>
  );
}

/** The last few answers, newest first, updated live. */
export function RecentQuestions() {
  const { accountId } = useAccounts();
  const [page, setPage, error] = useInitial<Page<Question>>(withAccount("/api/questions?limit=5", accountId));
  useWsEvent("question", ({ question }) => {
    if (!belongsTo(question.user_id, accountId)) return;
    setPage((p) => ({
      items: [question, ...(p?.items ?? []).filter((q) => q.id !== question.id)].slice(0, 5),
      next_before: p?.next_before ?? null,
    }));
  });
  const items = page?.items ?? [];
  return (
    <Panel
      title="Latest answers"
      testId="recent-questions"
      action={
        <Link
          href="/questions"
          className="inline-flex min-h-7 items-center gap-1 rounded-sm px-1 text-sm text-muted-foreground hover:text-foreground"
        >
          All <ArrowRightIcon className="size-3.5" aria-hidden="true" />
        </Link>
      }
    >
      {error && <p className="text-sm text-destructive">{error}</p>}
      {!error && !items.length && <p className="text-sm text-muted-foreground">No questions asked yet.</p>}
      <ol className="space-y-3">
        {items.map((q) => (
          <li key={q.id} className="space-y-1">
            <div className="flex items-center justify-between gap-2 text-xs text-muted-foreground">
              <span className="tabular font-mono">{clock(q.asked_at)}</span>
              <span className="flex items-center gap-2">
                <span className="tabular font-mono">
                  {ms(q.latency_ms.first_audio ?? q.latency_ms.total)}
                </span>
                <OutcomeBadge q={q} />
              </span>
            </div>
            <p className="text-sm font-medium" lang={q.language} dir="auto">
              {q.question}
            </p>
            <p className="line-clamp-2 text-sm text-muted-foreground" lang={q.language} dir="auto">
              {q.answer}
            </p>
          </li>
        ))}
      </ol>
    </Panel>
  );
}

/** Door warnings sent by the phone (Core ML on the Neural Engine). */
export function AlertsList() {
  const { accountId } = useAccounts();
  const [page, setPage, error] = useInitial<{ items: Alert[] }>(
    withAccount("/api/alerts?limit=5", accountId),
  );
  const [newest, setNewest] = useState<string | null>(null);
  const now = useNow();
  useWsEvent("alert", ({ alert }) => {
    if (!belongsTo(alert.user_id, accountId)) return;
    setPage((p) => ({ items: [alert, ...(p?.items ?? []).filter((a) => a.id !== alert.id)].slice(0, 5) }));
    setNewest(alert.id);
  });
  const items = page?.items ?? [];
  const latest = items[0];
  return (
    <Panel title="Door alerts" testId="alerts">
      {error && <p className="text-sm text-destructive">{error}</p>}
      {!error && !items.length && (
        <p className="text-sm text-muted-foreground">
          None yet. The phone warns when a door is close and centred.
        </p>
      )}
      <p className="sr-only" aria-live="assertive">
        {latest && latest.id === newest ? `Door alert at ${clock(latest.at)}` : ""}
      </p>
      <ol className="space-y-1.5">
        {items.map((a) => (
          <li
            key={a.id}
            className={cn(
              "flex items-center gap-2.5 rounded-md px-2 py-1.5 text-sm",
              a.id === newest ? "animate-in bg-signal/10 fade-in-0" : "bg-raised",
            )}
          >
            {a.kind === "door" ? (
              <DoorOpenIcon className="size-4 shrink-0 text-signal" aria-hidden="true" />
            ) : (
              <TriangleAlertIcon className="size-4 shrink-0 text-signal" aria-hidden="true" />
            )}
            <span className="font-medium">{a.kind === "door" ? "Door ahead" : a.kind}</span>
            <span className="tabular font-mono text-xs text-muted-foreground">
              {Math.round(a.confidence * 100)}%
            </span>
            <span className="tabular ms-auto font-mono text-xs text-muted-foreground" title={clock(a.at)}>
              {now ? ago(a.at, now) : clock(a.at)}
            </span>
          </li>
        ))}
      </ol>
    </Panel>
  );
}

type StripItem = { kind: "ready"; frame: Frame } | { kind: "kept"; frame: KeptFrame };

/** The newest frames the server kept, as a horizontal strip. */
export function RecentFrames() {
  const { accountId } = useAccounts();
  const [page, , error] = useInitial<Page<Frame>>(withAccount("/api/frames?limit=12", accountId));
  const [live, setLive] = useState<StripItem[] | null>(null);
  const [selected, setSelected] = useState<Frame | null>(null);
  const items: StripItem[] = live ?? (page?.items ?? []).map((frame) => ({ kind: "ready" as const, frame }));

  useWsEvent("frame.kept", ({ frame }) => {
    if (!belongsTo(frame.user_id, accountId)) return;
    setLive((cur) => {
      const base = cur ?? items;
      if (base.some((i) => i.frame.id === frame.id)) return base;
      return [{ kind: "kept" as const, frame }, ...base].slice(0, 12);
    });
  });
  useWsEvent("frame.ready", ({ frame }) => {
    if (!belongsTo(frame.user_id, accountId)) return;
    setLive((cur) => {
      const base = cur ?? items;
      const i = base.findIndex((x) => x.frame.id === frame.id);
      if (i === -1) return [{ kind: "ready" as const, frame }, ...base].slice(0, 12);
      const next = [...base];
      next[i] = { kind: "ready", frame };
      return next;
    });
  });
  useWsEvent("frames.deleted", ({ ids }) => {
    const gone = new Set(ids);
    setLive((cur) => (cur ?? items).filter((x) => !gone.has(x.frame.id)));
  });

  return (
    <Panel
      title="Recently kept frames"
      testId="recent-frames"
      action={
        <Link
          href="/timeline"
          className="inline-flex min-h-7 items-center gap-1 rounded-sm px-1 text-sm text-muted-foreground hover:text-foreground"
        >
          Timeline <ArrowRightIcon className="size-3.5" aria-hidden="true" />
        </Link>
      }
    >
      {error && <p className="text-sm text-destructive">{error}</p>}
      {!error && !items.length && (
        <p className="text-sm text-muted-foreground">
          Nothing kept yet. The server keeps at most about one sharp, new frame per second.
        </p>
      )}
      <ol className="flex gap-2.5 overflow-x-auto pb-2" aria-label="Recently kept frames, newest first">
        {items.map((item) => (
          <li key={item.frame.id} className="w-32 shrink-0">
            {item.kind === "ready" ? (
              <button
                type="button"
                onClick={() => setSelected(item.frame)}
                className="block w-full rounded-md text-start"
                aria-label={`Open frame from ${clock(item.frame.captured_at)}`}
              >
                <FrameImage src={item.frame.image_url} alt="" className="aspect-square w-full rounded-md" />
                <span className="tabular mt-1 block font-mono text-xs">{clock(item.frame.captured_at)}</span>
                <span className="block truncate text-xs text-muted-foreground" dir="auto">
                  {item.frame.ocr_text || item.frame.objects.map((o) => o.label).join(", ") || "—"}
                </span>
              </button>
            ) : (
              <div aria-busy="true">
                <FrameImage
                  src={item.frame.image_url}
                  alt=""
                  className="aspect-square w-full rounded-md opacity-70"
                />
                <span className="tabular mt-1 block font-mono text-xs">{clock(item.frame.captured_at)}</span>
                <span className="block text-xs text-muted-foreground">processing…</span>
              </div>
            )}
          </li>
        ))}
      </ol>
      <FrameDetail frame={selected} open={selected !== null} onOpenChange={(o) => !o && setSelected(null)} />
    </Panel>
  );
}
