"use client";

import {
  AdminHeader,
  DayBars,
  Dot,
  LoadError,
  Meter,
  PageBody,
  Panel,
  Pill,
  Tile,
} from "@/components/admin/bits";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table";
import {
  PROVIDER_LABEL,
  PURPOSE_LABEL,
  bytes,
  dollars,
  type AdminHealth,
  type AdminUsage,
  useAdmin,
} from "@/lib/admin";
import { ago, ms } from "@/lib/format";
import { useNow } from "@/lib/use-now";

const SERVICE_LABEL: Record<string, string> = {
  ingest: "Ingest (live video → frames)",
  cleanup: "Cleanup (retention)",
  verify: "Claude live verifier",
  "worker-ocr": "Text reading (OCR)",
  "worker-objects": "Object detection",
  "worker-embed": "Search vectors (SigLIP 2)",
  hls: "Replay (LL-HLS)",
};

function purposeLabel(provider: string, purpose: string) {
  return `${PROVIDER_LABEL[provider] ?? provider} · ${PURPOSE_LABEL[purpose] ?? purpose}`;
}

export function CostsView() {
  const usage = useAdmin<AdminUsage>("/api/admin/usage", 60_000);
  const health = useAdmin<AdminHealth>("/api/admin/health", 15_000);
  const now = useNow();
  const u = usage.data;
  const h = health.data;
  const el = u?.elevenlabs;
  const elTone = el ? (el.over ? "bad" : el.warning ? "warn" : "ok") : "ok";

  return (
    <>
      <AdminHeader
        title="AI cost & health"
        description="What the paid AI calls cost (counted by our server, call by call) and whether every service is running."
        onRefresh={() => {
          usage.reload();
          health.reload();
        }}
      />
      <PageBody>
        <LoadError error={usage.error} onRetry={usage.reload} />
        <section aria-label="Spend" className="grid grid-cols-2 gap-3 sm:grid-cols-4">
          <Tile label="Today" value={u ? dollars(u.totals.today_usd) : "—"} testId="spend-today" />
          <Tile label="Last 7 days" value={u ? dollars(u.totals.week_usd) : "—"} testId="spend-week" />
          <Tile label="This month" value={u ? dollars(u.totals.month_usd) : "—"} testId="spend-month" />
          <Tile
            label="Claude per answer"
            value={u ? dollars(u.per_question.claude_usd_per_answer) : "—"}
            hint={
              u
                ? `${u.per_question.answers_week} answers · all AI ${dollars(u.per_question.all_usd_per_question)} per question (7 days)`
                : undefined
            }
            testId="cost-per-answer"
          />
        </section>

        <div className="grid gap-4 lg:grid-cols-[minmax(0,1.3fr)_minmax(0,1fr)]">
          <Panel title="Spend per day" description="Last 14 days, by provider (UTC days).">
            {u && (
              <DayBars
                data={u.daily}
                series={[
                  { key: "anthropic", label: "Claude", color: "bg-chart-1" },
                  { key: "elevenlabs", label: "ElevenLabs", color: "bg-chart-5" },
                  { key: "gemini", label: "Gemini", color: "bg-chart-3" },
                ]}
                format={(v) => dollars(v)}
                caption="Spend per day in US dollars"
              />
            )}
          </Panel>

          <Panel
            title="ElevenLabs characters"
            description="Free plan: 10,000 characters a month. Counted by our server (the key cannot read the account's usage)."
            testId="elevenlabs-panel"
            aside={
              el && (
                <Pill tone={elTone}>
                  {el.over ? "Allowance used up" : el.warning ? "Over 80 %" : "Within the allowance"}
                </Pill>
              )
            }
          >
            {el && (
              <>
                <p className="tabular text-[1.6rem] leading-tight font-semibold tracking-[-0.02em]">
                  {el.characters_month.toLocaleString("en-US")}
                  <span className="ms-1.5 text-sm font-medium tracking-normal text-muted-foreground">
                    of {el.monthly_limit.toLocaleString("en-US")} this month ({Math.round(el.share * 100)} %)
                  </span>
                </p>
                <Meter
                  value={el.characters_month}
                  max={el.monthly_limit}
                  label="ElevenLabs characters used this month"
                  tone={elTone}
                />
                {el.warning && (
                  <p role="alert" className="text-sm font-medium text-warn">
                    {el.over
                      ? "The free allowance is used up: ElevenLabs refuses new speech until next month."
                      : "Over 80 % of the free allowance is used. ElevenLabs refuses new speech once it runs out."}
                  </p>
                )}
              </>
            )}
          </Panel>
        </div>

        <Panel title="By provider and purpose" description="Failed calls are logged too (no cost for most).">
          <div className="overflow-x-auto">
            <Table className="min-w-[40rem]">
              <TableHeader>
                <TableRow className="hover:bg-transparent">
                  <TableHead>What</TableHead>
                  <TableHead className="text-end">Today</TableHead>
                  <TableHead className="text-end">7 days</TableHead>
                  <TableHead className="text-end">Month</TableHead>
                  <TableHead className="text-end">Calls (7 d)</TableHead>
                  <TableHead className="text-end">Failed (7 d)</TableHead>
                </TableRow>
              </TableHeader>
              <TableBody>
                {u?.by_purpose.map((r) => (
                  <TableRow key={`${r.provider}-${r.purpose}`} data-testid="usage-row">
                    <TableCell className="font-medium">{purposeLabel(r.provider, r.purpose)}</TableCell>
                    <TableCell className="tabular text-end">{dollars(r.today_usd)}</TableCell>
                    <TableCell className="tabular text-end">{dollars(r.week_usd)}</TableCell>
                    <TableCell className="tabular text-end">{dollars(r.month_usd)}</TableCell>
                    <TableCell className="tabular text-end">{r.calls_week}</TableCell>
                    <TableCell className="tabular text-end">{r.failed_week || "—"}</TableCell>
                  </TableRow>
                ))}
                {u && u.by_purpose.length === 0 && (
                  <TableRow className="hover:bg-transparent">
                    <TableCell colSpan={6} className="py-6 text-center text-muted-foreground">
                      No AI call logged yet.
                    </TableCell>
                  </TableRow>
                )}
                {u &&
                  u.by_provider.map((p) => (
                    <TableRow key={`total-${p.provider}`} className="bg-raised/50 hover:bg-raised/50">
                      <TableCell className="font-semibold">
                        {PROVIDER_LABEL[p.provider] ?? p.provider} total
                      </TableCell>
                      <TableCell className="tabular text-end font-semibold">{dollars(p.today_usd)}</TableCell>
                      <TableCell className="tabular text-end font-semibold">{dollars(p.week_usd)}</TableCell>
                      <TableCell className="tabular text-end font-semibold">{dollars(p.month_usd)}</TableCell>
                      <TableCell colSpan={2} />
                    </TableRow>
                  ))}
              </TableBody>
            </Table>
          </div>
          {u && (
            <p className="text-xs text-muted-foreground">
              Claude this month: {u.claude_tokens_month.input.toLocaleString("en-US")} input tokens (cache
              reads and writes included), {u.claude_tokens_month.output.toLocaleString("en-US")} output
              tokens. Prices per million tokens:{" "}
              {Object.entries(u.prices)
                .filter(([m]) => m.startsWith("claude"))
                .map(([m, p]) => `${m} $${p.input} / $${p.output}`)
                .join(" · ")}
              .
            </p>
          )}
        </Panel>

        <Panel title="Latency" description="How long each kind of call took, last 7 days (successful calls).">
          <div className="overflow-x-auto">
            <Table className="min-w-[32rem]">
              <TableHeader>
                <TableRow className="hover:bg-transparent">
                  <TableHead>What</TableHead>
                  <TableHead className="text-end">Median (p50)</TableHead>
                  <TableHead className="text-end">p90</TableHead>
                  <TableHead className="text-end">Calls</TableHead>
                </TableRow>
              </TableHeader>
              <TableBody>
                {u?.latency.map((r) => (
                  <TableRow key={`${r.provider}-${r.purpose}`}>
                    <TableCell className="font-medium">{purposeLabel(r.provider, r.purpose)}</TableCell>
                    <TableCell className="tabular text-end">{ms(r.p50_ms)}</TableCell>
                    <TableCell className="tabular text-end">{ms(r.p90_ms)}</TableCell>
                    <TableCell className="tabular text-end">{r.calls}</TableCell>
                  </TableRow>
                ))}
                {u && u.latency.length === 0 && (
                  <TableRow className="hover:bg-transparent">
                    <TableCell colSpan={4} className="py-6 text-center text-muted-foreground">
                      No timed call yet.
                    </TableCell>
                  </TableRow>
                )}
              </TableBody>
            </Table>
          </div>
        </Panel>

        <h2 className="mt-2 px-1 text-[1.375rem] font-bold tracking-[-0.02em]">System health</h2>
        <LoadError error={health.error} onRetry={health.reload} />
        <section aria-label="Server" className="grid grid-cols-2 gap-3 sm:grid-cols-4">
          <Tile
            label="API (/readyz)"
            value={h ? (h.api.status === "ok" ? "Ready" : "Degraded") : "—"}
            tone={h ? (h.api.status === "ok" ? "ok" : "bad") : undefined}
            hint={
              h
                ? Object.entries(h.api.checks)
                    .map(([k, v]) => `${k} ${v ? "ok" : "down"}`)
                    .join(" · ")
                : undefined
            }
            testId="api-ready"
          />
          <Tile
            label="Disk free"
            value={h?.disk ? bytes(h.disk.free_bytes) : "—"}
            tone={h?.disk?.free_share != null && h.disk.free_share < 0.1 ? "warn" : undefined}
            hint={h?.disk ? `of ${bytes(h.disk.total_bytes)}` : undefined}
          />
          <Tile
            label="Load (1 / 5 / 15 min)"
            value={h?.load ? h.load.map((x) => x.toFixed(2)).join(" / ") : "—"}
            hint={h?.cpus ? `${h.cpus} CPU cores` : undefined}
          />
          <Tile
            label="Database"
            value={h ? bytes(h.db_size_bytes) : "—"}
            hint={h ? `${h.frames_stored} frame${h.frames_stored === 1 ? "" : "s"} stored now` : undefined}
            testId="db-size"
          />
        </section>
        <Panel
          title="Services"
          description="Each process writes a heartbeat; one older than 90 seconds counts as down."
          testId="services-panel"
        >
          {h && h.services.length === 0 && <p className="text-sm text-muted-foreground">No heartbeat yet.</p>}
          <ul className="divide-y divide-border/70">
            {h?.services.map((s) => (
              <li
                key={s.name}
                className="flex items-center justify-between gap-3 py-2.5"
                data-testid="service-row"
              >
                <span className="flex items-center gap-2.5">
                  <Dot tone={s.up ? "ok" : "bad"} />
                  <span>
                    <span className="font-medium">{SERVICE_LABEL[s.name] ?? s.name}</span>
                    <span className="block font-mono text-[0.7rem] text-muted-foreground">{s.name}</span>
                  </span>
                </span>
                <span className="flex items-center gap-3">
                  <span className="tabular text-xs text-muted-foreground">
                    {now ? ago(s.last_seen_at, now) : "—"}
                  </span>
                  <Pill tone={s.up ? "ok" : "bad"}>{s.up ? "Up" : "Down"}</Pill>
                </span>
              </li>
            ))}
          </ul>
          {h && (
            <p className="text-xs text-muted-foreground">
              Search model {h.embedder ? "loaded" : "still loading"} · frames are kept{" "}
              {Math.round(h.retention_seconds / 60)} minutes · oldest stored frame{" "}
              {now && h.oldest_frame_at ? ago(h.oldest_frame_at, now) : "—"}.
            </p>
          )}
        </Panel>
      </PageBody>
    </>
  );
}
