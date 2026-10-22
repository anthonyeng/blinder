"use client";

import { Sheet, SheetContent, SheetDescription, SheetHeader, SheetTitle } from "@/components/ui/sheet";
import { accountLabel, useAccounts } from "@/lib/accounts";
import { dateTime, LANGUAGE_NAMES, ms, quote } from "@/lib/format";
import { FIRST_AUDIO_TARGET_MS, type Question } from "@/lib/types";
import { ConfidenceBar } from "./confidence-bar";
import { LatencyBar, LatencyLegend } from "./latency-bar";
import { OutcomeBadge, SafetyHits, UsedFrames, modelName } from "./question-bits";

export function QuestionDetail({
  question: q,
  threshold,
  open,
  onOpenChange,
}: {
  question: Question | null;
  threshold: number;
  open: boolean;
  onOpenChange: (open: boolean) => void;
}) {
  const { accountById } = useAccounts();
  const owner = q?.user_id ? accountById(q.user_id) : undefined;
  return (
    <Sheet open={open} onOpenChange={onOpenChange}>
      <SheetContent className="w-full overflow-y-auto sm:max-w-xl">
        {q && (
          <>
            <SheetHeader className="border-b border-border">
              <SheetTitle className="text-lg">Question · {dateTime(q.asked_at)}</SheetTitle>
              <SheetDescription>
                {q.user_id && `${owner ? accountLabel(owner) : `Account ${q.user_id.slice(0, 8)}`} · `}
                {LANGUAGE_NAMES[q.language] ?? q.language}
                {q.intent ? ` · intent: ${q.intent}` : ""}
              </SheetDescription>
            </SheetHeader>
            <div className="space-y-6 px-4 pb-8">
              <section>
                <h3 className="mb-1 text-sm font-semibold text-muted-foreground">Asked</h3>
                <p className="text-lg leading-snug" lang={q.language} dir="auto">
                  {quote(q.question, q.language)}
                </p>
              </section>
              <section>
                <h3 className="mb-1 flex items-center gap-2 text-sm font-semibold text-muted-foreground">
                  Answered <OutcomeBadge q={q} /> <SafetyHits hits={q.safety_hits} />
                </h3>
                <p className="text-lg leading-snug" lang={q.language} dir="auto">
                  {q.answer || "—"}
                </p>
                {q.error && <p className="mt-2 text-sm text-signal">Error: {q.error}</p>}
              </section>
              <section>
                <h3 className="mb-2 text-sm font-semibold text-muted-foreground">Confidence</h3>
                <ConfidenceBar value={q.confidence} threshold={threshold} />
                <p className="mt-1.5 text-sm text-muted-foreground">
                  {q.said_not_sure
                    ? "Below the threshold: the server said “I’m not sure” and did not call the model."
                    : `Above the threshold: answered by ${modelName(q.model_used)}.`}
                </p>
              </section>
              <section>
                <h3 className="mb-2 text-sm font-semibold text-muted-foreground">Frames used</h3>
                <UsedFrames q={q} size="lg" />
              </section>
              <section>
                <h3 className="mb-2 text-sm font-semibold text-muted-foreground">Time per step</h3>
                <LatencyBar latency={q.latency_ms} fill className="mb-3" />
                <LatencyLegend latency={q.latency_ms} />
                <dl className="mt-3 grid grid-cols-[1fr_auto] gap-x-4 gap-y-1 text-sm">
                  <dt className="text-muted-foreground">Request → first audio (server)</dt>
                  <dd className="tabular font-mono">{ms(q.latency_ms.first_audio)}</dd>
                  <dt className="text-muted-foreground">Server total</dt>
                  <dd className="tabular font-mono">{ms(q.latency_ms.total)}</dd>
                  <dt className="text-muted-foreground">End of speech → first audio (phone)</dt>
                  <dd className="tabular font-mono">{ms(q.client_timing?.speech_end_to_first_audio_ms)}</dd>
                  <dt className="text-muted-foreground">Target</dt>
                  <dd className="tabular font-mono">{ms(FIRST_AUDIO_TARGET_MS)}</dd>
                </dl>
              </section>
            </div>
          </>
        )}
      </SheetContent>
    </Sheet>
  );
}
