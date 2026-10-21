"use client";

import { useEffect, useState } from "react";
import { apiJson } from "@/lib/api";
import { DEFAULT_CONFIDENCE_THRESHOLD, type PublicConfig } from "@/lib/types";

let cached: Promise<PublicConfig> | null = null;

/** GET /api/config, fetched once per tab and shared. */
export function useServerConfig(): PublicConfig | null {
  const [config, setConfig] = useState<PublicConfig | null>(null);
  useEffect(() => {
    let alive = true;
    cached ??= apiJson<PublicConfig>("/api/config").catch((err) => {
      cached = null;
      throw err;
    });
    cached.then((c) => alive && setConfig(c)).catch(() => undefined);
    return () => {
      alive = false;
    };
  }, []);
  return config;
}

export function useConfidenceThreshold(): number {
  const config = useServerConfig();
  return config?.confidence_threshold ?? DEFAULT_CONFIDENCE_THRESHOLD;
}
