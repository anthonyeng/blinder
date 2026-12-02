"use client";

import { LoaderCircleIcon } from "lucide-react";
import { useState } from "react";
import { toast } from "sonner";
import { Pill } from "@/components/admin/bits";
import { Segmented } from "@/components/ui/segmented";
import {
  admin,
  type AdminFeatures,
  type FeatureDef,
  type FeatureFlagRow,
  type FeatureState,
} from "@/lib/admin";
import { dateTime } from "@/lib/format";

const OPTIONS: { value: FeatureState; label: string }[] = [
  { value: "default", label: "Default" },
  { value: "off", label: "Forced off" },
  { value: "allowed", label: "Allowed" },
];

function stateOf(row: FeatureFlagRow | undefined): FeatureState {
  if (!row) return "default";
  return row.enabled ? "allowed" : "off";
}

/** What the phone ends up doing for one key, given the everyone-row and the account's row. */
function effective(everyone: FeatureState, account: FeatureState | null): string {
  const s = account && account !== "default" ? account : everyone;
  return s === "off" ? "Off on the phone" : "The phone's own switch decides";
}

/**
 * The 12 remote switches in groups. `userId` null = the switches for everyone; otherwise one
 * account's overrides (the everyone setting is shown next to each).
 */
export function FeatureGrid({
  features,
  everyone,
  accountRows,
  userId,
  onChanged,
}: {
  features: FeatureDef[];
  everyone: Record<string, FeatureFlagRow>;
  /** This account's rows (only when `userId` is set). */
  accountRows?: FeatureFlagRow[];
  userId: string | null;
  onChanged: (next: AdminFeatures) => void;
}) {
  const [busy, setBusy] = useState<string | null>(null);
  const groups = [...new Set(features.map((f) => f.group))];
  const own = new Map((accountRows ?? []).map((r) => [r.key, r]));

  async function set(key: string, state: FeatureState) {
    setBusy(key);
    try {
      onChanged(await admin.setFeature(key, userId, state));
      const label = features.find((f) => f.key === key)?.label ?? key;
      toast.success(
        `${label}: ${OPTIONS.find((o) => o.value === state)?.label.toLowerCase()} ${userId ? "for this account" : "for everyone"}.`,
      );
    } catch (err) {
      toast.error(err instanceof Error ? err.message : "Could not change the switch.");
    } finally {
      setBusy(null);
    }
  }

  return (
    <div className="grid gap-5 md:grid-cols-2">
      {groups.map((group) => (
        <fieldset key={group} className="min-w-0">
          <legend className="mb-1.5 text-xs font-semibold tracking-[0.06em] text-muted-foreground uppercase">
            {group}
          </legend>
          <ul className="divide-y divide-border/70 rounded-xl bg-raised/60 px-3">
            {features
              .filter((f) => f.group === group)
              .map((f) => {
                const global = stateOf(everyone[f.key]);
                const mine = userId ? stateOf(own.get(f.key)) : null;
                const value = userId ? (mine ?? "default") : global;
                const row = userId ? own.get(f.key) : everyone[f.key];
                return (
                  <li
                    key={f.key}
                    className="flex flex-wrap items-center justify-between gap-x-4 gap-y-2 py-2.5"
                    data-testid={`feature-${f.key}`}
                    data-state={value}
                  >
                    <div className="min-w-0">
                      <p className="flex items-center gap-2 text-[0.9375rem] font-medium">
                        {f.label}
                        {busy === f.key && (
                          <LoaderCircleIcon
                            className="size-3.5 animate-spin text-muted-foreground"
                            aria-hidden="true"
                          />
                        )}
                      </p>
                      <p className="text-xs text-muted-foreground">
                        <code className="font-mono">feature.{f.key}</code>
                        {userId && global !== "default" && (
                          <>
                            {" · everyone: "}
                            <Pill tone={global === "off" ? "bad" : "ok"}>
                              {global === "off" ? "forced off" : "allowed"}
                            </Pill>
                          </>
                        )}
                        {" · "}
                        {effective(global, mine)}
                      </p>
                      {row && (
                        <p className="text-[0.7rem] text-muted-foreground">
                          Set by {row.updated_by} {dateTime(row.updated_at)}
                          {row.note ? ` — ${row.note}` : ""}
                        </p>
                      )}
                    </div>
                    <Segmented
                      name={`feature-${userId ?? "everyone"}-${f.key}`}
                      legend={`${f.label} ${userId ? "for this account" : "for everyone"}`}
                      value={value}
                      options={OPTIONS}
                      onChange={(next) => void set(f.key, next)}
                      inputLabel={(o) => `${f.label}: ${o.label}`}
                    />
                  </li>
                );
              })}
          </ul>
        </fieldset>
      ))}
    </div>
  );
}
