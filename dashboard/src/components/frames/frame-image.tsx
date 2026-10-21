"use client";

import { ImageOffIcon } from "lucide-react";
import { useState } from "react";
import { apiUrl } from "@/lib/api";
import { cn } from "@/lib/utils";

/**
 * A stored frame. The API serves it at /api/frames/{id}/image behind the admin
 * cookie; the dashboard and the API are the same site, so a plain <img> sends the
 * cookie. When the cleanup job has deleted the frame the API answers 404 and we
 * show "deleted" instead of a broken image.
 */
export function FrameImage({
  src,
  alt,
  className,
  fit = "cover",
}: {
  src: string;
  alt: string;
  className?: string;
  fit?: "cover" | "contain";
}) {
  const [failed, setFailed] = useState(false);
  const [loaded, setLoaded] = useState(false);

  if (failed) {
    return (
      <div
        className={cn(
          "flex flex-col items-center justify-center gap-1 bg-muted text-xs text-muted-foreground",
          className,
        )}
        role="img"
        aria-label={`${alt} (deleted)`}
      >
        <ImageOffIcon className="size-4" aria-hidden="true" />
        <span>deleted</span>
      </div>
    );
  }
  return (
    <div className={cn("relative overflow-hidden bg-muted", className)}>
      {/* eslint-disable-next-line @next/next/no-img-element -- authenticated API image, not a static asset */}
      <img
        src={apiUrl(src)}
        alt={alt}
        loading="lazy"
        decoding="async"
        onLoad={() => setLoaded(true)}
        onError={() => setFailed(true)}
        className={cn(
          "size-full transition-opacity duration-300",
          fit === "cover" ? "object-cover" : "object-contain",
          loaded ? "opacity-100" : "opacity-0",
        )}
      />
    </div>
  );
}
