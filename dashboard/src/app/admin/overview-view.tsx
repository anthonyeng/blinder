"use client";

import Link from "next/link";
import { AdminHeader, DayBars, Dot, LoadError, PageBody, Panel, Tile } from "@/components/admin/bits";
import { PLAN_LABEL, cents, type AdminOverview, type PlanState, useAdmin, userTitle } from "@/lib/admin";
import { ago, ms } from "@/lib/format";
import { useNow } from "@/lib/use-now";

const PLAN_ORDER: PlanState[] = ["trialing", "active", "canceled", "ended", "past_due", "none"];

export function OverviewView() {
  const { data, error, reload } = useAdmin<AdminOverview>("/api/admin/overview", 30_000);
  const now = useNow();
  const phones = data?.phones_live;

  return (
    <>
      <AdminHeader
        title="Overview"
        description="Families, the people they look after, their demo plans and how Sighter is being used."
        onRefresh={reload}
      />
      <PageBody>
        <LoadError error={error} onRetry={reload} />
        <section aria-label="Key numbers" className="grid grid-cols-2 gap-3 sm:grid-cols-3 lg:grid-cols-6">
          <Tile label="Families" value={data?.families ?? "—"} testId="tile-families" />
          <Tile label="People" value={data?.people ?? "—"} hint="blind users" testId="tile-people" />
          <Tile label="Trials" value={data?.plans.trialing ?? "—"} testId="tile-trials" />
          <Tile label="Active plans" value={data?.plans.active ?? "—"} testId="tile-active" />
          <Tile
            label="Phones live now"
            value={phones?.count ?? "—"}
            hint={phones ? `${phones.streaming} streaming video` : undefined}
            tone={phones && phones.count > 0 ? "ok" : undefined}
            testId="tile-phones"
          />
          <Tile
            label="Median answer"
            value={data ? ms(data.median_answer_ms) : "—"}
            hint={data ? `${data.answers_last_7_days} answers, last 7 days` : undefined}
            testId="tile-median"
          />
        </section>

        <div className="grid gap-4 lg:grid-cols-[minmax(0,1fr)_minmax(0,1.4fr)]">
          <Panel
            title="Plans"
            description="Every person's plan today. A trial or paid month that ran out counts as ended."
            testId="plans-panel"
          >
            <dl className="grid grid-cols-2 gap-x-6 gap-y-2 sm:grid-cols-3">
              {PLAN_ORDER.map((p) => (
                <div
                  key={p}
                  className="flex items-baseline justify-between gap-2 border-b border-border/60 pb-1.5"
                >
                  <dt className="text-sm text-muted-foreground">{PLAN_LABEL[p]}</dt>
                  <dd className="tabular font-semibold">{data?.plans[p] ?? "—"}</dd>
                </div>
              ))}
            </dl>
            <div className="rounded-xl bg-raised px-4 py-3" data-testid="demo-revenue">
              <p className="text-sm text-muted-foreground">Monthly revenue if these plans were real</p>
              <p className="tabular mt-0.5 text-[1.6rem] leading-tight font-semibold tracking-[-0.02em]">
                {data ? cents(data.demo_revenue.mrr_cents, data.demo_revenue.currency) : "—"}
                <span className="ms-2 text-sm font-medium tracking-normal text-muted-foreground">
                  / month
                </span>
              </p>
              <p className="mt-1 text-xs font-medium text-warn">
                Demo, never charged. Active and trialing plans at their monthly price.
              </p>
            </div>
          </Panel>

          <Panel title="Sign-ups per day" description="New accounts, last 14 days (UTC).">
            {data && (
              <DayBars
                data={data.signups_per_day}
                series={[
                  { key: "families", label: "Families", color: "bg-chart-1" },
                  { key: "people", label: "People", color: "bg-chart-5" },
                ]}
                caption="Sign-ups per day"
              />
            )}
          </Panel>
        </div>

        <div className="grid gap-4 lg:grid-cols-2">
          <Panel title="Questions per day" description="Asked on the phones, last 14 days.">
            {data && (
              <DayBars
                data={data.questions_per_day}
                series={[{ key: "count", label: "Questions", color: "bg-chart-1" }]}
                caption="Questions per day"
              />
            )}
          </Panel>
          <Panel title="Danger alerts per day" description="SOS, falls, vehicles, not moving.">
            {data && (
              <DayBars
                data={data.danger_alerts_per_day}
                series={[{ key: "count", label: "Danger alerts", color: "bg-destructive" }]}
                caption="Danger alerts per day"
              />
            )}
          </Panel>
        </div>

        <Panel
          title="Phones live now"
          description="Signed-in phones that reached the server in the last 2 minutes."
          testId="phones-live"
        >
          {phones && phones.phones.length === 0 ? (
            <p className="text-sm text-muted-foreground">No phone is online right now.</p>
          ) : (
            <ul className="divide-y divide-border/70">
              {(phones?.phones ?? []).map((p) => (
                <li key={p.device_id} className="flex flex-wrap items-center justify-between gap-3 py-2.5">
                  <span className="flex min-w-0 items-center gap-2.5">
                    <Dot tone={p.streaming ? "ok" : "off"} />
                    <span className="min-w-0">
                      <Link href={`/admin/users/${p.user_id}`} className="font-medium hover:underline">
                        {userTitle({ id: p.user_id, email: p.email, name: p.name })}
                      </Link>
                      <span className="block text-xs text-muted-foreground">
                        {p.device_name}
                        {p.streaming ? " · streaming" : ""}
                        {p.battery_level != null ? ` · battery ${Math.round(p.battery_level * 100)}%` : ""}
                      </span>
                    </span>
                  </span>
                  <span className="tabular text-xs text-muted-foreground">
                    {now ? ago(p.last_seen_at, now) : "—"}
                  </span>
                </li>
              ))}
            </ul>
          )}
        </Panel>
      </PageBody>
    </>
  );
}
