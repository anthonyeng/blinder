"use client";

import { useEffect, useState } from "react";
import { wsUrl } from "@/lib/api";
import type { Scene } from "@/lib/types";

/**
 * Claude's newest "what's around" for one person the family member looks after, over the family
 * WebSocket (GET /api/family/ws, the `blinder_family` cookie). The server sends a family member
 * only events about their own people; "watch" makes Claude look at this person's camera every
 * few seconds while the page is open. null until the first one arrives.
 */
export function useFamilyScene(personId: string): Scene | null {
  const [scene, setScene] = useState<Scene | null>(null);
  useEffect(() => {
    let socket: WebSocket | null = null;
    let stopped = false;
    let attempt = 0;
    let retry: ReturnType<typeof setTimeout> | undefined;
    let ping: ReturnType<typeof setInterval> | undefined;
    const connect = () => {
      try {
        socket = new WebSocket(wsUrl("/api/family/ws"));
      } catch {
        return;
      }
      const s = socket;
      s.onopen = () => {
        s.send(JSON.stringify({ type: "watch", user_id: personId }));
        ping = setInterval(() => {
          if (s.readyState === WebSocket.OPEN) s.send(JSON.stringify({ type: "ping" }));
        }, 20_000);
      };
      s.onmessage = (event) => {
        attempt = 0;
        try {
          const msg = JSON.parse(String(event.data)) as { type?: string; scene?: Scene };
          if (msg.type === "scene" && msg.scene?.user_id === personId) setScene(msg.scene);
        } catch {
          // not JSON: ignore
        }
      };
      s.onclose = (event) => {
        clearInterval(ping);
        if (stopped || event.code === 4401) return; // signed out: the page sends them to sign in
        attempt += 1;
        retry = setTimeout(connect, Math.min(30_000, 1000 * 2 ** Math.min(attempt, 5)));
      };
    };
    connect();
    return () => {
      stopped = true;
      clearTimeout(retry);
      clearInterval(ping);
      socket?.close();
    };
  }, [personId]);
  return scene;
}

/**
 * Listen to the family WebSocket for any message (e.g. `danger_alert`, pushed the moment an alert
 * is created, acknowledged or cancelled). Reconnects with backoff; returns a function that stops it.
 * Used so the family page shows a new alert at once instead of on its next poll.
 */
export function listenFamilySocket(onMessage: (msg: { type?: string }) => void): () => void {
  let socket: WebSocket | null = null;
  let stopped = false;
  let attempt = 0;
  let retry: ReturnType<typeof setTimeout> | undefined;
  let ping: ReturnType<typeof setInterval> | undefined;
  const connect = () => {
    if (stopped) return;
    try {
      socket = new WebSocket(wsUrl("/api/family/ws"));
    } catch {
      return;
    }
    const s = socket;
    s.onopen = () => {
      attempt = 0;
      ping = setInterval(() => {
        if (s.readyState === WebSocket.OPEN) s.send(JSON.stringify({ type: "ping" }));
      }, 20_000);
    };
    s.onmessage = (event) => {
      try {
        onMessage(JSON.parse(String(event.data)) as { type?: string });
      } catch {
        // not JSON: ignore
      }
    };
    s.onclose = (event) => {
      clearInterval(ping);
      if (stopped || event.code === 4401) return;
      attempt += 1;
      retry = setTimeout(connect, Math.min(30_000, 1000 * 2 ** Math.min(attempt, 5)));
    };
  };
  connect();
  return () => {
    stopped = true;
    clearTimeout(retry);
    clearInterval(ping);
    socket?.close();
  };
}
