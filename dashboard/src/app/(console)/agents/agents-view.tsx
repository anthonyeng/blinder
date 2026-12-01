"use client";

import {
  CheckCircle2Icon,
  CircleDashedIcon,
  CircleIcon,
  LoaderIcon,
  PauseCircleIcon,
  XCircleIcon,
} from "lucide-react";
import { useEffect, useState } from "react";
import { PageHeader } from "@/components/shell/console-shell";
import { Badge } from "@/components/ui/badge";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "@/components/ui/card";
import { cn } from "@/lib/utils";

/**
 * "Agent work": what the Claude agents building Blinder are doing tonight. Claude writes
 * public/agent-work.json as the agents report; this page reads it every 3 s. It is a build log
 * for the team, not part of the product, and the file is not committed.
 */

type Status = "running" | "done" | "blocked" | "waiting" | "stopped";
type StepState = "done" | "active" | "todo" | "failed";

interface Step {
  label: string;
  state: StepState;
}

interface Agent {
  id: string;
  name: string;
  status: Status;
  summary: string;
  steps?: Step[];
  result?: string;
  updatedAt: string;
}

interface FeedEntry {
  at: string;
  text: string;
  agent?: string;
}

interface AgentWork {
  updatedAt: string;
  focus?: { title: string; text: string };
  agents: Agent[];
  feed: FeedEntry[];
}

const STATUS: Record<Status, { label: string; className: string }> = {
  running: { label: "Working", className: "bg-blue-500/12 text-blue-600 dark:text-blue-400" },
  done: { label: "Done", className: "bg-green-500/12 text-green-700 dark:text-green-400" },
  blocked: { label: "Needs you", className: "bg-orange-500/15 text-orange-700 dark:text-orange-400" },
  waiting: { label: "Waiting", className: "bg-muted text-muted-foreground" },
  stopped: { label: "Stopped", className: "bg-muted text-muted-foreground" },
};

function ago(iso: string, now: number): string {
  const seconds = Math.max(0, Math.round((now - Date.parse(iso)) / 1000));
  if (seconds < 60) return `${seconds}s ago`;
  const minutes = Math.round(seconds / 60);
  return minutes < 60 ? `${minutes} min ago` : `${Math.round(minutes / 60)} h ago`;
}

function clock(iso: string): string {
  return new Date(iso).toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" });
}

function StepIcon({ state }: { state: StepState }) {
  const common = "size-4 shrink-0";
  switch (state) {
    case "done":
      return (
        <CheckCircle2Icon className={cn(common, "text-green-600 dark:text-green-400")} aria-label="done" />
      );
    case "active":
      return (
        <LoaderIcon
          className={cn(common, "animate-spin text-blue-600 dark:text-blue-400")}
          aria-label="in progress"
        />
      );
    case "failed":
      return <XCircleIcon className={cn(common, "text-red-600 dark:text-red-400")} aria-label="failed" />;
    default:
      return <CircleIcon className={cn(common, "text-muted-foreground/50")} aria-label="to do" />;
  }
}

function AgentCard({ agent, now, featured }: { agent: Agent; now: number; featured: boolean }) {
  const status = STATUS[agent.status] ?? STATUS.waiting;
  return (
    <Card className={cn(featured && "ring-2 ring-primary/40")}>
      <CardHeader>
        <div className="flex items-start justify-between gap-3">
          <div className="min-w-0">
            <CardTitle className="text-lg">{agent.name}</CardTitle>
            <CardDescription className="mt-1">{agent.summary}</CardDescription>
          </div>
          <Badge className={cn("h-6 px-2.5 text-[13px]", status.className)}>
            {agent.status === "running" && <LoaderIcon className="animate-spin" />}
            {agent.status === "stopped" && <PauseCircleIcon />}
            {agent.status === "waiting" && <CircleDashedIcon />}
            {status.label}
          </Badge>
        </div>
      </CardHeader>
      <CardContent className="space-y-4">
        {agent.steps && agent.steps.length > 0 && (
          <ol className="space-y-2">
            {agent.steps.map((step) => (
              <li key={step.label} className="flex items-center gap-2.5 text-[15px]">
                <StepIcon state={step.state} />
                <span
                  className={cn(
                    step.state === "todo" && "text-muted-foreground",
                    step.state === "active" && "font-medium",
                  )}
                >
                  {step.label}
                </span>
              </li>
            ))}
          </ol>
        )}
        {agent.result && (
          <p className="rounded-xl bg-muted/60 px-3.5 py-2.5 text-[15px] leading-relaxed whitespace-pre-line">
            {agent.result}
          </p>
        )}
        <p className="text-xs text-muted-foreground">Updated {ago(agent.updatedAt, now)}</p>
      </CardContent>
    </Card>
  );
}

export function AgentsView() {
  const [work, setWork] = useState<AgentWork | null>(null);
  const [error, setError] = useState(false);
  // 0 until the first load() sets it: reading the clock while rendering breaks the prerender.
  const [now, setNow] = useState(0);

  useEffect(() => {
    let stopped = false;
    async function load() {
      try {
        const response = await fetch(`/agent-work.json?t=${Date.now()}`, { cache: "no-store" });
        if (!response.ok) throw new Error(String(response.status));
        const data = (await response.json()) as AgentWork;
        if (!stopped) {
          setWork(data);
          setError(false);
        }
      } catch {
        if (!stopped) setError(true);
      }
      if (!stopped) setNow(Date.now());
    }
    load();
    const timer = setInterval(load, 3000);
    return () => {
      stopped = true;
      clearInterval(timer);
    };
  }, []);

  const focusId = work?.agents.find((agent) => agent.id === "streaming")?.id;

  return (
    <div className="space-y-6">
      <PageHeader
        title="Agent work"
        description="What the Claude agents building Blinder are doing right now. Refreshes every 3 seconds."
      />

      {error && !work && <p className="text-muted-foreground">No agent updates yet.</p>}

      {work?.focus && (
        <div className="rounded-2xl bg-primary/8 px-5 py-4">
          <p className="text-[15px] font-semibold">{work.focus.title}</p>
          <p className="mt-1 text-[15px] text-muted-foreground">{work.focus.text}</p>
        </div>
      )}

      {work && (
        <div className="grid items-start gap-6 lg:grid-cols-[minmax(0,1fr)_minmax(280px,360px)]">
          <div className="grid gap-4 md:grid-cols-2">
            {[...work.agents]
              .sort((a, b) => Number(b.id === focusId) - Number(a.id === focusId))
              .map((agent) => (
                <div key={agent.id} className={cn(agent.id === focusId && "md:col-span-2")}>
                  <AgentCard agent={agent} now={now} featured={agent.id === focusId} />
                </div>
              ))}
          </div>
          <Card className="h-fit">
            <CardHeader>
              <CardTitle className="text-lg">Live feed</CardTitle>
              <CardDescription>Last update {ago(work.updatedAt, now)}</CardDescription>
            </CardHeader>
            <CardContent>
              <ol className="space-y-3">
                {work.feed.slice(0, 40).map((entry, index) => (
                  <li key={`${entry.at}-${index}`} className="flex gap-3 text-[15px]">
                    <span className="w-12 shrink-0 text-muted-foreground tabular-nums">
                      {clock(entry.at)}
                    </span>
                    <span className="min-w-0">{entry.text}</span>
                  </li>
                ))}
              </ol>
            </CardContent>
          </Card>
        </div>
      )}
    </div>
  );
}
