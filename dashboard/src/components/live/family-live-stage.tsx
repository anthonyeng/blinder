"use client";

import { LiveKitRoom, useConnectionState, VideoTrack } from "@livekit/components-react";
import { ConnectionState, RemoteVideoTrack } from "livekit-client";
import { HistoryIcon, RadioIcon, RefreshCwIcon, SmartphoneIcon, VideoOffIcon } from "lucide-react";
import { useCallback, useEffect, useRef, useState } from "react";
import { DetectionsOverlay } from "@/components/live/detections-overlay";
import { HlsPlayer } from "@/components/live/hls-player";
import { LiveBadge, STAGE_SIZE } from "@/components/live/live-badge";
import {
  CHIP,
  DetectionsListener,
  Placeholder,
  StreamHealth,
  usePhoneCamera,
} from "@/components/live/live-video";
import { Button } from "@/components/ui/button";
import { ApiError, apiJson } from "@/lib/api";
import { possessive } from "@/lib/family-panel";
import type { LiveKitToken } from "@/lib/types";

/** Why there is no live picture, as the family member should read it. */
type Problem = { kind: "plan" | "lite" | "network"; message: string };

function problemOf(err: unknown): Problem {
  if (err instanceof ApiError && err.status === 402) return { kind: "plan", message: err.message };
  if (err instanceof ApiError && err.status === 409) return { kind: "lite", message: err.message };
  return { kind: "network", message: err instanceof Error ? err.message : "Could not get a video token." };
}

function Camera({
  them,
  onPhone,
}: {
  them: string;
  /** The phone shown (LiveKit identity), for the boxes and the list; null while none streams. */
  onPhone: (identity: string | null, playing: boolean) => void;
}) {
  const state = useConnectionState();
  // The room is this person's own (person-<id>): every phone in it is theirs.
  const camera = usePhoneCamera(null);
  const identity = camera?.participant.identity ?? null;
  const playing = state === ConnectionState.Connected && Boolean(camera);
  useEffect(() => onPhone(identity, playing), [identity, playing, onPhone]);

  if (state !== ConnectionState.Connected) {
    return (
      <Placeholder
        icon={RefreshCwIcon}
        title={state === ConnectionState.Reconnecting ? "Reconnecting…" : "Connecting…"}
        body={`${possessive(them)} camera appears as soon as the connection is ready.`}
      />
    );
  }
  if (!camera) {
    return (
      <Placeholder
        icon={SmartphoneIcon}
        title={`Waiting for ${possessive(them)} iPhone`}
        body={`The picture appears here as soon as Blinder is open on ${possessive(them)} iPhone.`}
      />
    );
  }
  const track = camera.publication.track;
  return (
    <>
      <VideoTrack
        trackRef={camera}
        className="size-full object-contain"
        aria-label={`Live camera from ${possessive(them)} iPhone`}
      />
      <span className="absolute start-3 top-3">
        <LiveBadge />
      </span>
      <span className={`absolute start-3 bottom-3 ${CHIP}`}>Faces blurred on the phone</span>
      {track instanceof RemoteVideoTrack && <StreamHealth track={track} />}
    </>
  );
}

/**
 * The live camera of one person the family member looks after, with the phone's detection boxes
 * tracked over it. The server gives this browser a token for that person's own LiveKit room only
 * (POST /api/family/people/<id>/live-token: subscribe only, hidden), so nothing of anyone else's
 * can arrive here. "Replay last minute" and the backup player use the person's LL-HLS output
 * (full mode only; in cloud mode the token says `hls: false` and the stage has neither).
 */
export default function FamilyLiveStage({
  personId,
  them,
  onPhone,
}: {
  personId: string;
  them: string;
  onPhone: (identity: string | null) => void;
}) {
  const [token, setToken] = useState<LiveKitToken | null>(null);
  const [problem, setProblem] = useState<Problem | null>(null);
  const [attempt, setAttempt] = useState(0);
  const [phone, setPhone] = useState<string | null>(null);
  const [playing, setPlaying] = useState(false);
  const [replay, setReplay] = useState(false);
  const [backupFailed, setBackupFailed] = useState(false);
  // The LL-HLS backup/replay exists only where the server reads the video: not in cloud mode
  // (the token says `hls: false`), and not before a token said so.
  const [hls, setHls] = useState(false);
  const retryTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const hlsPath = `/api/family/people/${personId}/hls`;

  const retrySoon = useCallback((delay = 3000) => {
    if (retryTimer.current) clearTimeout(retryTimer.current);
    retryTimer.current = setTimeout(() => setAttempt((a) => a + 1), delay);
  }, []);

  useEffect(() => {
    let alive = true;
    apiJson<LiveKitToken>(`/api/family/people/${personId}/live-token`, { method: "POST" })
      .then((t) => {
        if (!alive) return;
        setToken(t);
        setHls(t.hls !== false);
        setProblem(null);
        setBackupFailed(false);
      })
      .catch((err: unknown) => {
        if (!alive) return;
        const p = problemOf(err);
        setToken(null);
        setProblem(p);
        // A plan that ended or a server without live video does not fix itself in seconds.
        retrySoon(p.kind === "network" ? 3000 : 60_000);
      });
    return () => {
      alive = false;
    };
  }, [personId, attempt, retrySoon]);

  useEffect(
    () => () => {
      if (retryTimer.current) clearTimeout(retryTimer.current);
    },
    [],
  );

  const onCamera = useCallback(
    (identity: string | null, isPlaying: boolean) => {
      setPhone(identity);
      setPlaying(isPlaying);
      onPhone(identity);
    },
    [onPhone],
  );
  const endReplay = useCallback(() => setReplay(false), []);
  const backupGone = useCallback(() => setBackupFailed(true), []);
  const backup = hls && problem?.kind === "network" && !backupFailed;

  return (
    <div className={STAGE_SIZE} data-testid="family-live-video">
      {problem?.kind === "plan" ? (
        <Placeholder
          icon={VideoOffIcon}
          title="The plan has ended"
          body={`Restart Blinder Plus below to see ${possessive(them)} camera again.`}
        />
      ) : problem?.kind === "lite" ? (
        <Placeholder
          icon={VideoOffIcon}
          title="No live video on this server"
          body="This Blinder server runs without live video right now."
        />
      ) : backup ? (
        // WebRTC can't connect: the same camera from the HLS output, a few seconds behind,
        // while the live connection keeps retrying.
        <>
          <HlsPlayer userId={personId} basePath={hlsPath} rewind={false} onUnavailable={backupGone} />
          <span className={`absolute start-3 top-3 ${CHIP}`}>Backup player · a few seconds behind</span>
        </>
      ) : problem ? (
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
      ) : token ? (
        <LiveKitRoom
          key={`${token.token}-${attempt}`}
          serverUrl={token.url}
          token={token.token}
          connect
          audio={false}
          video={false}
          options={{ adaptiveStream: false, dynacast: false }}
          onError={(e) => {
            setProblem({ kind: "network", message: e.message });
            retrySoon();
          }}
          onDisconnected={() => retrySoon(1000)}
          className="size-full"
        >
          <Camera them={them} onPhone={onCamera} />
          <DetectionsListener />
        </LiveKitRoom>
      ) : (
        <Placeholder icon={RefreshCwIcon} title="Preparing live video…" body="One moment." />
      )}
      {!replay && <DetectionsOverlay identity={phone} />}
      {replay && hls && (
        <div className="absolute inset-0 z-10 bg-black">
          <HlsPlayer userId={personId} basePath={hlsPath} rewind onUnavailable={endReplay} />
          <span className={`absolute start-3 top-3 ${CHIP}`}>Replay · last minute</span>
        </div>
      )}
      {playing && hls && !problem && (
        <Button
          size="sm"
          variant="secondary"
          className="absolute end-3 top-3 z-20 rounded-full bg-black/55 px-3 text-xs text-white/90 backdrop-blur-sm hover:bg-black/70"
          onClick={() => setReplay((r) => !r)}
          data-testid="family-replay-toggle"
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
