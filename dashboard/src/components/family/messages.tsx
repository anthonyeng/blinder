"use client";

import { ArrowUpIcon, CheckCheckIcon, CheckIcon, ClockIcon, MessageCircleIcon } from "lucide-react";
import { useCallback, useEffect, useRef, useState, type FormEvent, type KeyboardEvent } from "react";
import { PanelCard, Quiet } from "@/components/family/panel-card";
import { FormError } from "@/components/family/ui";
import { MESSAGE_MAX, panel, possessive, usePolled, type Message } from "@/lib/family-panel";
import { firstName } from "@/lib/family";
import { cn } from "@/lib/utils";

const MESSAGES_POLL_MS = 5000;

function time(iso: string): string {
  const d = new Date(iso);
  const today = new Date();
  const sameDay = d.toDateString() === today.toDateString();
  return new Intl.DateTimeFormat(undefined, {
    ...(sameDay ? {} : { weekday: "short" }),
    hour: "2-digit",
    minute: "2-digit",
  }).format(d);
}

function Ticks({ m }: { m: Message }) {
  if (m.spoken_at)
    return (
      <span className="inline-flex items-center gap-1 text-primary">
        <CheckCheckIcon className="size-3.5" aria-hidden="true" /> Spoken
      </span>
    );
  if (m.delivered_at)
    return (
      <span className="inline-flex items-center gap-1">
        <CheckIcon className="size-3.5" aria-hidden="true" /> Delivered
      </span>
    );
  return (
    <span className="inline-flex items-center gap-1">
      <ClockIcon className="size-3.5" aria-hidden="true" /> Sent
    </span>
  );
}

function Bubble({ m, name }: { m: Message; name: string }) {
  const outgoing = m.direction === "to_person";
  const rtl = /[֐-ࣿ]/.test(m.text);
  return (
    <li className={cn("flex flex-col", outgoing ? "items-end" : "items-start")}>
      {outgoing && !m.mine && (
        <span className="mb-0.5 px-3 text-xs text-muted-foreground">{firstName(m.sender_name)}</span>
      )}
      {!outgoing && <span className="mb-0.5 px-3 text-xs text-muted-foreground">{name} · voice reply</span>}
      <p
        dir={rtl ? "rtl" : "auto"}
        className={cn(
          "max-w-[85%] rounded-[1.25rem] px-4 py-2 text-[0.9375rem] leading-snug break-words whitespace-pre-wrap",
          outgoing
            ? m.mine
              ? "rounded-br-md bg-[#0071e3] text-white dark:bg-[#0a84ff]"
              : "rounded-br-md bg-[#0071e3]/75 text-white"
            : "rounded-bl-md bg-secondary text-foreground",
        )}
      >
        {m.text}
      </p>
      <span className="mt-1 flex items-center gap-2 px-3 text-xs text-muted-foreground">
        <time dateTime={m.created_at}>{time(m.created_at)}</time>
        {outgoing && <Ticks m={m} />}
      </span>
    </li>
  );
}

/** "Talk to them": typed messages the iPhone speaks out loud, and the person's voice replies. */
export function MessagesCard({ personId, name }: { personId: string; name: string }) {
  const fetcher = useCallback(() => panel.messages(personId, 50), [personId]);
  const thread = usePolled(fetcher, MESSAGES_POLL_MS);
  const [text, setText] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const list = useRef<HTMLOListElement>(null);
  const lastId = useRef<string | null>(null);
  const marking = useRef(false);
  const messages = thread.data?.messages ?? null;
  const setThread = thread.setData;
  const id = `messages-${personId}`;

  // Keep the newest message in view when one arrives.
  useEffect(() => {
    const newest = messages?.at(-1)?.id ?? null;
    if (newest && newest !== lastId.current && list.current) {
      list.current.scrollTop = list.current.scrollHeight;
    }
    lastId.current = newest;
  }, [messages]);

  // Replies count as read once the thread is on screen.
  useEffect(() => {
    if (!messages || marking.current) return;
    const unread = messages.some((m) => m.direction === "from_person" && !m.read_at);
    if (!unread || document.visibilityState !== "visible") return;
    marking.current = true;
    panel
      .markRead(personId)
      .then(() => {
        const at = new Date().toISOString();
        setThread((prev) =>
          prev
            ? {
                messages: prev.messages.map((m) =>
                  m.direction === "from_person" && !m.read_at ? { ...m, read_at: at } : m,
                ),
              }
            : prev,
        );
      })
      .catch(() => undefined)
      .finally(() => {
        marking.current = false;
      });
  }, [messages, personId, setThread]);

  async function send(e?: FormEvent) {
    e?.preventDefault();
    const body = text.trim();
    if (!body || busy) return;
    setBusy(true);
    setError(null);
    try {
      const sent = await panel.send(personId, body);
      setText("");
      setThread((prev) => ({
        messages: [...(prev?.messages ?? []).filter((m) => m.id !== sent.id), sent],
      }));
    } catch (err) {
      setError(err instanceof Error ? err.message : "The message was not sent.");
    } finally {
      setBusy(false);
    }
  }

  function onKeyDown(e: KeyboardEvent<HTMLTextAreaElement>) {
    if (e.key === "Enter" && !e.shiftKey && !e.nativeEvent.isComposing) {
      e.preventDefault();
      void send();
    }
  }

  const left = MESSAGE_MAX - text.length;

  return (
    <PanelCard icon={<MessageCircleIcon className="size-5" />} title={`Talk to ${name}`} labelledBy={id}>
      <p className="-mt-2 mb-4 text-[0.9375rem] text-muted-foreground">
        {possessive(name)} iPhone reads your message out loud; {name} can answer by voice.
      </p>
      {messages === null ? (
        thread.error ? (
          <Quiet role="alert">{thread.error}</Quiet>
        ) : (
          <div className="h-40 animate-pulse rounded-2xl bg-black/[0.04] dark:bg-white/[0.06]" />
        )
      ) : messages.length === 0 ? (
        <div className="grid h-32 place-items-center rounded-2xl bg-background/60 px-6 text-center">
          <Quiet>No messages yet. Write the first one below.</Quiet>
        </div>
      ) : (
        <ol
          ref={list}
          aria-label={`Messages with ${name}`}
          className="max-h-[26rem] space-y-3 overflow-y-auto overscroll-contain rounded-2xl bg-background/60 p-3 sm:p-4"
        >
          {messages.map((m) => (
            <Bubble key={m.id} m={m} name={name} />
          ))}
        </ol>
      )}

      <form onSubmit={send} className="mt-4">
        <label htmlFor={`${id}-text`} className="sr-only">
          Message to {name}
        </label>
        <div className="flex items-end gap-2 rounded-[1.4rem] bg-card py-1.5 pr-1.5 pl-4 ring-1 ring-black/[0.1] focus-within:ring-2 focus-within:ring-primary dark:ring-white/[0.14]">
          <textarea
            id={`${id}-text`}
            value={text}
            maxLength={MESSAGE_MAX}
            rows={1}
            dir="auto"
            onChange={(e) => setText(e.target.value)}
            onKeyDown={onKeyDown}
            placeholder={`Message ${name}`}
            aria-describedby={`${id}-count`}
            className="[field-sizing:content] max-h-36 min-h-9 flex-1 resize-none bg-transparent py-1.5 text-[1rem] leading-snug outline-none placeholder:text-muted-foreground/70"
          />
          <button
            type="submit"
            disabled={busy || !text.trim()}
            aria-label="Send"
            className="grid size-9 shrink-0 place-items-center rounded-full bg-primary text-primary-foreground transition-opacity disabled:opacity-35"
          >
            <ArrowUpIcon className="size-5" strokeWidth={2.4} aria-hidden="true" />
          </button>
        </div>
        <p
          id={`${id}-count`}
          className={cn(
            "mt-1.5 px-4 text-end text-xs tabular-nums",
            left < 50 ? "text-[#c93400] dark:text-[#ff9f0a]" : "text-muted-foreground",
          )}
        >
          {left} characters left · Enter sends, Shift+Enter for a new line
        </p>
        <FormError>{error}</FormError>
      </form>
    </PanelCard>
  );
}
