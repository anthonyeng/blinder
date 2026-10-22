"use client";

import { SearchIcon, XIcon } from "lucide-react";
import { useEffect, useMemo, useRef, useState } from "react";
import { FrameDetail } from "@/components/frames/frame-detail";
import { FrameRow, PendingFrameRow } from "@/components/frames/frame-row";
import { PageHeader } from "@/components/shell/console-shell";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Skeleton } from "@/components/ui/skeleton";
import { belongsTo, useAccounts } from "@/lib/accounts";
import { mmss } from "@/lib/format";
import type { Frame, KeptFrame } from "@/lib/types";
import { useServerConfig } from "@/lib/use-config";
import { usePagedList } from "@/lib/use-paged";
import { useWsEvent } from "@/lib/ws";

function useDebounced<T>(value: T, delay: number): T {
  const [v, setV] = useState(value);
  useEffect(() => {
    const t = setTimeout(() => setV(value), delay);
    return () => clearTimeout(t);
  }, [value, delay]);
  return v;
}

export function TimelineView() {
  const [query, setQuery] = useState("");
  const q = useDebounced(query.trim(), 300);
  const config = useServerConfig();
  const { accountId, ready } = useAccounts();

  return (
    <>
      <PageHeader
        title="Timeline"
        description={
          <>
            Frames the server kept, newest first: the text it read, the objects it found, and how long until
            it forgets each one
            {config ? ` (retention ${mmss(config.retention_seconds)})` : ""}.
          </>
        }
        actions={
          <form role="search" className="relative w-full sm:w-72" onSubmit={(e) => e.preventDefault()}>
            <label htmlFor="ocr-search" className="sr-only">
              Search the text read in frames
            </label>
            <SearchIcon
              className="pointer-events-none absolute start-2.5 top-1/2 size-4 -translate-y-1/2 text-muted-foreground"
              aria-hidden="true"
            />
            <Input
              id="ocr-search"
              type="search"
              placeholder="Search text read (OCR)"
              value={query}
              onChange={(e) => setQuery(e.target.value)}
              className="h-9 ps-8 pe-8"
            />
            {query && (
              <Button
                type="button"
                variant="ghost"
                size="icon-sm"
                className="absolute end-1 top-1/2 -translate-y-1/2"
                onClick={() => setQuery("")}
                aria-label="Clear search"
              >
                <XIcon />
              </Button>
            )}
          </form>
        }
      />
      {/* A new account starts a fresh list (nothing from the previous account lingers). */}
      {ready && <TimelineList key={accountId ?? "all"} q={q} accountId={accountId} />}
    </>
  );
}

function TimelineList({ q, accountId }: { q: string; accountId: string | null }) {
  const list = usePagedList<Frame>("/api/frames", { q: q || undefined, user_id: accountId ?? undefined });
  const [pending, setPending] = useState<KeptFrame[]>([]);
  const [fresh, setFresh] = useState<Set<string>>(new Set());
  const [selected, setSelected] = useState<Frame | null>(null);
  const [announcement, setAnnouncement] = useState("");
  const sentinel = useRef<HTMLDivElement>(null);
  const { loadMore, hasMore, loading } = list;

  const matches = (f: Frame) => !q || f.ocr_text.toLowerCase().includes(q.toLowerCase());

  useWsEvent("frame.kept", ({ frame }) => {
    if (q || !belongsTo(frame.user_id, accountId)) return;
    setPending((p) => (p.some((x) => x.id === frame.id) ? p : [frame, ...p].slice(0, 10)));
  });

  useWsEvent("frame.ready", ({ frame }) => {
    if (!belongsTo(frame.user_id, accountId)) return;
    setPending((p) => p.filter((x) => x.id !== frame.id));
    if (!matches(frame)) return;
    list.setItems((prev) => {
      const i = prev.findIndex((f) => f.id === frame.id);
      if (i !== -1) {
        const next = [...prev];
        next[i] = frame;
        return next;
      }
      return [frame, ...prev].sort((a, b) => b.captured_at.localeCompare(a.captured_at));
    });
    setFresh((s) => new Set(s).add(frame.id));
  });

  useWsEvent("frames.deleted", ({ ids, count }) => {
    const gone = new Set(ids);
    list.setItems((prev) => prev.filter((f) => !gone.has(f.id)));
    setPending((p) => p.filter((x) => !gone.has(x.id)));
    setSelected((cur) => (cur && gone.has(cur.id) ? null : cur));
    setAnnouncement(`${count} old frame${count === 1 ? "" : "s"} deleted by the retention job.`);
  });

  // Infinite scroll: load the next page when the sentinel scrolls into view.
  useEffect(() => {
    const el = sentinel.current;
    if (!el) return;
    const io = new IntersectionObserver(
      (entries) => {
        if (entries.some((e) => e.isIntersecting)) loadMore();
      },
      { rootMargin: "600px 0px" },
    );
    io.observe(el);
    return () => io.disconnect();
  }, [loadMore, hasMore, loading]);

  const visiblePending = useMemo(
    () => pending.filter((p) => !list.items.some((f) => f.id === p.id)),
    [pending, list.items],
  );

  return (
    <>
      <p className="sr-only" role="status" aria-live="polite">
        {announcement}
      </p>
      <div className="max-w-6xl px-3 py-4 sm:px-6">
        {list.error && (
          <p role="alert" className="mb-4 text-destructive">
            {list.error}{" "}
            <Button variant="link" className="h-auto p-0" onClick={list.reload}>
              Retry
            </Button>
          </p>
        )}
        <ol className="space-y-2" aria-label="Stored frames, newest first">
          {visiblePending.map((f) => (
            <PendingFrameRow key={`p-${f.id}`} frame={f} />
          ))}
          {list.items.map((f) => (
            <FrameRow key={f.id} frame={f} onOpen={setSelected} highlight={fresh.has(f.id)} />
          ))}
        </ol>
        {list.loading && (
          <div className="mt-2 space-y-2" aria-hidden="true">
            {Array.from({ length: list.items.length ? 2 : 5 }, (_, i) => (
              <Skeleton key={i} className="h-36 w-full md:h-32" />
            ))}
          </div>
        )}
        {!list.loading && !list.items.length && !visiblePending.length && !list.error && (
          <div className="mx-auto max-w-md py-16 text-center">
            <p className="text-lg font-semibold">
              {q ? `No frame text matches “${q}”` : "Nothing stored right now"}
            </p>
            <p className="mt-1 text-muted-foreground">
              {q
                ? "Search looks only at text read in frames the server still remembers."
                : accountId
                  ? "This account's frames appear here as its phone streams. Old frames are deleted automatically."
                  : "Frames appear here as phones stream. Old frames are deleted automatically."}
            </p>
          </div>
        )}
        <div ref={sentinel} aria-hidden="true" />
        {!list.loading && list.items.length > 0 && (
          <div className="mt-4 flex justify-center">
            {list.hasMore ? (
              <Button variant="outline" onClick={list.loadMore}>
                Load older frames
              </Button>
            ) : (
              <p className="text-sm text-muted-foreground">That is everything the server still remembers.</p>
            )}
          </div>
        )}
      </div>
      <FrameDetail frame={selected} open={selected !== null} onOpenChange={(o) => !o && setSelected(null)} />
    </>
  );
}
