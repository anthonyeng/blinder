"use client";

import { SparklesIcon } from "lucide-react";
import { useState } from "react";
import { modelName } from "@/components/questions/question-bits";
import { useAccounts } from "@/lib/accounts";
import { itemName, useItemNameLanguage } from "@/lib/detections";
import { ago, clock } from "@/lib/format";
import type { Scene } from "@/lib/types";
import { useNow } from "@/lib/use-now";
import { useWsEvent } from "@/lib/ws";

/**
 * Claude's "what's around" check (WebSocket `scene`) for the chosen account. The server runs
 * it every 5 s, only for the account a dashboard is watching (the Live page sends "watch").
 * The Live page remounts this card when the account changes.
 */
export function SceneCard() {
  const { accountId } = useAccounts();
  const [scene, setScene] = useState<Scene | null>(null);
  const lang = useItemNameLanguage();
  const now = useNow();

  useWsEvent("scene", ({ scene: s }) => {
    if (accountId && s.user_id === accountId) setScene(s);
  });

  return (
    <section
      className="rounded-lg border border-border bg-card p-4"
      aria-labelledby="scene-title"
      data-testid="scene-card"
    >
      <h2 id="scene-title" className="mb-2 flex items-center gap-1.5 font-semibold">
        <SparklesIcon className="size-4 text-muted-foreground" aria-hidden="true" />
        What&apos;s around (Claude)
      </h2>
      {!accountId ? (
        <p className="text-sm text-muted-foreground">
          Pick an account at the top: Claude looks at one account&apos;s camera, every 5 seconds while someone
          watches it here.
        </p>
      ) : !scene ? (
        <p className="text-sm text-muted-foreground">
          Nothing yet. Claude checks this account&apos;s newest frame every 5 seconds while someone watches it
          here, and needs ANTHROPIC_API_KEY on the server.
        </p>
      ) : (
        <div className="space-y-2.5">
          <p className="leading-snug" lang={scene.language} dir="auto">
            {scene.summary}
          </p>
          {scene.items.length > 0 && (
            <ul className="flex flex-wrap gap-1.5" aria-label="Items Claude saw">
              {scene.items.map((item, k) => (
                <li key={`${item.name}-${k}`} className="rounded-sm bg-raised px-2 py-0.5 text-sm">
                  <span lang={item.id ? lang : scene.language} dir="auto">
                    {item.id ? itemName(item.id, lang) : item.name}
                  </span>{" "}
                  <span className="text-muted-foreground">· {item.where}</span>
                </li>
              ))}
            </ul>
          )}
          <p className="tabular text-xs text-muted-foreground" title={clock(scene.at)}>
            {now ? ago(scene.at, now) : clock(scene.at)} · {modelName(scene.model)}
          </p>
        </div>
      )}
    </section>
  );
}
