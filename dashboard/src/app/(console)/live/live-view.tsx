"use client";

import dynamic from "next/dynamic";
import { AskBox } from "@/components/live/ask-box";
import { DetectedNow } from "@/components/live/detected-now";
import { LatestFrame } from "@/components/live/latest-frame";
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
  loading: () => <div className="h-[min(60dvh,34rem)] min-h-64 rounded-lg bg-[oklch(0.16_0.006_250)]" />,
});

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
      <PageHeader
        title="Live"
        description="What a phone sees right now, and how the pipeline is keeping up."
      />
      <div className="space-y-4 px-3 py-4 sm:px-6">
        <StatusPanel />
        <div className="grid gap-4 xl:grid-cols-[minmax(0,1fr)_23rem]">
          <div className="min-w-0 space-y-4">
            {config?.stream === "http" ? ready && <LatestFrame key={`latest-${key}`} /> : <LiveVideo />}
            {ready && <RecentFrames key={`frames-${key}`} />}
          </div>
          <div className="min-w-0 space-y-4">
            {ready && (
              <>
                <DetectedNow />
                <SceneCard key={`scene-${key}`} />
                <AskBox key={`ask-${key}`} />
                <AlertsList key={`alerts-${key}`} />
                <RecentQuestions key={`questions-${key}`} />
              </>
            )}
          </div>
        </div>
      </div>
    </>
  );
}
