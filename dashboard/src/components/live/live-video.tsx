"use client";

import {
  isTrackReference,
  LiveKitRoom,
  useConnectionState,
  useRoomContext,
  useTracks,
  VideoTrack,
} from "@livekit/components-react";
import {
  ConnectionState,
  RemoteTrackPublication,
  RemoteVideoTrack,
  RoomEvent,
  Track,
  VideoQuality,
  type RemoteParticipant,
} from "livekit-client";
import { HistoryIcon, RadioIcon, RefreshCwIcon, SmartphoneIcon, VideoOffIcon } from "lucide-react";
import { useCallback, useEffect, useRef, useState } from "react";
import { DetectionsOverlay } from "@/components/live/detections-overlay";
import { HlsPlayer } from "@/components/live/hls-player";
import { LiveBadge, STAGE_SIZE } from "@/components/live/live-badge";
import { FrameImage } from "@/components/frames/frame-image";
import { Button } from "@/components/ui/button";
import { accountLabel, pickPhone, useAccounts } from "@/lib/accounts";
import { apiJson } from "@/lib/api";
import { pushDetections, pushVerified } from "@/lib/detections";
import { useNewestFrame } from "@/lib/use-newest-frame";
import type { LiveKitToken } from "@/lib/types";
import { useLiveStatus } from "@/lib/ws";

/** Shown on the stage when there is no live picture: a card over the newest kept frame. */
export function Placeholder({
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

export const CHIP = "rounded-full bg-black/55 px-2.5 py-1 text-xs font-medium text-white/90 backdrop-blur-sm";

/**
 * The phone's camera in the room this browser joined. Every account has its own LiveKit room
 * (`person-<account id>`, docs/STREAMING.md), so every phone in it is that account's: the one
 * the status names (`preferred`) when it streams, else the first. Each phone publishes one video
 * track named "camera" (docs/API.md).
 */
export function usePhoneCamera(preferred: string | null | undefined) {
  const tracks = useTracks([Track.Source.Camera], { onlySubscribed: true });
  const refs = tracks
    .filter(isTrackReference)
    .filter((t) => t.participant.identity.startsWith("phone-"))
    .sort(
      (a, b) => Number(b.publication.trackName === "camera") - Number(a.publication.trackName === "camera"),
    );
  const camera = (preferred && refs.find((t) => t.participant.identity === preferred)) || refs[0];

  // Lowest latency: no extra playout delay on top of Chrome's own adaptive jitter buffer
  // (docs/STREAMING.md). The phone paces its frames evenly, so there is little to smooth.
  const track = camera?.publication.track;
  useEffect(() => {
    if (track instanceof RemoteVideoTrack) track.setPlayoutDelay(0);
  }, [track]);
  // Always ask for the top simulcast layer (1080p): the stage is the main view. The SFU still
  // drops to 720p / 360p on its own when this browser's link is congested.
  const publication = camera?.publication;
  useEffect(() => {
    if (publication instanceof RemoteTrackPublication) publication.setVideoQuality(VideoQuality.HIGH);
  }, [publication]);
  return camera;
}

function PhoneCamera({
  roomAccount,
  onPlaying,
}: {
  /** The account whose room this is. */
  roomAccount: string;
  onPlaying: (playing: boolean) => void;
}) {
  const state = useConnectionState();
  const status = useLiveStatus();
  const { accountId, accountById } = useAccounts();
  // The same phone as the status panel and the detection boxes (pickPhone), when it streams.
  const preferred = pickPhone(status?.phones, roomAccount);
  const camera = usePhoneCamera(preferred?.identity);
  const owner = accountById(roomAccount);
  const ownerLabel = owner ? accountLabel(owner) : `Account ${roomAccount.slice(0, 8)}`;

  const playing = state === ConnectionState.Connected && Boolean(camera);
  useEffect(() => onPlaying(playing), [playing, onPlaying]);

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
            ? `Open Blinder on an iPhone signed in as ${ownerLabel}. Its camera appears here as soon as it starts streaming.`
            : "Open Blinder on an iPhone signed in to an account. Its camera appears here as soon as it starts streaming."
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
      {camera.publication.track instanceof RemoteVideoTrack && (
        <StreamHealth track={camera.publication.track} />
      )}
    </>
  );
}

interface Health {
  fps: number;
  /** The short side of the received picture: 1080, 720 or 360 (the simulcast layer). */
  lines: number;
  /** Browser-side delay: network jitter buffer + decode, ms (the phone and Wi-Fi add ~50-100 ms). */
  delayMs: number;
  kbps: number;
  freezes: number;
}

/**
 * A small chip with what this browser receives (resolution, frame rate, buffer delay), from
 * WebRTC's own statistics every 2 s: the numbers docs/STREAMING.md was measured with.
 */
export function StreamHealth({ track }: { track: RemoteVideoTrack }) {
  const [health, setHealth] = useState<Health | null>(null);
  useEffect(() => {
    let prev: { at: number; frames: number; bytes: number; jb: number; emitted: number; dec: number } | null =
      null;
    let alive = true;
    const read = async () => {
      const report = await track.getRTCStatsReport().catch(() => undefined);
      if (!alive || !report) return;
      report.forEach((r: Record<string, number> & { type: string; kind?: string }) => {
        if (r.type !== "inbound-rtp" || r.kind !== "video") return;
        const cur = {
          at: r.timestamp,
          frames: r.framesDecoded ?? 0,
          bytes: r.bytesReceived ?? 0,
          jb: r.jitterBufferDelay ?? 0,
          emitted: r.jitterBufferEmittedCount ?? 0,
          dec: r.totalDecodeTime ?? 0,
        };
        if (prev && cur.at > prev.at) {
          const s = (cur.at - prev.at) / 1000;
          const frames = cur.frames - prev.frames;
          const emitted = cur.emitted - prev.emitted;
          setHealth({
            fps: Math.round(frames / s),
            lines: Math.min(r.frameWidth ?? 0, r.frameHeight ?? 0),
            delayMs: Math.round(
              (emitted > 0 ? (1000 * (cur.jb - prev.jb)) / emitted : 0) +
                (frames > 0 ? (1000 * (cur.dec - prev.dec)) / frames : 0),
            ),
            kbps: Math.round(((cur.bytes - prev.bytes) * 8) / s / 1000),
            freezes: r.freezeCount ?? 0,
          });
        }
        prev = cur;
      });
    };
    void read();
    const timer = setInterval(read, 2000);
    return () => {
      alive = false;
      clearInterval(timer);
    };
  }, [track]);
  if (!health) return null;
  const quality = health.lines >= 1000 ? "Full HD" : health.lines >= 700 ? "HD" : "SD";
  return (
    <span
      className={`absolute end-3 bottom-3 tabular-nums ${CHIP}`}
      data-testid="live-video-health"
      title={`${health.kbps} kbps, ${health.freezes} freezes since joining`}
    >
      {quality} {health.lines}p · {health.fps} fps · {health.delayMs} ms
    </span>
  );
}

/** Feeds the phones' `detections` data packets (docs/API.md, "Item detection") and Claude's
 * `verified` packets from the server's live verifier to the overlay. The room is one person's,
 * so every packet in it is about that person. */
export function DetectionsListener() {
  const room = useRoomContext();
  useEffect(() => {
    const decoder = new TextDecoder();
    const onData = (
      payload: Uint8Array,
      participant?: RemoteParticipant,
      _kind?: unknown,
      topic?: string,
    ) => {
      try {
        if (topic === "detections" && participant) {
          pushDetections(participant.identity, JSON.parse(decoder.decode(payload)));
        } else if (topic === "verified") {
          // From the hidden "blinder-verify" participant: the packet names its phone.
          pushVerified(JSON.parse(decoder.decode(payload)));
        }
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
 * Live video of the phone's camera. Every account has its own LiveKit room: this asks the server
 * for a subscribe-only token to the chosen account's room (POST /api/livekit/token, `user_id`),
 * or with every account to the room of the first streaming phone, and joins it; retries if the
 * room drops. When WebRTC can't connect it shows the same camera from the LL-HLS output (full
 * mode only: the token says `hls`), and says the video is unavailable when that fails too.
 */
export default function LiveVideo() {
  const status = useLiveStatus();
  const { accountId } = useAccounts();
  // Boxes come from the phone shown: the chosen account's (or the first streaming one).
  const shownPhone = pickPhone(status?.phones, accountId);
  const roomAccount = accountId ?? shownPhone?.user_id ?? null;
  const [token, setToken] = useState<(LiveKitToken & { account: string }) | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [attempt, setAttempt] = useState(0);
  const [playing, setPlaying] = useState(false);
  // "replay": the last minute from the LL-HLS output (docs/STREAMING.md); live stays on WebRTC.
  const [replay, setReplay] = useState(false);
  // The LL-HLS backup/replay exists only where the server reads the video (not in cloud mode, where
  // the token says `hls: false`); until a token arrives there is no backup player either.
  const [hls, setHls] = useState(false);
  const hlsUser = hls && shownPhone?.connected ? shownPhone.user_id : null;
  const endReplay = useCallback(() => setReplay(false), []);
  // The account whose backup (HLS) player failed too: then the stage says the video is unavailable.
  const [backupFailed, setBackupFailed] = useState<string | null>(null);
  const onBackupUnavailable = useCallback(() => setBackupFailed(hlsUser), [hlsUser]);
  const backup = Boolean(error && hlsUser && backupFailed !== hlsUser);
  const retryTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  // Only the token of the room shown now (switching accounts never shows the previous room).
  const current = token && token.account === roomAccount ? token : null;

  // Reconnect fast: the phone side also reconnects within a second or two (docs/STREAMING.md).
  const retrySoon = useCallback((delay = 3000) => {
    if (retryTimer.current) clearTimeout(retryTimer.current);
    retryTimer.current = setTimeout(() => setAttempt((a) => a + 1), delay);
  }, []);

  useEffect(() => {
    if (!roomAccount) return;
    let alive = true;
    apiJson<LiveKitToken>("/api/livekit/token", { method: "POST", json: { user_id: roomAccount } })
      .then((t) => {
        if (!alive) return;
        setToken({ ...t, account: roomAccount });
        setHls(t.hls !== false);
        setError(null);
        setBackupFailed(null);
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
  }, [attempt, retrySoon, roomAccount]);

  useEffect(
    () => () => {
      if (retryTimer.current) clearTimeout(retryTimer.current);
    },
    [],
  );

  return (
    <div className={STAGE_SIZE} data-testid="live-video">
      {!playing && !backup && <Poster />}
      {!roomAccount ? (
        <Placeholder
          icon={SmartphoneIcon}
          title="Waiting for a phone"
          body="Open Blinder on an iPhone signed in to an account. Its camera appears here as soon as it starts streaming."
        />
      ) : backup && hlsUser ? (
        // WebRTC can't connect: show the same camera from the HLS output (a few seconds behind)
        // while the live connection keeps retrying in the background.
        <>
          <HlsPlayer userId={hlsUser} rewind={false} onUnavailable={onBackupUnavailable} />
          <span className={`absolute start-3 top-3 ${CHIP}`}>Backup player · a few seconds behind</span>
        </>
      ) : error ? (
        <Placeholder
          icon={VideoOffIcon}
          title="Live video unavailable"
          body="Blinder can't reach the video server right now. It tries again on its own."
          action={
            <Button size="sm" className="mt-2 rounded-full px-3.5" onClick={() => setAttempt((a) => a + 1)}>
              <RefreshCwIcon /> Retry now
            </Button>
          }
        />
      ) : current ? (
        <LiveKitRoom
          key={`${current.token}-${attempt}`}
          serverUrl={current.url}
          token={current.token}
          connect
          audio={false}
          video={false}
          // No adaptiveStream: it picks the layer from the player's size (360p for this stage on a
          // 1x screen) and pauses background tabs. The stage asks for the 1080p layer instead
          // (setVideoQuality above) and keeps playing in a background tab.
          options={{ adaptiveStream: false, dynacast: false }}
          onError={(e) => {
            setError(`Cannot reach the video server (${e.message}).`);
            retrySoon();
          }}
          onDisconnected={() => retrySoon(1000)}
          className="size-full"
        >
          <PhoneCamera roomAccount={current.account} onPlaying={setPlaying} />
          <DetectionsListener />
        </LiveKitRoom>
      ) : (
        <Placeholder icon={RefreshCwIcon} title="Preparing live video…" body="Requesting a viewing token." />
      )}
      {/* The boxes stay on the stage on the backup player too, whenever packets arrive. */}
      {!replay && <DetectionsOverlay identity={shownPhone?.identity ?? null} />}
      {replay && hlsUser && (
        <div className="absolute inset-0 z-10 bg-black">
          <HlsPlayer userId={hlsUser} rewind onUnavailable={endReplay} />
          <span className={`absolute start-3 top-3 ${CHIP}`}>Replay · last minute</span>
        </div>
      )}
      {playing && hlsUser && !error && (
        <Button
          size="sm"
          variant="secondary"
          className="absolute end-3 top-12 z-20 rounded-full bg-black/55 px-3 text-xs text-white/90 backdrop-blur-sm hover:bg-black/70"
          onClick={() => setReplay((r) => !r)}
          data-testid="live-replay-toggle"
        >
          {replay ? (
            <>
              <RadioIcon /> Back to live
            </>
          ) : (
            <>
              <HistoryIcon /> Replay last minute
            </>
          )}
        </Button>
      )}
    </div>
  );
}
