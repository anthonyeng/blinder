"use client";

import { useEffect, useState } from "react";
import { belongsTo, useAccounts, withAccount } from "@/lib/accounts";
import { apiJson } from "@/lib/api";
import type { Frame, KeptFrame, Page } from "@/lib/types";
import { useWsEvent } from "@/lib/ws";

/**
 * The newest frame the server kept for the chosen account (every account's with "All
 * accounts"): fetched once, then replaced live on every `frame.kept` event (`frame.ready` with
 * `readyOnly`). Used as the
 * picture in lite mode, and behind the live video while it is connecting or unavailable.
 */
export function useNewestFrame({ readyOnly = false }: { readyOnly?: boolean } = {}):
  KeptFrame | Frame | null {
  const { accountId } = useAccounts();
  const [state, setState] = useState<{ account: string | null; frame: KeptFrame | Frame | null }>({
    account: accountId,
    frame: null,
  });

  useEffect(() => {
    let alive = true;
    apiJson<Page<Frame>>(withAccount("/api/frames?limit=1", accountId))
      .then((page) => {
        if (!alive) return;
        setState((cur) =>
          cur.account === accountId && cur.frame ? cur : { account: accountId, frame: page.items[0] ?? null },
        );
      })
      .catch(() => {});
    return () => {
      alive = false;
    };
  }, [accountId]);

  useWsEvent("frame.kept", ({ frame }) => {
    if (!readyOnly && belongsTo(frame.user_id, accountId)) setState({ account: accountId, frame });
  });
  // Fully processed frames only (used behind the video, where a half-saved image would flash).
  useWsEvent("frame.ready", ({ frame }) => {
    if (readyOnly && belongsTo(frame.user_id, accountId)) setState({ account: accountId, frame });
  });

  return state.account === accountId ? state.frame : null;
}
