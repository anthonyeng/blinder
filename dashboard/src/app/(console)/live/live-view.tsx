"use client";

import dynamic from "next/dynamic";
import { AskBox } from "@/components/live/ask-box";
import { LatestFrame } from "@/components/live/latest-frame";
import { AlertsList, RecentFrames, RecentQuestions } from "@/components/live/live-feeds";
import { StatusPanel } from "@/components/live/status-panel";
import { PageHeader } from "@/components/shell/console-shell";
import { useServerConfig } from "@/lib/use-config";

// LiveKit touches browser-only APIs (WebRTC), so it is never rendered on the server.
const LiveVideo = dynamic(() => import("@/components/live/live-video"), {
  ssr: false,
  loading: () => <div className="h-[min(60dvh,34rem)] min-h-64 rounded-lg bg-[oklch(0.16_0.006_250)]" />,
});

export function LiveView() {
  // Lite mode streams frames over HTTP instead of WebRTC: show the newest one, not a video.
  const config = useServerConfig();
  return (
    <>
      <PageHeader
        title="Live"
        description="What the phone sees right now, and how the pipeline is keeping up."
      />
      <div className="space-y-4 px-3 py-4 sm:px-6">
        <StatusPanel />
        <div className="grid gap-4 xl:grid-cols-[minmax(0,1fr)_23rem]">
          <div className="min-w-0 space-y-4">
            {config?.stream === "http" ? <LatestFrame /> : <LiveVideo />}
            <RecentFrames />
          </div>
          <div className="min-w-0 space-y-4">
            <AskBox />
            <AlertsList />
            <RecentQuestions />
          </div>
        </div>
      </div>
    </>
  );
}
