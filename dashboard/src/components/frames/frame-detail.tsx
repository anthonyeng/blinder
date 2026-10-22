"use client";

import { useState } from "react";
import { Checkbox } from "@/components/ui/checkbox";
import { Dialog, DialogContent, DialogDescription, DialogHeader, DialogTitle } from "@/components/ui/dialog";
import { Label } from "@/components/ui/label";
import { accountLabel, useAccounts } from "@/lib/accounts";
import { apiUrl } from "@/lib/api";
import { dateTime, num, pct } from "@/lib/format";
import type { Box, Frame } from "@/lib/types";
import { cn } from "@/lib/utils";
import { Decay } from "./decay";
import { ObjectChips } from "./object-chips";

function BoxRect({ box, kind, label }: { box: Box; kind: "text" | "object"; label: string }) {
  const [x1, y1, x2, y2] = box;
  return (
    <div
      className={cn("absolute border-2", kind === "object" ? "border-tactile" : "border-dashed border-ocr")}
      style={{
        left: `${x1 * 100}%`,
        top: `${y1 * 100}%`,
        width: `${Math.max(0, x2 - x1) * 100}%`,
        height: `${Math.max(0, y2 - y1) * 100}%`,
      }}
      aria-hidden="true"
    >
      <span
        className={cn(
          "absolute start-0 -top-5 max-w-[16rem] truncate rounded-sm px-1 text-[0.7rem] leading-4 font-medium",
          kind === "object" ? "bg-tactile text-tactile-foreground" : "bg-ocr text-ocr-foreground",
        )}
      >
        {label}
      </span>
    </div>
  );
}

/** Full view of one stored frame with OCR lines and objects drawn over it. */
export function FrameDetail({
  frame,
  open,
  onOpenChange,
}: {
  frame: Frame | null;
  open: boolean;
  onOpenChange: (open: boolean) => void;
}) {
  const [showText, setShowText] = useState(true);
  const [showObjects, setShowObjects] = useState(true);
  const [missing, setMissing] = useState<string | null>(null);
  const { accountById } = useAccounts();
  const owner = frame?.user_id ? accountById(frame.user_id) : undefined;

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="max-h-[92dvh] overflow-y-auto sm:max-w-5xl">
        {frame && (
          <>
            <DialogHeader>
              <DialogTitle className="text-lg">Frame · {dateTime(frame.captured_at)}</DialogTitle>
              <DialogDescription>
                {frame.user_id && (
                  <>{owner ? accountLabel(owner) : `Account ${frame.user_id.slice(0, 8)}`} · </>
                )}
                Session <span className="font-mono">{frame.session_id}</span> · id{" "}
                <span className="font-mono">{frame.id.slice(0, 8)}</span>
              </DialogDescription>
            </DialogHeader>
            <div className="grid gap-6 md:grid-cols-[minmax(0,1.4fr)_minmax(0,1fr)]">
              <div className="min-w-0 space-y-3">
                <div className="flex justify-center rounded-md bg-muted p-2">
                  {missing === frame.id ? (
                    <p className="py-16 text-muted-foreground">
                      This frame has been deleted by the cleanup job.
                    </p>
                  ) : (
                    <div className="relative inline-block max-w-full">
                      {/* eslint-disable-next-line @next/next/no-img-element -- authenticated API image */}
                      <img
                        src={apiUrl(frame.image_url)}
                        alt={`Camera frame captured ${dateTime(frame.captured_at)}`}
                        className="block max-h-[62dvh] w-auto max-w-full"
                        onError={() => setMissing(frame.id)}
                      />
                      {showText &&
                        frame.ocr_lines.map((l, i) => (
                          <BoxRect key={`t${i}`} box={l.box} kind="text" label={l.text} />
                        ))}
                      {showObjects &&
                        frame.objects.map((o, i) => (
                          <BoxRect
                            key={`o${i}`}
                            box={o.box}
                            kind="object"
                            label={`${o.label} ${Math.round(o.confidence * 100)}%`}
                          />
                        ))}
                    </div>
                  )}
                </div>
                <div className="flex flex-wrap gap-x-5 gap-y-2">
                  <div className="flex items-center gap-2">
                    <Checkbox
                      id="show-text"
                      checked={showText}
                      onCheckedChange={(v) => setShowText(v === true)}
                    />
                    <Label htmlFor="show-text">Text boxes</Label>
                  </div>
                  <div className="flex items-center gap-2">
                    <Checkbox
                      id="show-objects"
                      checked={showObjects}
                      onCheckedChange={(v) => setShowObjects(v === true)}
                    />
                    <Label htmlFor="show-objects">Object boxes</Label>
                  </div>
                </div>
              </div>

              <div className="min-w-0 space-y-5">
                <section>
                  <h3 className="mb-1.5 font-semibold">Retention</h3>
                  <Decay capturedAt={frame.captured_at} expiresAt={frame.expires_at} />
                </section>
                <section>
                  <h3 className="mb-1.5 font-semibold">
                    Text read (OCR){" "}
                    <span className="font-normal text-muted-foreground">
                      · {frame.ocr_confidence == null ? "—" : pct(frame.ocr_confidence)}
                    </span>
                  </h3>
                  {frame.ocr_lines.length ? (
                    <ul className="space-y-1">
                      {frame.ocr_lines.map((l, i) => (
                        <li key={i} className="flex items-baseline justify-between gap-3">
                          <span className="min-w-0 break-words" dir="auto">
                            “{l.text}”
                          </span>
                          <span className="tabular shrink-0 font-mono text-xs text-muted-foreground">
                            {pct(l.confidence)}
                          </span>
                        </li>
                      ))}
                    </ul>
                  ) : (
                    <p className="text-sm text-muted-foreground">
                      {frame.ready ? "No text found." : "Still processing."}
                    </p>
                  )}
                </section>
                <section>
                  <h3 className="mb-1.5 font-semibold">Objects</h3>
                  <ObjectChips objects={frame.objects} max={20} />
                </section>
                <section>
                  <h3 className="mb-1.5 font-semibold">Frame pick scores</h3>
                  <dl className="grid grid-cols-2 gap-x-4 gap-y-1 text-sm">
                    <dt className="text-muted-foreground">Sharpness</dt>
                    <dd className="tabular font-mono">{num(frame.sharpness, 0)}</dd>
                    <dt className="text-muted-foreground">Brightness</dt>
                    <dd className="tabular font-mono">{num(frame.brightness, 2)}</dd>
                    <dt className="text-muted-foreground">Novelty</dt>
                    <dd className="tabular font-mono">{num(frame.novelty, 2)}</dd>
                    <dt className="text-muted-foreground">Brightened</dt>
                    <dd>{frame.enhanced ? "Yes" : "No"}</dd>
                    <dt className="text-muted-foreground">Faces blurred</dt>
                    <dd className="tabular font-mono">{frame.faces_blurred}</dd>
                  </dl>
                </section>
              </div>
            </div>
          </>
        )}
      </DialogContent>
    </Dialog>
  );
}
