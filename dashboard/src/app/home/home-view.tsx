"use client";

import { ChevronRightIcon, CreditCardIcon, SlidersHorizontalIcon, SmartphoneIcon } from "lucide-react";
import Link from "next/link";
import { useCallback, useEffect, useState, type ReactNode } from "react";
import { BRAND_LABEL } from "@/components/family/card";
import { ActiveAlerts, AlertHistory } from "@/components/family/danger-alerts";
import { FamilyPanel } from "@/components/family/family-panel";
import { Survey } from "@/components/family/survey";
import { FamilyBar, Group, SecondaryButton } from "@/components/family/ui";
import { FamilyLive } from "@/components/live/family-live";
import {
  DETAIL,
  LANGUAGES,
  MOBILITY,
  PRIORITIES,
  RELATIONSHIPS,
  VISION,
  displayName,
  family,
  firstName,
  longDate,
  money,
  nextStep,
  useFamily,
  type CaredPerson,
  type FamilyMe,
} from "@/lib/family";
import { useFamilyAlerts } from "@/lib/danger";
import { panel, usePolled } from "@/lib/family-panel";
import { useNow } from "@/lib/use-now";
import { cn } from "@/lib/utils";

function greeting(now: Date): string {
  const h = now.getHours();
  return h < 5 ? "Good evening" : h < 12 ? "Good morning" : h < 18 ? "Good afternoon" : "Good evening";
}

function ago(iso: string | null): string {
  if (!iso) return "never";
  const s = Math.max(0, (Date.now() - new Date(iso).getTime()) / 1000);
  if (s < 90) return "just now";
  if (s < 3600) return `${Math.round(s / 60)} minutes ago`;
  if (s < 86400) return `${Math.round(s / 3600)} hours ago`;
  return longDate(iso);
}

function initials(name: string | null): string {
  return (name ?? "?")
    .split(/\s+/)
    .filter(Boolean)
    .slice(0, 2)
    .map((w) => w[0]!.toUpperCase())
    .join("");
}

export function HomeView() {
  const { me, setMe, error } = useFamily();
  // Danger alerts for the people this family member looks after: polled every 5 s.
  const alerts = useFamilyAlerts(Boolean(me?.people.length));
  const [now, setNow] = useState<Date | null>(null);
  useEffect(() => {
    // eslint-disable-next-line react-hooks/set-state-in-effect -- the greeting needs the browser's clock
    setNow(new Date());
  }, []);

  useEffect(() => {
    if (me === null) window.location.replace("/login?next=%2Fhome");
    else if (me && nextStep(me) !== "done" && nextStep(me) !== "about") window.location.replace("/signup");
  }, [me]);

  async function signOut() {
    await family.logout().catch(() => undefined);
    // Full page load on purpose: it drops every cached list.
    // eslint-disable-next-line @next/next/no-location-assign-relative-destination
    window.location.assign("/login");
  }

  return (
    <div className="min-h-dvh">
      <FamilyBar home="/home">
        {me && (
          <>
            <span className="hidden text-muted-foreground sm:inline">{me.user.name}</span>
            <button type="button" onClick={signOut} className="font-medium text-primary hover:underline">
              Sign out
            </button>
          </>
        )}
      </FamilyBar>
      <main className="mx-auto max-w-6xl px-5 pt-10 pb-24 sm:px-8 lg:pt-14">
        {error && (
          <p role="alert" className="mb-6 rounded-xl bg-destructive/10 px-4 py-3 text-destructive">
            {error}
          </p>
        )}
        {!me ? (
          <div className="space-y-6" aria-busy="true">
            <div className="h-12 w-80 animate-pulse rounded-lg bg-black/[0.05] dark:bg-white/[0.08]" />
            <div className="h-56 animate-pulse rounded-3xl bg-black/[0.04] dark:bg-white/[0.06]" />
          </div>
        ) : (
          <>
            <ActiveAlerts danger={alerts} />
            <h1 className="text-[2.5rem] leading-[1.08] font-semibold tracking-[-0.03em] sm:text-[3rem]">
              {now ? greeting(now) : "Hello"}, {firstName(me.user.name)}.
            </h1>
            <p className="mt-2 text-[1.125rem] text-muted-foreground">
              {me.people.length === 1
                ? `Here's how Blinder is doing for ${displayName(me.people[0])}.`
                : "Here's how Blinder is doing."}
            </p>
            <div className="mt-10">
              <AlertHistory
                danger={alerts}
                personName={me.people.length === 1 ? displayName(me.people[0]) : "someone you look after"}
              />
            </div>
            <div className="mt-10 space-y-12">
              {me.people.map((p) => (
                <PersonSection key={p.id} person={p} onChange={setMe} />
              ))}
            </div>
            <FamilyPanel me={me} />
          </>
        )}
      </main>
    </div>
  );
}

function PersonSection({ person, onChange }: { person: CaredPerson; onChange: (me: FamilyMe) => void }) {
  const them = firstName(person.profile?.preferred_name ?? person.name);
  const [editing, setEditing] = useState(!person.profile?.completed_at);
  const relation = RELATIONSHIPS.find((r) => r.value === person.relationship)?.label.replace(/^My /, "");
  const signedIn = person.phone.devices > 0;

  return (
    <section aria-labelledby={`p-${person.id}`} className="space-y-6">
      {/* The person */}
      <div className="flex flex-wrap items-center gap-5 rounded-3xl bg-card p-6 shadow-card sm:p-8">
        <div className="grid size-20 shrink-0 place-items-center rounded-full bg-[linear-gradient(160deg,#5ac8fa,#0071e3)] text-[1.75rem] font-semibold text-white">
          {initials(person.name)}
        </div>
        <div className="min-w-0 flex-1">
          <h2 id={`p-${person.id}`} className="text-[1.75rem] leading-tight font-semibold tracking-[-0.02em]">
            {person.name}
          </h2>
          <p className="mt-0.5 text-muted-foreground">
            {relation ? `Your ${relation.toLowerCase()}` : person.email}
          </p>
        </div>
        <PhoneLine person={person} />
      </div>

      {/* Their iPhone's camera, live, with what it detects (only this person's room). */}
      <FamilyLive person={person} />

      <div className="grid gap-6 lg:grid-cols-[minmax(0,1fr)_minmax(0,1.35fr)]">
        <div className="space-y-6">
          <PlanCard person={person} onChange={onChange} />
          <Card icon={<SmartphoneIcon className="size-5" />} title="On the iPhone">
            <ol className="space-y-3 text-[0.9375rem]">
              <li className="flex gap-3">
                <Step n={1} done={signedIn} /> Get Blinder from the App Store
              </li>
              <li className="flex gap-3">
                <Step n={2} done={signedIn} />
                <span>
                  Sign in with <span className="font-medium">{person.email}</span>
                </span>
              </li>
              <li className="flex gap-3">
                <Step n={3} done={false} /> {them} asks a question out loud
              </li>
            </ol>
          </Card>
        </div>

        <Card
          icon={<SlidersHorizontalIcon className="size-5" />}
          title={`How Blinder helps ${them}`}
          action={
            !editing && (
              <SecondaryButton type="button" onClick={() => setEditing(true)}>
                Edit
              </SecondaryButton>
            )
          }
        >
          {editing ? (
            <Survey
              person={person}
              submitLabel="Save"
              onSaved={(me) => {
                onChange(me);
                setEditing(false);
              }}
              // Answers already given: Cancel brings the summary back as it was, without saving.
              onCancel={person.profile?.completed_at ? () => setEditing(false) : undefined}
            />
          ) : (
            <ProfileSummary person={person} />
          )}
        </Card>
      </div>
    </section>
  );
}

/** "Connected" only while the phone is really there: seen in the last 2 minutes. */
const CONNECTED_MS = 2 * 60_000;

/**
 * The person's iPhone in one line: "iPhone connected" while it was seen in the last 2 minutes
 * (or its status report, polled here, is fresh), else only when it was last seen.
 */
function PhoneLine({ person }: { person: CaredPerson }) {
  const signedIn = person.phone.devices > 0;
  const fetcher = useCallback(() => panel.status(person.id), [person.id]);
  const status = usePolled(fetcher, 30_000, signedIn);
  const now = useNow();
  const reports = status.data?.devices ?? [];
  // The newest sign of life: the account's last request, or the newest status report.
  const seen = [person.phone.last_seen_at, ...reports.map((d) => d.reported_at)]
    .filter((t): t is string => Boolean(t))
    .reduce<string | null>((a, b) => (a === null || Date.parse(b) > Date.parse(a) ? b : a), null);
  const connected =
    signedIn &&
    now > 0 &&
    ((seen !== null && now - Date.parse(seen) < CONNECTED_MS) ||
      reports.some((d) => d.online && now - Date.parse(d.reported_at) < CONNECTED_MS));
  return (
    <div
      className="flex basis-full items-center gap-3 rounded-2xl bg-background px-4 py-3 sm:basis-auto"
      data-testid="person-phone-line"
    >
      <span
        className={cn(
          "size-2.5 rounded-full",
          connected ? "bg-[#34c759]" : signedIn ? "bg-[#8e8e93]" : "bg-[#ff9500]",
        )}
        aria-hidden="true"
      />
      <div className="text-sm">
        {connected ? (
          <>
            <p className="font-medium">iPhone connected</p>
            <p className="text-muted-foreground">Last seen {ago(seen)}</p>
          </>
        ) : signedIn ? (
          <p className="font-medium">{seen ? `Last seen ${ago(seen)}` : "Signed in, not seen yet"}</p>
        ) : (
          <>
            <p className="font-medium">Not on the iPhone yet</p>
            <p className="text-muted-foreground">Sign in with {person.email}</p>
          </>
        )}
      </div>
    </div>
  );
}

function Step({ n, done }: { n: number; done: boolean }) {
  return (
    <span
      className={cn(
        "grid size-6 shrink-0 place-items-center rounded-full text-xs font-semibold",
        done ? "bg-[#34c759] text-white" : "bg-secondary text-muted-foreground",
      )}
    >
      {n}
    </span>
  );
}

function Card({
  icon,
  title,
  action,
  children,
}: {
  icon: ReactNode;
  title: string;
  action?: ReactNode;
  children: ReactNode;
}) {
  return (
    <div className="rounded-3xl bg-card p-6 shadow-card sm:p-7">
      <div className="mb-5 flex items-center justify-between gap-3">
        <h3 className="flex items-center gap-2.5 text-[1.125rem] font-semibold tracking-[-0.01em]">
          <span className="text-primary">{icon}</span>
          {title}
        </h3>
        {action}
      </div>
      {children}
    </div>
  );
}

function PlanCard({ person, onChange }: { person: CaredPerson; onChange: (me: FamilyMe) => void }) {
  const sub = person.subscription;
  const [confirming, setConfirming] = useState(false);
  const [busy, setBusy] = useState(false);
  // Read once when the card mounts (the page reloads its data every few seconds anyway).
  const [now] = useState(() => Date.now());
  if (!sub) {
    return (
      <Card icon={<CreditCardIcon className="size-5" />} title="Plan">
        <p className="text-muted-foreground">No plan yet.</p>
        <Link href="/signup" className="mt-3 inline-flex items-center gap-1 font-medium text-primary">
          Start the free week <ChevronRightIcon className="size-4" />
        </Link>
      </Card>
    );
  }
  // The date the plan stops working, by the server's rule (family/service.py subscription_allows_use):
  // a trial at its end, an active plan at the end of its period, a canceled one at the end of what was paid.
  const endsAt =
    sub.status === "trialing"
      ? sub.trial_ends_at
      : sub.status === "canceled"
        ? (sub.current_period_end ?? sub.trial_ends_at)
        : sub.current_period_end;
  const ended = endsAt !== null && new Date(endsAt).getTime() <= now;
  // An ended plan (trial over, period over, or canceled and over) is restarted, never canceled again.
  const canceled = sub.status === "canceled" || ended;
  const status = ended
    ? `Plan ended on ${longDate(endsAt)} · the phone is paused`
    : sub.status === "trialing"
      ? `Free trial until ${longDate(sub.trial_ends_at)}`
      : sub.status === "canceled"
        ? `Canceled · works until ${longDate(endsAt)}`
        : `Renews ${longDate(sub.current_period_end)}`;

  async function act(kind: "cancel" | "restart") {
    setBusy(true);
    try {
      onChange(
        kind === "cancel"
          ? await family.cancel(person.id)
          : await family.checkout(person.id, {
              card_brand: sub!.card_brand ?? "other",
              card_last4: sub!.card_last4 ?? "0000",
            }),
      );
      setConfirming(false);
    } finally {
      setBusy(false);
    }
  }

  return (
    <Card icon={<CreditCardIcon className="size-5" />} title="Blinder Plus">
      <p className="flex items-baseline gap-1">
        <span className="text-[2rem] leading-none font-semibold tracking-[-0.02em]">
          {money(sub.price_cents, sub.currency)}
        </span>
        <span className="text-muted-foreground">/ month</span>
      </p>
      <p
        className={cn(
          "mt-2 text-[0.9375rem] font-medium",
          canceled ? "text-[#c93400]" : "text-[#248a3d] dark:text-[#30d158]",
        )}
      >
        {status}
      </p>
      <Group className="mt-5">
        <div className="flex items-center justify-between px-4 py-3 text-[0.9375rem]">
          <span className="text-muted-foreground">Card</span>
          <span className="font-medium">
            {BRAND_LABEL[sub.card_brand ?? "other"]} •••• {sub.card_last4}
          </span>
        </div>
        {sub.demo && (
          <div className="flex items-center justify-between px-4 py-3 text-[0.9375rem]">
            <span className="text-muted-foreground">Billing</span>
            <span className="font-medium">Demo, never charged</span>
          </div>
        )}
      </Group>
      <div className="mt-5 flex flex-wrap items-center gap-3">
        {canceled ? (
          <SecondaryButton type="button" disabled={busy} onClick={() => act("restart")}>
            Restart plan
          </SecondaryButton>
        ) : confirming ? (
          <>
            <button
              type="button"
              disabled={busy}
              onClick={() => act("cancel")}
              className="inline-flex h-10 items-center rounded-full bg-destructive px-5 font-medium text-white disabled:opacity-50"
            >
              Cancel plan
            </button>
            <SecondaryButton type="button" onClick={() => setConfirming(false)}>
              Keep it
            </SecondaryButton>
          </>
        ) : (
          <button
            type="button"
            onClick={() => setConfirming(true)}
            className="font-medium text-destructive hover:underline"
          >
            Cancel plan…
          </button>
        )}
      </div>
    </Card>
  );
}

function label<T extends string>(list: { value: T; label: string }[], value: T | null | undefined): string {
  return list.find((x) => x.value === value)?.label ?? "Not answered";
}

function ProfileSummary({ person }: { person: CaredPerson }) {
  const p = person.profile;
  if (!p) return <p className="text-muted-foreground">Not set up yet.</p>;
  const speed =
    p.voice_speed < 0.9
      ? "Slower"
      : p.voice_speed < 1.1
        ? "Normal"
        : p.voice_speed < 1.35
          ? "Faster"
          : "Fastest";
  const rows: [string, ReactNode][] = [
    ["Sees", label(VISION, p.vision)],
    ["Gets around with", label(MOBILITY, p.mobility_aid)],
    ["Languages", p.languages.map((l) => LANGUAGES.find((x) => x.value === l)?.label ?? l).join(", ")],
    ["Voice", `${speed} · ${label(DETAIL, p.detail_level).toLowerCase()} answers`],
    [
      "Mentions first",
      p.priorities.length
        ? p.priorities.map((x) => label(PRIORITIES, x)).join(", ")
        : "Nothing in particular",
    ],
    ["Usual places", p.usual_places.length ? p.usual_places.map((x) => x.name).join(", ") : "None yet"],
  ];
  return (
    <>
      <Group>
        {rows.map(([k, v]) => (
          <div
            key={k}
            className="flex flex-wrap justify-between gap-x-6 gap-y-0.5 px-4 py-3 text-[0.9375rem]"
          >
            <span className="text-muted-foreground">{k}</span>
            <span className="text-end font-medium">{v}</span>
          </div>
        ))}
      </Group>
      {p.notes && <p className="mt-4 px-1 text-[0.9375rem] text-muted-foreground">“{p.notes}”</p>}
    </>
  );
}
