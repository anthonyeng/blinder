"use client";

import {
  BellRingIcon,
  CarFrontIcon,
  CheckIcon,
  FootprintsIcon,
  HandIcon,
  MapPinIcon,
  PersonStandingIcon,
  ShieldIcon,
  TriangleAlertIcon,
} from "lucide-react";
import { useState } from "react";
import { SecondaryButton } from "@/components/family/ui";
import { apiUrl } from "@/lib/api";
import {
  askNotificationPermission,
  danger,
  headline,
  notificationPermission,
  playAlarm,
  playChime,
  soundIsOn,
  statusText,
  triggerText,
  unlockSound,
  when,
  type DangerAlert,
  type FamilyAlerts,
  type NotifyPermission,
} from "@/lib/danger";
import { useNow } from "@/lib/use-now";
import { cn } from "@/lib/utils";

/** After "I'm on it" the alert stays at the top (quietly) this long; after "I'm OK", this long. */
const ACKED_STAYS_MS = 2 * 3600_000;
const CANCELLED_STAYS_MS = 15 * 60_000;

function KindIcon({ alert, className }: { alert: DangerAlert; className?: string }) {
  const Icon =
    alert.kind === "sos"
      ? HandIcon
      : alert.kind === "fall"
        ? PersonStandingIcon
        : alert.kind === "not_moving"
          ? FootprintsIcon
          : alert.trigger === "stairs_ahead"
            ? TriangleAlertIcon
            : CarFrontIcon;
  return <Icon className={className} aria-hidden="true" />;
}

function accuracy(a: DangerAlert): string | null {
  if (a.accuracy_m == null) return null;
  return a.accuracy_m < 1000
    ? `within ${Math.round(a.accuracy_m)} m`
    : `within ${(a.accuracy_m / 1000).toFixed(1)} km`;
}

/** The phone's picture; hidden if it is gone (snapshots are kept 7 days). Opens full size. */
function Snapshot({ alert, className }: { alert: DangerAlert; className?: string }) {
  const [failed, setFailed] = useState(false);
  if (!alert.has_snapshot || failed) return null;
  const src = apiUrl(danger.familySnapshot(alert.id));
  return (
    <a
      href={src}
      target="_blank"
      rel="noreferrer"
      className={cn("block shrink-0 overflow-hidden rounded-2xl bg-black/20", className)}
    >
      {/* eslint-disable-next-line @next/next/no-img-element -- authenticated API image, not a static asset */}
      <img
        src={src}
        alt={`What ${alert.person.name ?? "the phone"}'s camera saw`}
        onError={() => setFailed(true)}
        className="size-full object-cover"
      />
    </a>
  );
}

function OpenAlert({
  alert,
  now,
  onAck,
}: {
  alert: DangerAlert;
  now: number;
  onAck: (a: DangerAlert) => Promise<void>;
}) {
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const how = triggerText(alert);
  const near = accuracy(alert);
  return (
    <section
      aria-labelledby={`alert-${alert.id}`}
      data-testid="danger-open"
      className="overflow-hidden rounded-3xl bg-[#e3241b] text-white shadow-[0_10px_30px_rgb(227_36_27/0.35)] dark:bg-[#d70015]"
    >
      <div className="flex flex-col gap-6 p-6 sm:flex-row sm:p-8">
        <div className="min-w-0 flex-1">
          <p className="flex items-center gap-2 text-[0.9375rem] font-medium text-white/90">
            <span className="relative grid size-7 place-items-center rounded-full bg-white/20">
              <span className="absolute inset-0 animate-ping rounded-full bg-white/25 motion-reduce:hidden" />
              <KindIcon alert={alert} className="relative size-4" />
            </span>
            {when(alert.created_at, now) || "Now"}
          </p>
          <h2
            id={`alert-${alert.id}`}
            className="mt-3 text-[2rem] leading-[1.1] font-semibold tracking-[-0.025em] text-balance sm:text-[2.5rem]"
          >
            {headline(alert)}
          </h2>
          {how && <p className="mt-2 text-[1.0625rem] text-white/90">{how}</p>}
          <div className="mt-6 flex flex-wrap items-center gap-3">
            <button
              type="button"
              disabled={busy}
              onClick={async () => {
                setBusy(true);
                setError(null);
                try {
                  await onAck(alert);
                } catch (err) {
                  setError(err instanceof Error ? err.message : "Could not reach the server. Try again.");
                } finally {
                  setBusy(false);
                }
              }}
              className="inline-flex h-12 items-center rounded-full bg-white px-7 text-[1.0625rem] font-semibold text-[#c4161c] transition-opacity hover:opacity-90 focus-visible:ring-4 focus-visible:ring-white/50 focus-visible:outline-none disabled:opacity-60"
            >
              {busy ? "Telling the family…" : "I’m on it"}
            </button>
            {alert.maps_url ? (
              <a
                href={alert.maps_url}
                target="_blank"
                rel="noreferrer"
                className="inline-flex h-12 items-center gap-2 rounded-full bg-white/15 px-6 text-[1.0625rem] font-medium text-white ring-1 ring-white/45 transition-colors hover:bg-white/25"
              >
                <MapPinIcon className="size-5" aria-hidden="true" />
                See on the map
              </a>
            ) : (
              <span className="text-[0.9375rem] text-white/85">The phone did not send a location.</span>
            )}
          </div>
          {near && alert.maps_url && <p className="mt-3 text-sm text-white/80">Location {near}</p>}
          {error && (
            <p role="alert" className="mt-3 rounded-xl bg-black/20 px-3 py-2 text-[0.9375rem]">
              {error}
            </p>
          )}
        </div>
        <Snapshot alert={alert} className="aspect-[4/3] w-full sm:w-80" />
      </div>
    </section>
  );
}

function QuietAlert({ alert, now }: { alert: DangerAlert; now: number }) {
  const cancelled = alert.status === "cancelled";
  return (
    <section
      data-testid="danger-quiet"
      className="flex flex-wrap items-center gap-4 rounded-3xl bg-card p-5 shadow-card ring-1 ring-black/[0.04] sm:p-6 dark:ring-white/[0.06]"
    >
      <span
        className={cn(
          "grid size-11 shrink-0 place-items-center rounded-full text-white",
          cancelled ? "bg-[#34c759]" : "bg-[#ff9500]",
        )}
        aria-hidden="true"
      >
        {cancelled ? (
          <CheckIcon className="size-5" strokeWidth={2.6} />
        ) : (
          <KindIcon alert={alert} className="size-5" />
        )}
      </span>
      <div className="min-w-[11rem] flex-1">
        <p className="text-[1.125rem] font-semibold tracking-[-0.01em]">{statusText(alert)}</p>
        <p className="text-[0.9375rem] text-muted-foreground">
          {headline(alert)} · {when(alert.created_at, now)}
        </p>
      </div>
      {!cancelled && alert.maps_url && (
        <a
          href={alert.maps_url}
          target="_blank"
          rel="noreferrer"
          className="inline-flex items-center gap-1.5 font-medium text-primary hover:underline"
        >
          <MapPinIcon className="size-4" aria-hidden="true" />
          See on the map
        </a>
      )}
      {!cancelled && <Snapshot alert={alert} className="size-20 rounded-xl" />}
    </section>
  );
}

/** The alert area at the very top of the family home: red while open, quieter after. */
export function ActiveAlerts({ danger: state }: { danger: FamilyAlerts }) {
  const now = useNow();
  const alerts = state.alerts ?? [];
  const shown = alerts.filter((a) => {
    if (a.status === "open") return true;
    if (!now) return false;
    const age = now - new Date(a.cancelled_at ?? a.acknowledged_at ?? a.created_at).getTime();
    return a.status === "acknowledged" ? age < ACKED_STAYS_MS : age < CANCELLED_STAYS_MS;
  });
  const open = shown.filter((a) => a.status === "open");
  const quiet = shown.filter((a) => a.status !== "open");

  async function ack(a: DangerAlert) {
    state.replace(await danger.ack(a.id));
  }

  return (
    <>
      <p className="sr-only" aria-live="assertive">
        {state.announcement}
      </p>
      {shown.length > 0 && (
        <div className="mb-10 space-y-4" data-testid="danger-active">
          {open.map((a) => (
            <OpenAlert key={a.id} alert={a} now={now} onAck={ack} />
          ))}
          {quiet.map((a) => (
            <QuietAlert key={a.id} alert={a} now={now} />
          ))}
        </div>
      )}
    </>
  );
}

/** "Turn on alert sound and notifications": the click is what lets the browser play sound. */
function AlertSoundControl() {
  const [sound, setSound] = useState(soundIsOn);
  const [permission, setPermission] = useState<NotifyPermission>(notificationPermission);
  const notifyOk = permission === "granted" || permission === "unsupported";

  if (sound && notifyOk) {
    return (
      <span className="flex items-center gap-3 text-sm">
        <span className="inline-flex items-center gap-1.5 font-medium text-[#248a3d] dark:text-[#30d158]">
          <CheckIcon className="size-4" strokeWidth={2.6} aria-hidden="true" />
          Sound{permission === "granted" ? " and notifications" : ""} on
        </span>
        <button type="button" onClick={playAlarm} className="font-medium text-primary hover:underline">
          Test
        </button>
      </span>
    );
  }
  return (
    <div className="flex w-full flex-col items-stretch gap-1 sm:w-auto sm:items-end">
      <SecondaryButton
        type="button"
        className="h-auto min-h-10 py-2 text-balance"
        onClick={async () => {
          const on = await unlockSound();
          setSound(on);
          if (on) playChime();
          setPermission(await askNotificationPermission());
        }}
      >
        <BellRingIcon className="size-4" aria-hidden="true" />
        Turn on alert sound and notifications
      </SecondaryButton>
      {permission === "denied" && (
        <span className="text-xs text-muted-foreground">Notifications are blocked in this browser.</span>
      )}
    </div>
  );
}

function Dot({ alert }: { alert: DangerAlert }) {
  return (
    <span
      aria-hidden="true"
      className={cn(
        "mt-[0.45rem] size-2.5 shrink-0 rounded-full",
        alert.status === "open"
          ? "bg-[#ff3b30]"
          : alert.status === "acknowledged"
            ? "bg-[#ff9500]"
            : "bg-[#34c759]",
      )}
    />
  );
}

/** Safety alerts: the sound/notification switch and a short history. */
export function AlertHistory({ danger: state, personName }: { danger: FamilyAlerts; personName: string }) {
  const now = useNow();
  const [all, setAll] = useState(false);
  const alerts = state.alerts ?? [];
  const list = all ? alerts : alerts.slice(0, 5);
  return (
    <section
      aria-labelledby="safety-alerts"
      className="rounded-3xl bg-card p-6 shadow-card sm:p-7"
      data-testid="danger-history"
    >
      <div className="mb-5 flex flex-wrap items-start justify-between gap-3">
        <div>
          <h2
            id="safety-alerts"
            className="flex items-center gap-2.5 text-[1.125rem] font-semibold tracking-[-0.01em]"
          >
            <span className="text-primary">
              <ShieldIcon className="size-5" aria-hidden="true" />
            </span>
            Safety alerts
          </h2>
          <p className="mt-1 max-w-xl text-[0.9375rem] text-muted-foreground">
            If {personName} asks for help, falls, stops moving, or a car comes close, it shows here at once.
          </p>
        </div>
        <AlertSoundControl />
      </div>
      {state.error && <p className="mb-3 text-sm text-destructive">{state.error}</p>}
      {state.alerts === null && !state.error ? (
        <div
          className="h-12 animate-pulse rounded-2xl bg-black/[0.04] dark:bg-white/[0.06]"
          aria-busy="true"
        />
      ) : alerts.length === 0 ? (
        <p className="rounded-2xl bg-background px-4 py-3 text-[0.9375rem] text-muted-foreground">
          No alerts so far.
        </p>
      ) : (
        <>
          <ol className="divide-y divide-border overflow-hidden rounded-2xl bg-background">
            {list.map((a) => (
              <li key={a.id} className="flex items-start gap-3 px-4 py-3 text-[0.9375rem]">
                <Dot alert={a} />
                <span className="min-w-0 flex-1 sm:flex sm:items-baseline sm:gap-3">
                  <span className="block font-medium sm:flex-1">{headline(a)}</span>
                  <span className="block text-muted-foreground">
                    {a.status === "open" ? "Open" : statusText(a)}
                    <span className="sm:hidden"> · {when(a.created_at, now)}</span>
                  </span>
                </span>
                <span className="hidden w-24 shrink-0 pt-px text-end text-sm text-muted-foreground tabular-nums sm:block">
                  {when(a.created_at, now)}
                </span>
              </li>
            ))}
          </ol>
          {alerts.length > 5 && (
            <button
              type="button"
              onClick={() => setAll((x) => !x)}
              className="mt-3 px-1 text-[0.9375rem] font-medium text-primary hover:underline"
            >
              {all ? "Show fewer" : `Show all ${alerts.length}`}
            </button>
          )}
        </>
      )}
    </section>
  );
}
