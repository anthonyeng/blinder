"use client";

import dynamic from "next/dynamic";
import { AskBox } from "@/components/live/ask-box";
import { DetectedNow } from "@/components/live/detected-now";
import { LatestFrame } from "@/components/live/latest-frame";
import { STAGE_SIZE } from "@/components/live/live-badge";
import { AlertsList, RecentFrames, RecentQuestions } from "@/components/live/live-feeds";
import { SceneCard } from "@/components/live/scene-card";
import { PageHeader } from "@/components/shell/console-shell";
import { useAccounts } from "@/lib/accounts";
import { useServerConfig } from "@/lib/use-config";
import { useWatchAccount } from "@/lib/ws";

// LiveKit touches browser-only APIs (WebRTC), so it is never rendered on the server.
const LiveVideo = dynamic(() => import("@/components/live/live-video"), {
  ssr: false,
  loading: () => <div className={STAGE_SIZE} />,
});

/**
 * Video first: the stage is the hero, right under the title. Below it, what Blinder makes of the
 * picture (detected now, what's around, alerts) beside the conversation (ask, latest answers).
 * On a phone the order is the one someone watching needs: video, ask, detected now, alerts.
 * The health numbers live on the Dashboard overview.
 */
export function LiveView() {
  // Lite mode streams frames over HTTP instead of WebRTC: show the newest one, not a video.
  const config = useServerConfig();
  // Lists remount when the account changes, so nothing from the previous account lingers.
  // The video keeps its LiveKit connection and only switches which phone it shows.
  const { accountId, ready } = useAccounts();
  const key = accountId ?? "all";
  // Claude's scene check runs only for the account watched here ("watch"; none on other pages).
  useWatchAccount(accountId, ready);
  return (
    <>
      <PageHeader title="Live" description="What the phone sees right now, and what Blinder makes of it." />
      <div className="mx-auto flex w-full max-w-[90rem] flex-col gap-4 px-3 pt-3 pb-10 sm:px-6">
        {config?.stream === "http" ? ready && <LatestFrame key={`latest-${key}`} /> : <LiveVideo />}

        {ready && (
          <>
            {/* Two columns from lg up. Below that the columns dissolve (display: contents) so the
                cards fall into one list in phone order. */}
            <div className="flex flex-col gap-4 lg:grid lg:grid-cols-2 lg:items-start">
              <div className="contents lg:flex lg:flex-col lg:gap-4">
                <div className="order-2 lg:order-none">
                  <DetectedNow />
                </div>
                <div className="order-4 lg:order-none">
                  <SceneCard key={`scene-${key}`} />
                </div>
                <div className="order-3 lg:order-none">
                  <AlertsList key={`alerts-${key}`} />
                </div>
              </div>
              <div className="contents lg:flex lg:flex-col lg:gap-4">
                <div className="order-1 lg:order-none">
                  <AskBox key={`ask-${key}`} />
                </div>
                <div className="order-5 lg:order-none">
                  <RecentQuestions key={`questions-${key}`} />
                </div>
              </div>
            </div>
            <RecentFrames key={`frames-${key}`} />
          </>
        )}
      </div>
    </>
  );
}
