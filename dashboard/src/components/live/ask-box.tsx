"use client";

import { LoaderCircleIcon, SendHorizontalIcon } from "lucide-react";
import { useRef, useState, type FormEvent } from "react";
import { ConfidenceBar } from "@/components/questions/confidence-bar";
import { latencySegments } from "@/components/questions/latency-bar";
import { modelName } from "@/components/questions/question-bits";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { accountLabel, useAccounts } from "@/lib/accounts";
import { apiFetch } from "@/lib/api";
import { ms } from "@/lib/format";
import { readNdjson } from "@/lib/ndjson";
import type { AskEvent, Language, LatencyMs } from "@/lib/types";
import { useConfidenceThreshold } from "@/lib/use-config";
import { cn } from "@/lib/utils";

type LangChoice = Language | "auto";

const LANGS: { value: LangChoice; label: string }[] = [
  { value: "auto", label: "Auto" },
  { value: "en", label: "EN" },
  { value: "fr", label: "FR" },
  { value: "ar", label: "AR" },
];

/** Questions people actually ask on a walk; clicking one fills the box. */
const EXAMPLES: { text: string; lang: Language }[] = [
  { text: "What's in front of me?", lang: "en" },
  { text: "What did that sign say?", lang: "en" },
  { text: "Is there a door ahead?", lang: "en" },
  { text: "Qu'est-ce qui était écrit sur le panneau ?", lang: "fr" },
  { text: "ماذا يوجد أمامي؟", lang: "ar" },
];

interface Run {
  question: string;
  meta: Extract<AskEvent, { type: "meta" }> | null;
  sentences: string[];
  done: { latency: LatencyMs; safetyHits: number } | null;
  error: string | null;
  audioChunks: number;
}

/**
 * Ask the server a question as the phone would, without audio (audio: false), and
 * show the NDJSON stream as it arrives. Answers come only from frames in memory, and
 * only from the chosen account's camera: the server needs `user_id` from the dashboard.
 */
export function AskBox() {
  const { accountId, accountById } = useAccounts();
  const [question, setQuestion] = useState("");
  const [lang, setLang] = useState<LangChoice>("auto");
  const [run, setRun] = useState<Run | null>(null);
  const [busy, setBusy] = useState(false);
  const abortRef = useRef<AbortController | null>(null);
  const inputRef = useRef<HTMLInputElement>(null);
  const threshold = useConfidenceThreshold();

  async function ask(e: FormEvent) {
    e.preventDefault();
    const text = question.trim();
    if (!text || busy || !accountId) return;
    abortRef.current?.abort();
    const controller = new AbortController();
    abortRef.current = controller;
    setBusy(true);
    setRun({ question: text, meta: null, sentences: [], done: null, error: null, audioChunks: 0 });
    try {
      const res = await apiFetch("/api/ask", {
        method: "POST",
        json: { question: text, language: lang === "auto" ? null : lang, audio: false, user_id: accountId },
        signal: controller.signal,
      });
      if (!res.body) throw new Error("The server sent no answer stream.");
      for await (const ev of readNdjson<AskEvent>(res.body)) {
        setRun((r) => {
          if (!r) return r;
          switch (ev.type) {
            case "meta":
              return { ...r, meta: ev };
            case "text":
              return { ...r, sentences: [...r.sentences, ev.text] };
            case "audio":
              return { ...r, audioChunks: r.audioChunks + 1 };
            case "done":
              return { ...r, done: { latency: ev.latency_ms, safetyHits: ev.safety_hits } };
            case "error":
              return { ...r, error: ev.text || ev.code, sentences: [...r.sentences] };
            default:
              return r;
          }
        });
      }
    } catch (err) {
      if (controller.signal.aborted) return;
      setRun((r) => (r ? { ...r, error: err instanceof Error ? err.message : "Request failed." } : r));
    } finally {
      if (abortRef.current === controller) setBusy(false);
    }
  }

  const answerLang = run?.meta?.language;
  const account = accountById(accountId);

  return (
    <section className="rounded-xl border border-border bg-card p-4" aria-labelledby="ask-title">
      <h2 id="ask-title" className="font-semibold">
        Ask a test question
      </h2>
      <p id="ask-hint" className="mt-0.5 text-sm text-muted-foreground">
        {accountId ? (
          <>
            Searches the camera of{" "}
            <span className="font-medium text-foreground">
              {account ? accountLabel(account) : `account ${accountId.slice(0, 8)}`}
            </span>
            . Text only; the phone gets the same answer spoken.
          </>
        ) : (
          "Pick an account at the top first: every answer comes from one account's camera."
        )}
      </p>
      <form onSubmit={ask} className="mt-3 space-y-2.5">
        <label htmlFor="ask-input" className="sr-only">
          Question
        </label>
        <div className="flex gap-2">
          <Input
            ref={inputRef}
            id="ask-input"
            value={question}
            onChange={(e) => setQuestion(e.target.value)}
            placeholder="What did that sign say?"
            maxLength={500}
            dir="auto"
            className="h-9"
            disabled={!accountId}
            aria-describedby="ask-hint"
          />
          <Button
            type="submit"
            disabled={busy || !question.trim() || !accountId}
            className="h-9"
            aria-label="Ask"
          >
            {busy ? <LoaderCircleIcon className="animate-spin" /> : <SendHorizontalIcon />}
            <span className="hidden sm:inline">Ask</span>
          </Button>
        </div>
        <fieldset className="flex flex-wrap items-center gap-1">
          <legend className="sr-only">Language</legend>
          {LANGS.map((l) => (
            <label
              key={l.value}
              className={cn(
                "cursor-pointer rounded-sm border px-2 py-0.5 text-xs font-medium has-[:focus-visible]:outline-2 has-[:focus-visible]:outline-ring",
                lang === l.value
                  ? "border-foreground bg-foreground text-background"
                  : "border-border text-muted-foreground hover:text-foreground",
              )}
            >
              <input
                type="radio"
                name="ask-lang"
                value={l.value}
                checked={lang === l.value}
                onChange={() => setLang(l.value)}
                className="sr-only"
              />
              {l.label}
            </label>
          ))}
        </fieldset>
      </form>

      {!run && accountId && (
        <div className="mt-4 border-t border-border pt-3">
          <p className="mb-2 text-xs font-medium text-muted-foreground">Try one</p>
          <ul className="flex flex-wrap gap-1.5" aria-label="Example questions">
            {EXAMPLES.map((ex) => (
              <li key={ex.text}>
                <button
                  type="button"
                  lang={ex.lang}
                  dir="auto"
                  onClick={() => {
                    setQuestion(ex.text);
                    inputRef.current?.focus();
                  }}
                  className="rounded-full border border-border bg-raised px-3 py-1 text-sm transition-colors hover:border-foreground/40 hover:bg-card"
                >
                  {ex.text}
                </button>
              </li>
            ))}
          </ul>
        </div>
      )}

      {run && (
        <div
          className="mt-4 space-y-2.5 border-t border-border pt-3"
          aria-live="polite"
          data-testid="ask-result"
        >
          {run.meta && (
            <div className="flex flex-wrap items-center gap-x-3 gap-y-1 text-xs text-muted-foreground">
              <ConfidenceBar value={run.meta.confidence} threshold={threshold} />
              <span>{run.meta.intent}</span>
              <span>{run.meta.said_not_sure ? "not sure · no model call" : modelName(run.meta.model)}</span>
              <span>
                {run.meta.frame_ids.length} frame{run.meta.frame_ids.length === 1 ? "" : "s"}
              </span>
            </div>
          )}
          <p className="text-[1.05rem] leading-snug" lang={answerLang} dir="auto">
            {run.sentences.join(" ") ||
              (busy && !run.error ? <span className="text-muted-foreground">Thinking…</span> : null)}
          </p>
          {run.error && (
            <p role="alert" className="text-sm text-destructive">
              {run.error}
            </p>
          )}
          {run.done && (
            <p className="tabular text-xs text-muted-foreground">
              {latencySegments(run.done.latency)
                .filter((s) => s.key !== "rest")
                .map((s) => `${s.label} ${ms(s.duration)}`)
                .join(" · ")}
              {run.done.latency.total != null && ` · total ${ms(run.done.latency.total)}`}
              {run.done.safetyHits > 0 && ` · ${run.done.safetyHits} sentence(s) filtered`}
            </p>
          )}
        </div>
      )}
    </section>
  );
}
