"use client";

import { useEffect, useId, useRef, useState, type ReactNode } from "react";
import { pickPhone, useAccounts } from "@/lib/accounts";
import {
  FADE_MS,
  HOLD_MS,
  itemName,
  setItemNameLanguage,
  useDetections,
  useItemNameLanguage,
  where,
} from "@/lib/detections";
import type { Language } from "@/lib/types";
import { cn } from "@/lib/utils";
import { useLiveStatus } from "@/lib/ws";

const NAME_LANGS: { value: Language; label: string }[] = [
  { value: "en", label: "EN" },
  { value: "fr", label: "FR" },
  { value: "ar", label: "AR" },
];

const WHERE_LABEL = { left: "left", ahead: "ahead", right: "right", around: "in view" } as const;

/** Screen readers hear the list at most this often, and only when it changes. */
const ANNOUNCE_EVERY_MS = 4000;

/**
 * What the shown phone detects right now (the same packets as the boxes on the video):
 * name, rough position from the box centre, confidence. Empties about 1.5 s after the
 * phone stops sending.
 */
export function DetectedNow() {
  const status = useLiveStatus();
  const { accountId } = useAccounts();
  const phone = pickPhone(status?.phones, accountId);
  return (
    <DetectedNowList
      identity={phone?.identity ?? null}
      empty={
        phone
          ? "Nothing detected right now. The phone names everyday objects and the items in Sighter's list as it sees them."
          : "No phone is streaming for this view."
      }
    />
  );
}

/** The list for one phone (LiveKit identity), with the item-name language switch. */
export function DetectedNowList({
  identity,
  empty,
  title = "Detected now",
  className,
}: {
  identity: string | null;
  /** Shown while nothing is detected. */
  empty: ReactNode;
  title?: string;
  className?: string;
}) {
  const received = useDetections(identity);
  const lang = useItemNameLanguage();
  const titleId = useId();
  const [expired, setExpired] = useState<typeof received>(null);

  // Re-render once the packet has faded, so the list empties when the phone goes quiet.
  useEffect(() => {
    if (!received) return;
    const left = received.at + HOLD_MS + FADE_MS - performance.now();
    const t = setTimeout(() => setExpired(received), Math.max(0, left));
    return () => clearTimeout(t);
  }, [received]);

  const fresh = received && expired !== received ? received : null;
  const items = fresh ? [...fresh.packet.items].sort((a, b) => b.conf - a.conf) : [];
  const spoken = items.map((i) => `${itemName(i.id, lang)} ${WHERE_LABEL[where(i.box)]}`).join(", ");

  // Throttled announcement: polite, at most every few seconds, only when the list changed.
  const [announcement, setAnnouncement] = useState("");
  const lastAt = useRef(0);
  const lastText = useRef("");
  useEffect(() => {
    const text = spoken ? `${title}: ${spoken}.` : "";
    if (!text || text === lastText.current) return;
    const wait = Math.max(0, lastAt.current + ANNOUNCE_EVERY_MS - Date.now());
    const t = setTimeout(() => {
      lastAt.current = Date.now();
      lastText.current = text;
      setAnnouncement(text);
    }, wait);
    return () => clearTimeout(t);
  }, [spoken, title]);

  return (
    <section className={cn("rounded-2xl bg-card p-5 shadow-card", className)} aria-labelledby={titleId}>
      <div className="mb-3 flex flex-wrap items-center justify-between gap-2">
        <h2 id={titleId} className="font-semibold">
          {title}
        </h2>
        <fieldset className="flex items-center gap-1">
          <legend className="sr-only">Item names in</legend>
          {NAME_LANGS.map((l) => (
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
                name={`item-names-${titleId}`}
                value={l.value}
                checked={lang === l.value}
                onChange={() => setItemNameLanguage(l.value)}
                className="sr-only"
                aria-label={`Item names in ${l.label}`}
              />
              {l.label}
            </label>
          ))}
        </fieldset>
      </div>
      {items.length === 0 ? (
        <p className="text-sm text-muted-foreground">{empty}</p>
      ) : (
        <ul className="space-y-1.5" data-testid="detected-now">
          {items.map((i, k) => (
            <li
              key={`${i.id}-${k}`}
              className="flex items-baseline gap-2 rounded-md bg-raised px-2 py-1.5 text-sm"
            >
              <span className="font-medium" lang={lang} dir="auto">
                {itemName(i.id, lang)}
              </span>
              <span className="text-muted-foreground">{WHERE_LABEL[where(i.box)]}</span>
              <span className="tabular ms-auto font-mono text-xs text-muted-foreground">
                {Math.round(i.conf * 100)}%
              </span>
              <span className="sr-only">{i.src === "yolo" ? "object detector" : "scene match"}</span>
            </li>
          ))}
        </ul>
      )}
      <p className="sr-only" aria-live="polite">
        {announcement}
      </p>
    </section>
  );
}
