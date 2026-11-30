"use client";

import {
  isTrackReference,
  LiveKitRoom,
  useConnectionState,
  useRoomContext,
  useTracks,
  VideoTrack,
} from "@livekit/components-react";
import { ConnectionState, RemoteVideoTrack, RoomEvent, Track, type RemoteParticipant } from "livekit-client";
import { RefreshCwIcon, SmartphoneIcon, VideoOffIcon } from "lucide-react";
import { useCallback, useEffect, useRef, useState } from "react";
import { DetectionsOverlay } from "@/components/live/detections-overlay";
import { LiveBadge, STAGE_SIZE } from "@/components/live/live-badge";
import { FrameImage } from "@/components/frames/frame-image";
import { Button } from "@/components/ui/button";
import { accountLabel, pickPhone, useAccounts } from "@/lib/accounts";
import { apiJson } from "@/lib/api";
import { pushDetections } from "@/lib/detections";
import { useNewestFrame } from "@/lib/use-newest-frame";
import type { LiveKitToken } from "@/lib/types";
import { useLiveStatus } from "@/lib/ws";

/** Shown on the stage when there is no live picture: a card over the newest kept frame. */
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
    <div className="relative flex size-full items-center justify-center p-6">
      <div className="flex max-w-sm flex-col items-center gap-2 rounded-xl bg-stage/80 px-6 py-5 text-center text-white/80 ring-1 ring-white/10 backdrop-blur-md">
        <Icon className="size-6 text-tactile" aria-hidden="true" />
        <p className="text-base font-semibold text-white">{title}</p>
        <p className="text-sm">{body}</p>
        {action}
      </div>
    </div>
  );
}

/** The newest kept frame, dimmed, behind the stage while the video is not playing. */
function Poster() {
  const frame = useNewestFrame({ readyOnly: true });
  if (!frame) return null;
  return (
    <div className="absolute inset-0" aria-hidden="true">
      <FrameImage
        key={frame.id}
        src={frame.image_url}
        alt=""
        fit="cover"
        className="size-full scale-105 bg-transparent opacity-45 blur-[2px]"
      />
      <div className="absolute inset-0 bg-gradient-to-t from-stage via-stage/30 to-stage/50" />
    </div>
  );
}

const CHIP = "rounded-full bg-black/55 px-2.5 py-1 text-xs font-medium text-white/90 backdrop-blur-sm";

function PhoneCamera({ onPlaying }: { onPlaying: (playing: boolean) => void }) {
  const state = useConnectionState();
  const tracks = useTracks([Track.Source.Camera], { onlySubscribed: true });
  const status = useLiveStatus();
  const { accountId, accountById } = useAccounts();
  const phones = status?.phones ?? [];
  // Every phone publishes one video track named "camera" (docs/API.md) into the same room;
  // status.phones says which account each phone (identity phone-<device_id>) belongs to.
  const refs = tracks
    .filter(isTrackReference)
    .sort(
      (a, b) => Number(b.publication.trackName === "camera") - Number(a.publication.trackName === "camera"),
    );
  // The same phone as the status panel and the detection boxes (pickPhone), when it streams.
  const preferred = pickPhone(phones, accountId);
  let camera = preferred ? refs.find((t) => t.participant.identity === preferred.identity) : undefined;
  if (!camera && accountId) {
    const mine = new Set(phones.filter((p) => p.user_id === accountId).map((p) => p.identity));
    camera = refs.find((t) => mine.has(t.participant.identity));
  } else if (!camera) {
    camera = refs[0];
  }
  const ownerId = camera
    ? phones.find((p) => p.identity === camera.participant.identity)?.user_id
    : accountId;
  const owner = ownerId ? accountById(ownerId) : undefined;
  const ownerLabel = owner
    ? accountLabel(owner)
    : ownerId
      ? `Account ${ownerId.slice(0, 8)}`
      : "Unknown account";

  const playing = state === ConnectionState.Connected && Boolean(camera);
  useEffect(() => onPlaying(playing), [playing, onPlaying]);

  // Lowest latency: show each frame as soon as it is decoded instead of buffering for
  // smoothness. The phone paces its frames evenly (30 fps), so there is little to smooth.
  const track = camera?.publication.track;
  useEffect(() => {
    if (track instanceof RemoteVideoTrack) track.setPlayoutDelay(0);
  }, [track]);

  if (state !== ConnectionState.Connected) {
    return (
      <Placeholder
        icon={RefreshCwIcon}
        title={
          state === ConnectionState.Reconnecting
            ? "Reconnecting to the video server…"
            : "Connecting to the video server…"
        }
        body="The picture appears as soon as the phone is connected."
      />
    );
  }
  if (!camera) {
    return (
      <Placeholder
        icon={SmartphoneIcon}
        title={accountId ? "Waiting for this account's phone" : "Waiting for a phone"}
        body={
          accountId
            ? `Open Sighter on an iPhone signed in as ${ownerLabel}. Its camera appears here as soon as it starts streaming.`
            : "Open Sighter on an iPhone signed in to an account. Its camera appears here as soon as it starts streaming."
        }
      />
    );
  }
  return (
    <>
      <VideoTrack
        trackRef={camera}
        className="size-full object-contain"
        aria-label={`Live camera from the phone of ${ownerLabel}`}
      />
      <span className={`absolute end-3 top-3 max-w-[55%] truncate ${CHIP}`} data-testid="live-video-account">
        {ownerLabel}
      </span>
      <span className="absolute start-3 top-3">
        <LiveBadge />
      </span>
      <span className={`absolute start-3 bottom-3 ${CHIP}`}>Faces blurred on the phone</span>
    </>
  );
}

/** Feeds the phones' `detections` data packets (docs/API.md, "Item detection") to the overlay. */
function DetectionsListener() {
  const room = useRoomContext();
  useEffect(() => {
    const decoder = new TextDecoder();
    const onData = (
      payload: Uint8Array,
      participant?: RemoteParticipant,
      _kind?: unknown,
      topic?: string,
    ) => {
      if (topic !== "detections" || !participant) return;
      try {
        pushDetections(participant.identity, JSON.parse(decoder.decode(payload)));
      } catch {
        // a damaged packet: the next one comes within a fraction of a second
      }
    };
    room.on(RoomEvent.DataReceived, onData);
    return () => {
      room.off(RoomEvent.DataReceived, onData);
    };
  }, [room]);
  return null;
}

/**
 * Live video of the phone's camera. Mints a subscribe-only token from the server
 * (POST /api/livekit/token) and joins the room; retries if the room drops.
 */
export default function LiveVideo() {
  const status = useLiveStatus();
  const { accountId } = useAccounts();
  // Boxes come from the phone shown: the chosen account's (or the first streaming one).
  const shownPhone = pickPhone(status?.phones, accountId);
  const [token, setToken] = useState<LiveKitToken | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [attempt, setAttempt] = useState(0);
  const [playing, setPlaying] = useState(false);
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
        setPlaying(false);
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
    <div className={STAGE_SIZE} data-testid="live-video">
      {!playing && <Poster />}
      {error ? (
        <Placeholder
          icon={VideoOffIcon}
          title="Live video unavailable"
          body="Sighter can't reach the video server right now. It tries again on its own."
          action={
            <Button size="sm" className="mt-2 rounded-full px-3.5" onClick={() => setAttempt((a) => a + 1)}>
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
          <PhoneCamera onPlaying={setPlaying} />
          <DetectionsListener />
        </LiveKitRoom>
      ) : (
        <Placeholder icon={RefreshCwIcon} title="Preparing live video…" body="Requesting a viewing token." />
      )}
      <DetectionsOverlay identity={shownPhone?.identity ?? null} />
    </div>
  );
}
