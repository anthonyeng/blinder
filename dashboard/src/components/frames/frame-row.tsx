"use client";

import { LoaderCircleIcon, SunIcon, UserRoundXIcon } from "lucide-react";
import { clock, num } from "@/lib/format";
import type { Frame, KeptFrame } from "@/lib/types";
import { cn } from "@/lib/utils";
import { Decay } from "./decay";
import { FrameImage } from "./frame-image";
import { ObjectChips } from "./object-chips";

/** One stored frame on the timeline. The whole row opens the detail view. */
export function FrameRow({
  frame,
  onOpen,
  highlight,
}: {
  frame: Frame;
  onOpen: (f: Frame) => void;
  highlight?: boolean;
}) {
  const time = clock(frame.captured_at);
  return (
    <li
      data-testid="frame-row"
      data-frame-id={frame.id}
      className={cn(
        "group relative grid grid-cols-[6.5rem_minmax(0,1fr)] gap-x-4 gap-y-3 rounded-md border border-border bg-card p-3 transition-colors hover:border-foreground/25 md:grid-cols-[4.75rem_7.5rem_minmax(0,1fr)_11rem]",
        highlight && "animate-in duration-300 fade-in-0 slide-in-from-top-1",
      )}
    >
      <div className="hidden pt-0.5 md:block">
        <p className="tabular font-mono text-sm font-medium">{time}</p>
      </div>
      <FrameImage
        src={frame.image_url}
        alt={`Camera frame from ${time}`}
        className="aspect-square w-full rounded-sm"
      />
      <div className="min-w-0 space-y-2">
        <p className="tabular font-mono text-sm font-medium md:hidden">{time}</p>
        {frame.ocr_text ? (
          <p className="line-clamp-3 text-[0.95rem] leading-snug break-words whitespace-pre-line" dir="auto">
            <span className="text-muted-foreground">Text: </span>“{frame.ocr_text}”
          </p>
        ) : (
          <p className="text-sm text-muted-foreground">No text read</p>
        )}
        <ObjectChips objects={frame.objects} />
      </div>
      <div className="col-span-2 space-y-2 md:col-span-1">
        <dl className="grid grid-cols-[auto_1fr] gap-x-3 gap-y-0.5 text-xs">
          <dt className="text-muted-foreground">Sharpness</dt>
          <dd className="tabular text-end font-mono">{num(frame.sharpness, 0)}</dd>
          <dt className="text-muted-foreground">Brightness</dt>
          <dd className="tabular text-end font-mono">{num(frame.brightness, 2)}</dd>
          <dt className="text-muted-foreground">Novelty</dt>
          <dd className="tabular text-end font-mono">{num(frame.novelty, 2)}</dd>
        </dl>
        {(frame.enhanced || frame.faces_blurred > 0) && (
          <div className="flex flex-wrap gap-x-3 gap-y-1 text-xs text-muted-foreground">
            {frame.enhanced && (
              <span className="inline-flex items-center gap-1">
                <SunIcon className="size-3" aria-hidden="true" /> brightened
              </span>
            )}
            {frame.faces_blurred > 0 && (
              <span className="inline-flex items-center gap-1">
                <UserRoundXIcon className="size-3" aria-hidden="true" /> {frame.faces_blurred} face
                {frame.faces_blurred === 1 ? "" : "s"} blurred
              </span>
            )}
          </div>
        )}
        <Decay capturedAt={frame.captured_at} expiresAt={frame.expires_at} />
      </div>
      <button
        type="button"
        onClick={() => onOpen(frame)}
        className="absolute inset-0 rounded-md focus-visible:outline-2 focus-visible:outline-offset-2"
        aria-label={`Open frame from ${time}${frame.ocr_text ? `, text: ${frame.ocr_text.slice(0, 60)}` : ""}`}
      />
    </li>
  );
}

/** A frame the ingest service kept but the workers have not finished yet. */
export function PendingFrameRow({ frame }: { frame: KeptFrame }) {
  const time = clock(frame.captured_at);
  return (
    <li
      data-testid="pending-frame-row"
      className="grid grid-cols-[6.5rem_minmax(0,1fr)] items-center gap-x-4 rounded-md border border-dashed border-border bg-card/60 p-3 md:grid-cols-[4.75rem_7.5rem_minmax(0,1fr)]"
      aria-busy="true"
    >
      <p className="tabular hidden font-mono text-sm font-medium md:block">{time}</p>
      <FrameImage
        src={frame.image_url}
        alt={`New frame from ${time}`}
        className="aspect-square w-full rounded-sm"
      />
      <p className="flex items-center gap-2 text-sm text-muted-foreground">
        <LoaderCircleIcon className="size-4 animate-spin" aria-hidden="true" />
        Reading text, finding objects, indexing…
      </p>
    </li>
  );
}
