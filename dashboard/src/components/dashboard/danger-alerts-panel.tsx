"use client";

import { MapPinIcon, SirenIcon } from "lucide-react";
import { useCallback, useEffect, useState } from "react";
import { useAccounts, withAccount } from "@/lib/accounts";
import { apiJson, apiUrl } from "@/lib/api";
import { danger, headline, statusText, type DangerAlert } from "@/lib/danger";
import { ago, dateTime } from "@/lib/format";
import { useNow } from "@/lib/use-now";
import { cn } from "@/lib/utils";
import { useWsEvent } from "@/lib/ws";

const STATUS_TONE: Record<DangerAlert["status"], string> = {
  open: "bg-signal/12 text-signal",
  acknowledged: "bg-[#ff9500]/15 text-[#c93400] dark:text-[#ff9f0a]",
  cancelled: "bg-raised text-muted-foreground",
};

/**
 * Danger alerts from the phones (SOS, fall, camera danger, not moving) for the team: newest first,
 * re-read on every WebSocket `danger_alert` event and every 10 s.
 */
export function DangerAlertsPanel() {
  const { accountId } = useAccounts();
  const path = withAccount("/api/danger-alerts?limit=10", accountId);
  const [state, setState] = useState<{ path: string; items: DangerAlert[]; error: string | null } | null>(
    null,
  );
  const now = useNow();

  const load = useCallback(async () => {
    try {
      const page = await apiJson<{ items: DangerAlert[] }>(path);
      setState({ path, items: page.items, error: null });
    } catch (err) {
      setState({ path, items: [], error: err instanceof Error ? err.message : "Could not load." });
    }
  }, [path]);

  useEffect(() => {
    // eslint-disable-next-line react-hooks/set-state-in-effect -- the state is set after the request resolves
    void load();
    const timer = setInterval(() => void load(), 10_000);
    return () => clearInterval(timer);
  }, [load]);
  useWsEvent("danger_alert", () => void load());

  const current = state?.path === path ? state : null;
  const items = current?.items ?? [];
  const open = items.filter((a) => a.status === "open").length;

  return (
    <section
      className="min-w-0 rounded-2xl bg-card p-5 shadow-card"
      aria-label="Danger alerts"
      data-testid="danger-alerts"
    >
      <div className="mb-3 flex items-center justify-between gap-2">
        <h2 className="flex items-center gap-2 font-semibold">
          <SirenIcon
            className={cn("size-4", open ? "text-signal" : "text-muted-foreground")}
            aria-hidden="true"
          />
          Danger alerts
        </h2>
        {open > 0 && (
          <span className="rounded-full bg-signal px-2 py-0.5 text-xs font-semibold text-signal-foreground">
            {open} open
          </span>
        )}
      </div>
      {current?.error && <p className="text-sm text-destructive">{current.error}</p>}
      {current && !current.error && !items.length && (
        <p className="text-sm text-muted-foreground">
          None yet. The phone sends one for an SOS, a fall, a car or stairs close ahead, or no movement; the
          family sees it on their home page.
        </p>
      )}
      <ol className="space-y-2">
        {items.map((a) => {
          const name = a.person.name ?? a.person.email ?? "Someone";
          return (
            <li key={a.id} className="flex items-center gap-3 rounded-xl bg-raised/60 p-2.5 text-sm">
              {a.has_snapshot ? (
                <a
                  href={apiUrl(danger.adminSnapshot(a.id))}
                  target="_blank"
                  rel="noreferrer"
                  className="block size-12 shrink-0 overflow-hidden rounded-lg bg-muted"
                >
                  {/* eslint-disable-next-line @next/next/no-img-element -- authenticated API image, not a static asset */}
                  <img
                    src={apiUrl(danger.adminSnapshot(a.id))}
                    alt=""
                    loading="lazy"
                    className="size-full object-cover"
                  />
                </a>
              ) : (
                <span
                  className="grid size-12 shrink-0 place-items-center rounded-lg bg-muted"
                  aria-hidden="true"
                >
                  <SirenIcon className="size-4 text-muted-foreground" />
                </span>
              )}
              <span className="min-w-0 flex-1">
                <span className="block truncate font-medium">{headline(a, name)}</span>
                <span className="block truncate text-xs text-muted-foreground">
                  {a.person.email ?? a.person.id}
                  {a.trigger ? ` · ${a.trigger}` : ""}
                </span>
              </span>
              {a.maps_url && (
                <a
                  href={a.maps_url}
                  target="_blank"
                  rel="noreferrer"
                  className="grid size-8 shrink-0 place-items-center rounded-full text-primary hover:bg-primary/10"
                  aria-label={`See where on the map (${name})`}
                >
                  <MapPinIcon className="size-4" aria-hidden="true" />
                </a>
              )}
              <span className="flex shrink-0 flex-col items-end gap-1">
                <span className={cn("rounded-full px-2 py-0.5 text-xs font-medium", STATUS_TONE[a.status])}>
                  {a.status === "open"
                    ? "Open"
                    : a.status === "cancelled"
                      ? "Cancelled"
                      : statusText({ ...a, acknowledged_by_me: false }, name)}
                </span>
                <span className="tabular text-xs text-muted-foreground" title={dateTime(a.created_at)}>
                  {now ? ago(a.created_at, now) : dateTime(a.created_at)}
                </span>
              </span>
            </li>
          );
        })}
      </ol>
    </section>
  );
}
