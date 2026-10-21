"use client";

import {
  isTrackReference,
  LiveKitRoom,
  useConnectionState,
  useTracks,
  VideoTrack,
} from "@livekit/components-react";
import { ConnectionState, Track } from "livekit-client";
import { RefreshCwIcon, SmartphoneIcon, VideoOffIcon } from "lucide-react";
import { useCallback, useEffect, useRef, useState } from "react";
import { Button } from "@/components/ui/button";
import { apiJson } from "@/lib/api";
import type { LiveKitToken } from "@/lib/types";

/** Shown inside the video frame when there is no picture. */
function Placeholder({
  icon: Icon,
  title,
  body,
  action,
}: {
  icon: typeof VideoOffIcon;
  title: string;
  body: string;
  action?: React.ReactNode;
}) {
  return (
    <div className="flex size-full flex-col items-center justify-center gap-2 px-6 text-center text-white/80">
      <Icon className="size-7 text-white/50" aria-hidden="true" />
      <p className="text-base font-semibold text-white">{title}</p>
      <p className="max-w-xs text-sm">{body}</p>
      {action}
    </div>
  );
}

function PhoneCamera() {
  const state = useConnectionState();
  const tracks = useTracks([Track.Source.Camera], { onlySubscribed: true });
  const refs = tracks.filter(isTrackReference);
  // The phone publishes one video track named "camera" (docs/API.md).
  const camera = refs.find((t) => t.publication.trackName === "camera") ?? refs[0];

  if (state !== ConnectionState.Connected) {
    return (
      <Placeholder
        icon={RefreshCwIcon}
        title={
          state === ConnectionState.Reconnecting
            ? "Reconnecting to the video server…"
            : "Connecting to the video server…"
        }
        body="The live picture comes from the phone through LiveKit (WebRTC)."
      />
    );
  }
  if (!camera) {
    return (
      <Placeholder
        icon={SmartphoneIcon}
        title="Waiting for the phone"
        body="Open Blinder on the paired iPhone. Its camera appears here as soon as it starts streaming."
      />
    );
  }
  return (
    <>
      <VideoTrack
        trackRef={camera}
        className="size-full object-contain"
        aria-label="Live camera from the phone"
      />
      <span className="absolute start-3 top-3 inline-flex items-center gap-1.5 rounded-sm bg-black/65 px-2 py-1 text-xs font-semibold tracking-wide text-white">
        <span className="size-2 animate-pulse rounded-full bg-signal" aria-hidden="true" />
        LIVE
      </span>
      <span className="absolute end-3 bottom-3 rounded-sm bg-black/65 px-2 py-1 font-mono text-[0.7rem] text-white/85">
        faces blurred on the phone
      </span>
    </>
  );
}

/**
 * Live video of the phone's camera. Mints a subscribe-only token from the server
 * (POST /api/livekit/token) and joins the room; retries if the room drops.
 */
export default function LiveVideo() {
  const [token, setToken] = useState<LiveKitToken | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [attempt, setAttempt] = useState(0);
  const retryTimer = useRef<ReturnType<typeof setTimeout> | null>(null);

  const retrySoon = useCallback((delay = 8000) => {
    if (retryTimer.current) clearTimeout(retryTimer.current);
    retryTimer.current = setTimeout(() => setAttempt((a) => a + 1), delay);
  }, []);

  useEffect(() => {
    let alive = true;
    apiJson<LiveKitToken>("/api/livekit/token", { method: "POST" })
      .then((t) => {
        if (!alive) return;
        setToken(t);
        setError(null);
      })
      .catch((err: unknown) => {
        if (!alive) return;
        setToken(null);
        setError(err instanceof Error ? err.message : "Could not get a video token.");
        retrySoon();
      });
    return () => {
      alive = false;
    };
  }, [attempt, retrySoon]);

  useEffect(
    () => () => {
      if (retryTimer.current) clearTimeout(retryTimer.current);
    },
    [],
  );

  return (
    <div
      className="relative h-[min(60dvh,34rem)] min-h-64 overflow-hidden rounded-lg bg-[oklch(0.16_0.006_250)]"
      data-testid="live-video"
    >
      {error ? (
        <Placeholder
          icon={VideoOffIcon}
          title="Live video unavailable"
          body={`${error} Retrying shortly.`}
          action={
            <Button variant="secondary" size="sm" className="mt-2" onClick={() => setAttempt((a) => a + 1)}>
              <RefreshCwIcon /> Retry now
            </Button>
          }
        />
      ) : token ? (
        <LiveKitRoom
          key={`${token.token}-${attempt}`}
          serverUrl={token.url}
          token={token.token}
          connect
          audio={false}
          video={false}
          options={{ adaptiveStream: true, dynacast: false }}
          onError={(e) => {
            setError(`Cannot reach the video server (${e.message}).`);
            retrySoon();
          }}
          onDisconnected={() => retrySoon(4000)}
          className="size-full"
        >
          <PhoneCamera />
        </LiveKitRoom>
      ) : (
        <Placeholder icon={RefreshCwIcon} title="Preparing live video…" body="Requesting a viewing token." />
      )}
    </div>
  );
}
