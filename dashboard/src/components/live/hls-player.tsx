"use client";

import { useEffect, useRef, useState } from "react";
import { apiUrl } from "@/lib/api";

/**
 * The account's video as LL-HLS (docs/STREAMING.md): the "replay the last minute" player and the
 * fallback when WebRTC can't connect. It is 2-4 s behind live, so the live view stays on WebRTC.
 * The API proxies it from MediaMTX: /api/live/hls/<account> for the team (admin session),
 * /api/family/people/<person>/hls for a family member linked to that person. hls.js (vendored in public/vendor, so the demo
 * works offline) plays LL-HLS wherever Media Source Extensions exist; Chrome's own HLS player
 * cannot parse LL-HLS parts, so it is only the fallback where MSE is missing (iPhone Safari).
 */

interface HlsInstance {
  loadSource(src: string): void;
  attachMedia(video: HTMLVideoElement): void;
  on(event: string, cb: (event: string, data: { fatal?: boolean }) => void): void;
  destroy(): void;
}
interface HlsStatic {
  new (config: Record<string, unknown>): HlsInstance;
  isSupported(): boolean;
  Events: { ERROR: string };
}
declare global {
  interface Window {
    Hls?: HlsStatic;
  }
}

let hlsLoading: Promise<HlsStatic | null> | null = null;
function loadHls(): Promise<HlsStatic | null> {
  if (window.Hls) return Promise.resolve(window.Hls);
  hlsLoading ??= new Promise((resolve) => {
    const script = document.createElement("script");
    script.src = "/vendor/hls.min.js"; // hls.js 1.6.15 (Apache-2.0)
    script.onload = () => resolve(window.Hls ?? null);
    script.onerror = () => {
      hlsLoading = null;
      resolve(null);
    };
    document.head.appendChild(script);
  });
  return hlsLoading;
}

export function HlsPlayer({
  userId,
  rewind,
  onUnavailable,
  basePath,
}: {
  userId: string;
  /** Start at the oldest second of the 60-second window instead of the live edge. */
  rewind: boolean;
  onUnavailable?: () => void;
  /** Where the playlist lives; the team's route by default. */
  basePath?: string;
}) {
  const ref = useRef<HTMLVideoElement>(null);
  const [failed, setFailed] = useState(false);
  const src = apiUrl(`${basePath ?? `/api/live/hls/${userId}`}/index.m3u8`);

  useEffect(() => {
    const video = ref.current;
    if (!video) return;
    let hls: HlsInstance | null = null;
    let alive = true;
    void loadHls().then((Hls) => {
      if (!alive) return;
      if (Hls?.isSupported()) {
        hls = new Hls({
          lowLatencyMode: true,
          // The API checks the session cookie (team or family) on every playlist and segment.
          xhrSetup: (xhr: XMLHttpRequest) => {
            xhr.withCredentials = true;
          },
        });
        hls.on(Hls.Events.ERROR, (_e, data) => {
          if (data.fatal) {
            setFailed(true);
            onUnavailable?.();
          }
        });
        hls.loadSource(src);
        hls.attachMedia(video);
      } else {
        video.src = src; // Safari: native (LL-)HLS
      }
    });
    const onLoaded = () => {
      if (rewind && video.seekable.length > 0) video.currentTime = video.seekable.start(0);
      void video.play().catch(() => undefined);
    };
    const onError = () => {
      setFailed(true);
      onUnavailable?.();
    };
    video.addEventListener("loadedmetadata", onLoaded);
    video.addEventListener("error", onError);
    return () => {
      alive = false;
      hls?.destroy();
      video.removeEventListener("loadedmetadata", onLoaded);
      video.removeEventListener("error", onError);
    };
  }, [src, rewind, onUnavailable]);

  if (failed) {
    return (
      <div className="flex size-full items-center justify-center p-6 text-center text-sm text-white/80">
        The replay isn&apos;t available right now: the phone is not streaming.
      </div>
    );
  }
  return (
    <video
      ref={ref}
      className="size-full bg-black object-contain"
      autoPlay
      muted
      playsInline
      controls
      data-testid="live-hls"
      aria-label={
        rewind
          ? "Replay of the last minute of the phone's camera"
          : "Phone camera (HLS, a few seconds behind)"
      }
    />
  );
}
