"use client";

import { useState } from "react";
import { PageHeader } from "@/components/shell/console-shell";
import { ConfidenceBar } from "@/components/questions/confidence-bar";
import { LatencyBar } from "@/components/questions/latency-bar";
import { OutcomeBadge, SafetyHits, UsedFrames } from "@/components/questions/question-bits";
import { QuestionDetail } from "@/components/questions/question-detail";
import { Button } from "@/components/ui/button";
import { Skeleton } from "@/components/ui/skeleton";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table";
import { belongsTo, useAccounts } from "@/lib/accounts";
import { clock, ms } from "@/lib/format";
import type { Question } from "@/lib/types";
import { useConfidenceThreshold } from "@/lib/use-config";
import { usePagedList } from "@/lib/use-paged";
import { cn } from "@/lib/utils";
import { useWsEvent } from "@/lib/ws";

const LANG_SHORT: Record<string, string> = { en: "EN", fr: "FR", ar: "AR" };

export function QuestionsView() {
  const { accountId, ready } = useAccounts();
  // The list waits until the browser knows the chosen account; a new account starts a fresh
  // list (nothing from the previous account lingers).
  if (!ready) return <PageHeader title="Questions" />;
  return <QuestionsList key={accountId ?? "all"} accountId={accountId} />;
}

function QuestionsList({ accountId }: { accountId: string | null }) {
  const list = usePagedList<Question>("/api/questions", { user_id: accountId ?? undefined });
  const threshold = useConfidenceThreshold();
  const [selected, setSelected] = useState<Question | null>(null);
  const [fresh, setFresh] = useState<Set<string>>(new Set());

  useWsEvent("question", ({ question }) => {
    if (!belongsTo(question.user_id, accountId)) return;
    list.setItems((prev) => {
      const i = prev.findIndex((q) => q.id === question.id);
      if (i === -1) return [question, ...prev];
      const next = [...prev];
      next[i] = question;
      return next;
    });
    setFresh((s) => new Set(s).add(question.id));
    setSelected((cur) => (cur?.id === question.id ? question : cur));
  });

  const notSure = list.items.filter((q) => q.said_not_sure).length;

  return (
    <>
      <PageHeader
        title="Questions"
        description={
          accountId
            ? "Everything this account's phone asked, what Blinder answered, which frames it used, and how long each step took."
            : "Everything the phones asked, what Blinder answered, which frames it used, and how long each step took."
        }
        actions={
          list.items.length > 0 && (
            <p className="tabular text-sm text-muted-foreground" aria-live="polite">
              {list.items.length} loaded · {notSure} answered “I’m not sure”
            </p>
          )
        }
      />
      <div className="px-3 py-4 sm:px-6">
        {list.error && (
          <p role="alert" className="mb-4 text-destructive">
            {list.error}{" "}
            <Button variant="link" className="h-auto p-0" onClick={list.reload}>
              Retry
            </Button>
          </p>
        )}
        <Table className="min-w-[60rem]">
          <TableHeader>
            <TableRow className="hover:bg-transparent">
              <TableHead className="w-20">Time</TableHead>
              <TableHead className="w-12">Lang</TableHead>
              <TableHead>Question and answer</TableHead>
              <TableHead className="w-36">Confidence</TableHead>
              <TableHead className="w-32">Answered by</TableHead>
              <TableHead className="w-36">Frames</TableHead>
              <TableHead className="w-44">Latency (server)</TableHead>
              <TableHead className="w-24 text-end">Phone</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {list.items.map((q) => (
              <TableRow
                key={q.id}
                data-testid="question-row"
                className={cn(
                  "cursor-pointer align-top",
                  fresh.has(q.id) && "animate-in duration-300 fade-in-0 slide-in-from-top-1",
                )}
                onClick={() => setSelected(q)}
              >
                <TableCell className="tabular pt-3 font-mono text-xs text-muted-foreground">
                  {clock(q.asked_at)}
                </TableCell>
                <TableCell className="pt-3 text-xs font-semibold">
                  {LANG_SHORT[q.language] ?? q.language}
                </TableCell>
                <TableCell className="max-w-[28rem] py-2.5 whitespace-normal">
                  <button
                    type="button"
                    className="block w-full text-start"
                    onClick={(e) => {
                      e.stopPropagation();
                      setSelected(q);
                    }}
                  >
                    <span className="block font-medium" lang={q.language} dir="auto">
                      {q.question}
                    </span>
                    <span
                      className="mt-0.5 line-clamp-2 block text-muted-foreground"
                      lang={q.language}
                      dir="auto"
                    >
                      {q.answer || "—"}
                    </span>
                  </button>
                </TableCell>
                <TableCell className="pt-3">
                  <ConfidenceBar value={q.confidence} threshold={threshold} />
                </TableCell>
                <TableCell className="space-y-1 pt-2.5">
                  <OutcomeBadge q={q} />
                  <SafetyHits hits={q.safety_hits} />
                </TableCell>
                <TableCell className="pt-2">
                  <UsedFrames q={q} />
                </TableCell>
                <TableCell className="pt-3">
                  <LatencyBar latency={q.latency_ms} />
                </TableCell>
                <TableCell
                  className="tabular pt-3 text-end font-mono text-xs text-muted-foreground"
                  title="End of speech to first audio, measured on the phone"
                >
                  {ms(q.client_timing?.speech_end_to_first_audio_ms)}
                </TableCell>
              </TableRow>
            ))}
            {list.loading &&
              Array.from({ length: list.items.length ? 2 : 6 }, (_, i) => (
                <TableRow key={`s${i}`} className="hover:bg-transparent">
                  <TableCell colSpan={8}>
                    <Skeleton className="h-10 w-full" />
                  </TableCell>
                </TableRow>
              ))}
          </TableBody>
        </Table>
        {!list.loading && !list.items.length && !list.error && (
          <div className="mx-auto max-w-md py-16 text-center">
            <p className="text-lg font-semibold">No questions yet</p>
            <p className="mt-1 text-muted-foreground">
              Ask one from the phone, or use “Ask a test question” on the Live page.
            </p>
          </div>
        )}
        {list.hasMore && !list.loading && list.items.length > 0 && (
          <div className="mt-4 flex justify-center">
            <Button variant="outline" onClick={list.loadMore}>
              Load older questions
            </Button>
          </div>
        )}
      </div>
      <QuestionDetail
        question={selected}
        threshold={threshold}
        open={selected !== null}
        onOpenChange={(o) => !o && setSelected(null)}
      />
    </>
  );
}
