"use client";

import dynamic from "next/dynamic";
import { AskBox } from "@/components/live/ask-box";
import { DetectedNow } from "@/components/live/detected-now";
import { LatestFrame } from "@/components/live/latest-frame";
import { STAGE_SIZE } from "@/components/live/live-badge";
import { AlertsList, RecentFrames, RecentQuestions } from "@/components/live/live-feeds";
import { SceneCard } from "@/components/live/scene-card";
import { StatusPanel } from "@/components/live/status-panel";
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
 * The dashboard, in the order someone watching uses it: is everything running (status strip),
 * what does the phone see (the stage, with what it detects and Claude's description beside it),
 * then ask, read the answers, check the alerts, and look back at the kept frames.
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
      <PageHeader title="Live" description="What the phone sees right now, and what Sighter makes of it." />
      {/* On narrow screens the picture comes first; the status strip follows it. */}
      <div className="flex flex-col gap-4 px-3 pt-3 pb-8 sm:px-6">
        <div className="order-2 xl:order-none">
          <StatusPanel />
        </div>

        <div className="order-1 grid gap-4 xl:order-none xl:grid-cols-[minmax(0,1fr)_24rem]">
          <div className="flex min-w-0 flex-col">
            {config?.stream === "http" ? ready && <LatestFrame key={`latest-${key}`} /> : <LiveVideo />}
          </div>
          <div className="flex min-w-0 flex-col gap-4">
            {ready && (
              <>
                <DetectedNow />
                <SceneCard key={`scene-${key}`} />
                <AlertsList key={`alerts-${key}`} />
              </>
            )}
          </div>
        </div>

        {ready && (
          <div className="order-3 grid gap-4 lg:grid-cols-2 xl:order-none">
            <AskBox key={`ask-${key}`} />
            <RecentQuestions key={`questions-${key}`} />
          </div>
        )}

        {ready && (
          <div className="order-4 xl:order-none">
            <RecentFrames key={`frames-${key}`} />
          </div>
        )}
      </div>
    </>
  );
}
