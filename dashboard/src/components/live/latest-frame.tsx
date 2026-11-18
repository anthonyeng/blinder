"use client";

import { SmartphoneIcon } from "lucide-react";
import { useEffect, useState } from "react";
import { FrameImage } from "@/components/frames/frame-image";
import { LiveBadge, STAGE_SIZE } from "@/components/live/live-badge";
import { belongsTo, useAccounts, withAccount } from "@/lib/accounts";
import { apiJson } from "@/lib/api";
import { clock } from "@/lib/format";
import type { Frame, KeptFrame, Page } from "@/lib/types";
import { useWsEvent } from "@/lib/ws";

/**
 * Lite mode has no LiveKit: the phone uploads about one JPEG per second over HTTP
 * (/api/config says `stream: "http"`). Instead of a video that can never connect,
 * show the newest frame the server kept, replaced live on every `frame.kept` event.
 * Only the chosen account's frames (every account's with "All accounts").
 * The Live page remounts it when the account changes.
 */
export function LatestFrame() {
  const { accountId } = useAccounts();
  const [frame, setFrame] = useState<KeptFrame | Frame | null>(null);

  useEffect(() => {
    let alive = true;
    apiJson<Page<Frame>>(withAccount("/api/frames?limit=1", accountId))
      .then((page) => {
        if (alive && page.items[0]) setFrame((cur) => cur ?? page.items[0]);
      })
      .catch(() => {});
    return () => {
      alive = false;
    };
  }, [accountId]);

  useWsEvent("frame.kept", ({ frame: kept }) => {
    if (belongsTo(kept.user_id, accountId)) setFrame(kept);
  });

  return (
    <div className={STAGE_SIZE} data-testid="latest-frame">
      {frame ? (
        <FrameImage
          key={frame.id}
          src={frame.image_url}
          alt={`Newest frame from the phone, kept at ${clock(frame.captured_at)}`}
          fit="contain"
          className="size-full bg-transparent"
        />
      ) : (
        <div className="flex size-full flex-col items-center justify-center gap-2 px-6 text-center text-white/80">
          <SmartphoneIcon className="size-7 text-white/50" aria-hidden="true" />
          <p className="text-base font-semibold text-white">Waiting for the phone</p>
          <p className="max-w-xs text-sm">
            Lite mode: the phone uploads about one frame per second; the newest one appears here.
          </p>
        </div>
      )}
      <span className="absolute start-3 top-3">
        <LiveBadge label="LITE MODE · NEWEST FRAME" />
      </span>
      {frame && (
        <span className="absolute start-3 bottom-3 rounded-full bg-black/55 px-2.5 py-1 text-xs font-medium text-white/90 backdrop-blur-sm">
          {clock(frame.captured_at)} · faces blurred
        </span>
      )}
    </div>
  );
}
