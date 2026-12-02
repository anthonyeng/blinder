"use client";

import {
  createContext,
  useCallback,
  useContext,
  useEffect,
  useRef,
  useState,
  useSyncExternalStore,
  type ReactNode,
} from "react";
import { apiFetch, apiJson, wsUrl } from "@/lib/api";
import type { Status, WsMessage, WsMessageOf, WsMessageType } from "@/lib/types";

export type ConnectionState = "connecting" | "open" | "reconnecting";

type Listener = (msg: WsMessage) => void;

/** Without a working socket (a proxy that does not pass WebSockets), GET /api/status this often. */
const STATUS_POLL_MS = 5_000;
/** The socket counts as working while a message came this recently (the server pushes status). */
const SOCKET_QUIET_MS = 15_000;

/**
 * One WebSocket per dashboard tab (GET /api/ws, admin cookie). Pages subscribe to
 * message types; the hub reconnects with exponential backoff and keeps the last
 * `status` message so any page can render live status immediately.
 */
class WsHub {
  state: ConnectionState = "connecting";
  status: Status | null = null;
  lastMessageAt = 0;
  private socket: WebSocket | null = null;
  private listeners = new Map<string, Set<Listener>>();
  private stateListeners = new Set<() => void>();
  private attempt = 0;
  private retryTimer: ReturnType<typeof setTimeout> | null = null;
  private pingTimer: ReturnType<typeof setInterval> | null = null;
  private pollTimer: ReturnType<typeof setInterval> | null = null;
  private stopped = true;
  private failuresSinceOpen = 0;
  /** The account the Live page shows ({"type":"watch"}): Claude's scene check runs only for it. */
  private watching: string | null = null;

  /** Tell the server which account is being watched (null: none); repeated on every reconnect. */
  watch(userId: string | null) {
    this.watching = userId;
    this.sendWatch();
  }

  private sendWatch() {
    const s = this.socket;
    if (s && s.readyState === WebSocket.OPEN)
      s.send(JSON.stringify({ type: "watch", user_id: this.watching }));
  }

  start() {
    if (!this.stopped) return;
    this.stopped = false;
    this.connect();
    if (!this.pollTimer) this.pollTimer = setInterval(() => void this.pollStatus(), STATUS_POLL_MS);
  }

  /**
   * The polling fallback: when no socket message came for a while (the socket is down, or a
   * proxy such as the Render website's /api rewrite does not pass WebSockets), read the status
   * over HTTP, so every page that shows the live status still works.
   */
  private async pollStatus() {
    if (this.stopped || Date.now() - this.lastMessageAt < SOCKET_QUIET_MS) return;
    let status: Status;
    try {
      status = await apiJson<Status>("/api/status");
    } catch {
      return; // offline, or signed out (apiFetch sends the browser to /login)
    }
    if (this.stopped || Date.now() - this.lastMessageAt < SOCKET_QUIET_MS) return;
    this.status = status;
    this.emitState();
    const msg = { type: "status", ...status } as WsMessage;
    this.listeners.get("status")?.forEach((l) => l(msg));
    this.listeners.get("*")?.forEach((l) => l(msg));
  }

  stop() {
    this.stopped = true;
    if (this.retryTimer) clearTimeout(this.retryTimer);
    if (this.pingTimer) clearInterval(this.pingTimer);
    if (this.pollTimer) clearInterval(this.pollTimer);
    this.retryTimer = null;
    this.pingTimer = null;
    this.pollTimer = null;
    const s = this.socket;
    this.socket = null;
    if (s) {
      s.onclose = null;
      s.close();
    }
  }

  on(type: WsMessageType | "*", listener: Listener) {
    let set = this.listeners.get(type);
    if (!set) {
      set = new Set();
      this.listeners.set(type, set);
    }
    set.add(listener);
    return () => {
      set.delete(listener);
    };
  }

  subscribeState = (listener: () => void) => {
    this.stateListeners.add(listener);
    return () => {
      this.stateListeners.delete(listener);
    };
  };

  private emitState() {
    this.stateListeners.forEach((l) => l());
  }

  private setState(state: ConnectionState) {
    if (this.state !== state) {
      this.state = state;
      this.emitState();
    }
  }

  private connect() {
    if (this.stopped) return;
    this.setState(this.attempt === 0 ? "connecting" : "reconnecting");
    let socket: WebSocket;
    try {
      socket = new WebSocket(wsUrl());
    } catch {
      this.scheduleRetry();
      return;
    }
    this.socket = socket;

    socket.onopen = () => {
      // Not a success yet: the server accepts and then closes with 4401 when signed out.
      // The back-off resets on the first message instead (see onmessage).
      this.setState("open");
      this.sendWatch();
      if (this.pingTimer) clearInterval(this.pingTimer);
      this.pingTimer = setInterval(() => {
        if (socket.readyState === WebSocket.OPEN) socket.send(JSON.stringify({ type: "ping" }));
      }, 20_000);
    };

    socket.onmessage = (event) => {
      let msg: WsMessage;
      try {
        msg = JSON.parse(String(event.data)) as WsMessage;
      } catch {
        return;
      }
      this.lastMessageAt = Date.now();
      this.attempt = 0;
      this.failuresSinceOpen = 0;
      if (msg.type === "status") {
        const { type: _type, ...rest } = msg;
        void _type;
        this.status = rest;
        this.emitState();
      }
      this.listeners.get(msg.type)?.forEach((l) => l(msg));
      this.listeners.get("*")?.forEach((l) => l(msg));
    };

    socket.onclose = (event) => {
      if (this.pingTimer) clearInterval(this.pingTimer);
      this.pingTimer = null;
      this.socket = null;
      // 4401 = "login required" from the server: stop retrying (a retry would be refused the
      // same way, once a second) and let apiFetch send the browser to /login.
      if (event.code === 4401) {
        this.stopped = true;
        this.setState("reconnecting");
        void apiFetch("/api/auth/me").catch(() => undefined);
        return;
      }
      this.scheduleRetry();
    };
    socket.onerror = () => {
      // onclose follows; nothing else to do.
    };
  }

  private scheduleRetry() {
    if (this.stopped) return;
    this.attempt += 1;
    this.failuresSinceOpen += 1;
    this.setState("reconnecting");
    // A handshake rejected for a missing/expired cookie looks like a plain close.
    // After a couple of failures, ask the API whether we are still signed in;
    // apiFetch redirects to /login on 401.
    if (this.failuresSinceOpen === 2) {
      void apiFetch("/api/auth/me").catch(() => undefined);
    }
    const base = Math.min(30_000, 1000 * 2 ** Math.min(this.attempt - 1, 5));
    const delay = base * (0.6 + Math.random() * 0.4);
    this.retryTimer = setTimeout(() => this.connect(), delay);
  }
}

const HubContext = createContext<WsHub | null>(null);

export function WsProvider({ children }: { children: ReactNode }) {
  const [hub] = useState(() => new WsHub());

  useEffect(() => {
    hub.start();
    return () => hub.stop();
  }, [hub]);

  return <HubContext.Provider value={hub}>{children}</HubContext.Provider>;
}

function useHub(): WsHub {
  const hub = useContext(HubContext);
  if (!hub) throw new Error("useHub must be used inside <WsProvider>");
  return hub;
}

/** Connection state of the shared socket. */
export function useConnectionState(): ConnectionState {
  const hub = useHub();
  return useSyncExternalStore(
    hub.subscribeState,
    () => hub.state,
    () => "connecting" as ConnectionState,
  );
}

/** The most recent `status` message (null until the first one arrives). */
export function useLiveStatus(): Status | null {
  const hub = useHub();
  return useSyncExternalStore(
    hub.subscribeState,
    () => hub.status,
    () => null,
  );
}

/**
 * While mounted, tell the server which account is watched (the Live page); back to none when
 * unmounted. `userId` null = "All accounts": no account is watched.
 */
export function useWatchAccount(userId: string | null, enabled = true): void {
  const hub = useHub();
  useEffect(() => {
    if (!enabled) return;
    hub.watch(userId);
    return () => hub.watch(null);
  }, [hub, userId, enabled]);
}

/** Run `handler` for every message of `type`. The latest handler is always used. */
export function useWsEvent<T extends WsMessageType>(type: T, handler: (msg: WsMessageOf<T>) => void): void {
  const hub = useHub();
  const ref = useRef(handler);
  useEffect(() => {
    ref.current = handler;
  });
  const stable = useCallback((msg: WsMessage) => ref.current(msg as WsMessageOf<T>), []);
  useEffect(() => hub.on(type, stable), [hub, type, stable]);
}
