"use client";

import { Trash2Icon } from "lucide-react";
import Link from "next/link";
import { useState } from "react";
import { toast } from "sonner";
import { AdminHeader, LoadError, PageBody, Panel, Pill } from "@/components/admin/bits";
import { FeatureGrid } from "@/components/admin/feature-grid";
import { Button } from "@/components/ui/button";
import { Skeleton } from "@/components/ui/skeleton";
import { admin, type AdminFeatures, useAdmin, userTitle } from "@/lib/admin";
import { dateTime } from "@/lib/format";

function stateWord(value: unknown): string {
  if (value === "off") return "forced off";
  if (value === "allowed") return "allowed";
  return "default";
}

export function FeaturesView() {
  const { data, error, reload, setData } = useAdmin<AdminFeatures>("/api/admin/features");
  const [removing, setRemoving] = useState<string | null>(null);
  const label = (key: string) => data?.features.find((f) => f.key === key)?.label ?? key;

  async function clear(key: string, userId: string) {
    setRemoving(`${key}:${userId}`);
    try {
      setData(await admin.setFeature(key, userId, "default"));
      toast.success(`${label(key)}: back to the setting for everyone.`);
    } catch (err) {
      toast.error(err instanceof Error ? err.message : "Could not remove the override.");
    } finally {
      setRemoving(null);
    }
  }

  return (
    <>
      <AdminHeader
        title="Feature switches"
        description="Turn a phone feature off remotely, for everyone or for one account. Phones check every 60 seconds."
        onRefresh={reload}
      />
      <PageBody>
        <LoadError error={error} onRetry={reload} />
        <Panel
          title="For everyone"
          description={
            <>
              <strong className="font-medium text-foreground">Default</strong>: no switch, the phone decides.{" "}
              <strong className="font-medium text-foreground">Forced off</strong>: off on every phone,
              whatever its own setting. <strong className="font-medium text-foreground">Allowed</strong>: the
              phone&apos;s own Settings switch decides. An account&apos;s own switch wins over this one.
            </>
          }
          testId="features-everyone"
        >
          {data ? (
            <FeatureGrid
              features={data.features}
              everyone={data.everyone}
              userId={null}
              onChanged={setData}
            />
          ) : (
            !error && <Skeleton className="h-72 w-full" />
          )}
        </Panel>

        <Panel
          title="Per-account overrides"
          description="Set them on a person's page (Users). Removing one makes the account follow everyone again."
          testId="features-accounts"
        >
          {data && data.accounts.length === 0 ? (
            <p className="text-sm text-muted-foreground">No account has its own switch.</p>
          ) : (
            <ul className="divide-y divide-border/70">
              {data?.accounts.map((r) => (
                <li
                  key={`${r.key}-${r.user_id}`}
                  className="flex flex-wrap items-center justify-between gap-3 py-2.5"
                >
                  <span className="min-w-0">
                    <span className="font-medium">{label(r.key)}</span>{" "}
                    <Pill tone={r.enabled ? "ok" : "bad"}>{r.enabled ? "allowed" : "forced off"}</Pill>
                    <span className="block text-sm text-muted-foreground">
                      for{" "}
                      <Link href={`/admin/users/${r.user_id}`} className="text-primary hover:underline">
                        {userTitle({ id: r.user_id ?? "", email: r.email ?? null, name: r.name ?? null })}
                      </Link>{" "}
                      · {r.updated_by} · {dateTime(r.updated_at)}
                    </span>
                  </span>
                  <Button
                    size="sm"
                    variant="outline"
                    disabled={removing === `${r.key}:${r.user_id}`}
                    onClick={() => r.user_id && void clear(r.key, r.user_id)}
                  >
                    <Trash2Icon /> Remove override
                    <span className="sr-only">
                      {" "}
                      {label(r.key)} for {r.email ?? r.user_id}
                    </span>
                  </Button>
                </li>
              ))}
            </ul>
          )}
        </Panel>

        <Panel
          title="Recent changes"
          description="Who changed which switch, newest first."
          testId="features-history"
        >
          {data && data.history.length === 0 ? (
            <p className="text-sm text-muted-foreground">No switch has been changed yet.</p>
          ) : (
            <ol className="divide-y divide-border/70">
              {data?.history.map((h) => (
                <li key={h.id} className="flex flex-wrap items-baseline justify-between gap-3 py-2 text-sm">
                  <span>
                    <span className="font-medium">{label(String(h.details.key ?? ""))}</span>:{" "}
                    {stateWord(h.details.from)} →{" "}
                    <strong className="font-semibold">{stateWord(h.details.to)}</strong>{" "}
                    <span className="text-muted-foreground">
                      for {h.details.scope === "account" ? (h.target_email ?? "an account") : "everyone"}
                    </span>
                  </span>
                  <span className="tabular text-xs text-muted-foreground">
                    {h.actor} · {dateTime(h.at)}
                  </span>
                </li>
              ))}
            </ol>
          )}
        </Panel>
      </PageBody>
    </>
  );
}
