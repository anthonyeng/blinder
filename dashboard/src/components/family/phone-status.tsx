"use client";

import {
  BatteryChargingIcon,
  BatteryFullIcon,
  BatteryIcon,
  BatteryLowIcon,
  BatteryMediumIcon,
  CameraIcon,
  CameraOffIcon,
  SmartphoneIcon,
  ThermometerIcon,
  WifiIcon,
  WifiOffIcon,
  SignalIcon,
} from "lucide-react";
import { useCallback, type ReactNode } from "react";
import { Group } from "@/components/family/ui";
import { PanelCard, Quiet } from "@/components/family/panel-card";
import { when } from "@/lib/danger";
import { panel, possessive, usePolled, type PhoneStatus } from "@/lib/family-panel";
import { useNow } from "@/lib/use-now";
import { cn } from "@/lib/utils";

const STATUS_POLL_MS = 15_000;
const LOW = 0.15;

const THERMAL: Record<string, { label: string; tone: string }> = {
  nominal: { label: "Normal", tone: "" },
  fair: { label: "Warm", tone: "" },
  serious: { label: "Hot", tone: "text-[#c93400] dark:text-[#ff9f0a]" },
  critical: { label: "Too hot", tone: "text-[#d70015] dark:text-[#ff453a]" },
};

function batteryLow(d: PhoneStatus): boolean {
  return d.battery_level !== null && d.battery_level <= LOW && d.battery_state === "unplugged";
}

function Battery({ d }: { d: PhoneStatus }) {
  const level = d.battery_level;
  const charging = d.battery_state === "charging" || d.battery_state === "full";
  const low = batteryLow(d);
  const Icon = charging
    ? BatteryChargingIcon
    : level === null
      ? BatteryIcon
      : level <= LOW
        ? BatteryLowIcon
        : level <= 0.6
          ? BatteryMediumIcon
          : BatteryFullIcon;
  const pct = level === null ? null : Math.round(level * 100);
  return (
    <div className="flex items-center gap-4">
      <Icon
        className={cn(
          "size-9 shrink-0",
          low ? "text-[#ff3b30]" : charging ? "text-[#34c759]" : "text-foreground",
        )}
        aria-hidden="true"
      />
      <div className="min-w-0 flex-1">
        <p className="flex items-baseline gap-2">
          <span
            className={cn(
              "text-[2rem] leading-none font-semibold tracking-[-0.02em] tabular-nums",
              low && "text-[#d70015] dark:text-[#ff453a]",
            )}
          >
            {pct === null ? "—" : `${pct} %`}
          </span>
          <span className="text-[0.9375rem] text-muted-foreground">
            {d.battery_state === "charging"
              ? "Charging"
              : d.battery_state === "full"
                ? "Charged"
                : low
                  ? "Low battery"
                  : "Battery"}
          </span>
        </p>
        {pct !== null && (
          <div
            className="mt-2.5 h-1.5 overflow-hidden rounded-full bg-black/[0.07] dark:bg-white/[0.12]"
            aria-hidden="true"
          >
            <div
              className={cn(
                "h-full rounded-full transition-[width] duration-500",
                low ? "bg-[#ff3b30]" : charging ? "bg-[#34c759]" : "bg-foreground/70",
              )}
              style={{ width: `${Math.max(3, pct)}%` }}
            />
          </div>
        )}
      </div>
    </div>
  );
}

function Row({ icon, label, value }: { icon: ReactNode; label: string; value: ReactNode }) {
  return (
    <div className="flex items-center justify-between gap-4 px-4 py-3 text-[0.9375rem]">
      <span className="flex items-center gap-2.5 text-muted-foreground">
        <span aria-hidden="true">{icon}</span>
        {label}
      </span>
      <span className="text-end font-medium">{value}</span>
    </div>
  );
}

function connection(d: PhoneStatus): { label: string; icon: ReactNode } {
  if (!d.online) return { label: "Offline", icon: <WifiOffIcon className="size-4" /> };
  switch (d.network) {
    case "wifi":
      return { label: "Wi‑Fi", icon: <WifiIcon className="size-4" /> };
    case "cellular":
      return { label: "Cellular", icon: <SignalIcon className="size-4" /> };
    case "wired":
      return { label: "Wired", icon: <WifiIcon className="size-4" /> };
    case "none":
      return { label: "No connection", icon: <WifiOffIcon className="size-4" /> };
    default:
      return { label: "Connected", icon: <WifiIcon className="size-4" /> };
  }
}

function Device({ d, now }: { d: PhoneStatus; now: number }) {
  const conn = connection(d);
  const thermal = d.thermal ? THERMAL[d.thermal] : null;
  const seen = when(d.reported_at, now);
  return (
    <div className="space-y-5">
      <div className="flex items-center gap-2.5 text-[0.9375rem]">
        <span
          className={cn("size-2.5 rounded-full", d.online ? "bg-[#34c759]" : "bg-[#8e8e93]")}
          aria-hidden="true"
        />
        <span className="font-medium">{d.online ? "Reporting" : "Not reporting"}</span>
        <span className="text-muted-foreground">
          · {d.online ? "updated" : "last seen"} {seen || "…"}
        </span>
      </div>
      <Battery d={d} />
      <Group>
        <Row
          icon={d.camera_on ? <CameraIcon className="size-4" /> : <CameraOffIcon className="size-4" />}
          label="Camera"
          value={d.camera_on ? (d.streaming ? "On · live video" : "On") : "Off"}
        />
        <Row icon={conn.icon} label="Connection" value={conn.label} />
        <Row
          icon={<ThermometerIcon className="size-4" />}
          label="Temperature"
          value={<span className={thermal?.tone}>{thermal?.label ?? "Unknown"}</span>}
        />
        {d.app_version && (
          <Row
            icon={<SmartphoneIcon className="size-4" />}
            label="Sighter"
            value={<span className="font-normal text-muted-foreground">{d.app_version}</span>}
          />
        )}
      </Group>
    </div>
  );
}

/** The person's iPhone right now: battery, last report, camera, connection, temperature. */
export function PhoneStatusCard({ personId, name }: { personId: string; name: string }) {
  const fetcher = useCallback(() => panel.status(personId), [personId]);
  const status = usePolled(fetcher, STATUS_POLL_MS);
  const now = useNow();
  const devices = status.data?.devices ?? null;
  const id = `phone-${personId}`;

  return (
    <PanelCard
      icon={<SmartphoneIcon className="size-5" />}
      title={`${possessive(name)} iPhone`}
      labelledBy={id}
    >
      {devices === null ? (
        status.error ? (
          <Quiet role="alert">{status.error}</Quiet>
        ) : (
          <div className="h-32 animate-pulse rounded-2xl bg-black/[0.04] dark:bg-white/[0.06]" />
        )
      ) : devices.length === 0 ? (
        <Quiet>
          No report yet. While Sighter is open, {possessive(name)} iPhone sends its battery, camera and
          connection every minute.
        </Quiet>
      ) : (
        <div className="space-y-8">
          {devices.map((d) => (
            <div key={d.device_id}>
              {devices.length > 1 && <p className="mb-3 font-medium">{d.device_name ?? "iPhone"}</p>}
              <Device d={d} now={now} />
            </div>
          ))}
        </div>
      )}
    </PanelCard>
  );
}
