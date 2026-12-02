"use client";

import {
  ArrowLeftIcon,
  BanIcon,
  CalendarPlusIcon,
  CircleCheckIcon,
  CopyIcon,
  KeyRoundIcon,
  LoaderCircleIcon,
  LogOutIcon,
  RotateCcwIcon,
  TimerOffIcon,
  Trash2Icon,
  XCircleIcon,
} from "lucide-react";
import Link from "next/link";
import { useParams, useRouter } from "next/navigation";
import { useState, type FormEvent, type ReactNode } from "react";
import { toast } from "sonner";
import { AdminHeader, Dot, LoadError, PageBody, Panel, Pill } from "@/components/admin/bits";
import { FeatureGrid } from "@/components/admin/feature-grid";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogClose,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Skeleton } from "@/components/ui/skeleton";
import {
  PLAN_LABEL,
  actionLabel,
  admin,
  cents,
  date,
  dollars,
  planTone,
  type AdminFeatures,
  type AdminUserDetail,
  type CareLinkRow,
  type PlanAction,
  useAdmin,
  userTitle,
} from "@/lib/admin";
import { ago, dateTime } from "@/lib/format";
import { useNow } from "@/lib/use-now";

type Pending = "end_trial" | "cancel" | "reactivate" | "disable" | "signout" | "password" | "delete";

const CONFIRM: Record<
  Exclude<Pending, "delete" | "password">,
  { title: string; body: string; button: string; destructive?: boolean }
> = {
  end_trial: {
    title: "End the trial now?",
    body: "The phone stops answering at once and asks the family to start the plan. You can extend the trial again later.",
    button: "End trial now",
    destructive: true,
  },
  cancel: {
    title: "Cancel the plan?",
    body: "The plan is canceled now and the phone stops answering at once. Nothing was ever charged (demo checkout).",
    button: "Cancel plan",
    destructive: true,
  },
  reactivate: {
    title: "Reactivate the plan?",
    body: "Starts a paid month from today (demo: nothing is charged). The phone works again at once.",
    button: "Reactivate",
  },
  disable: {
    title: "Disable this account?",
    body: "Every phone on the account is signed out at once and nobody can sign in until you enable it again. Its data stays.",
    button: "Disable account",
    destructive: true,
  },
  signout: {
    title: "Sign out every phone?",
    body: "Each phone goes back to its sign-in screen. The account, its plan and its data stay.",
    button: "Sign out all phones",
  },
};

function Facts({ children }: { children: ReactNode }) {
  return <dl className="grid gap-x-6 gap-y-2 sm:grid-cols-2">{children}</dl>;
}

function Fact({ label, children, testId }: { label: string; children: ReactNode; testId?: string }) {
  return (
    <div
      className="flex items-baseline justify-between gap-3 border-b border-border/60 pb-1.5"
      data-testid={testId}
    >
      <dt className="text-sm whitespace-nowrap text-muted-foreground">{label}</dt>
      <dd className="tabular min-w-0 text-end text-sm [overflow-wrap:anywhere]">{children}</dd>
    </div>
  );
}

function LinkList({ rows, empty }: { rows: CareLinkRow[]; empty: string }) {
  if (rows.length === 0) return <p className="text-sm text-muted-foreground">{empty}</p>;
  return (
    <ul className="divide-y divide-border/70">
      {rows.map((r) => (
        <li key={r.id} className="flex items-center justify-between gap-3 py-2">
          <Link href={`/admin/users/${r.id}`} className="min-w-0 font-medium hover:underline">
            {userTitle(r)}
            {r.name && r.email && (
              <span className="block text-xs font-normal text-muted-foreground">{r.email}</span>
            )}
          </Link>
          <span className="text-xs text-muted-foreground">
            {r.relationship ?? "—"} · since {date(r.since)}
          </span>
        </li>
      ))}
    </ul>
  );
}

/** Ask once, then run `action`. */
function ConfirmBody({
  what,
  onConfirm,
}: {
  what: Exclude<Pending, "delete" | "password">;
  onConfirm: () => Promise<void>;
}) {
  const [busy, setBusy] = useState(false);
  const c = CONFIRM[what];
  return (
    <>
      <DialogHeader>
        <DialogTitle>{c.title}</DialogTitle>
        <DialogDescription>{c.body}</DialogDescription>
      </DialogHeader>
      <DialogFooter>
        <DialogClose asChild>
          <Button variant="outline">Keep as is</Button>
        </DialogClose>
        <Button
          variant={c.destructive ? "destructive" : "default"}
          disabled={busy}
          onClick={async () => {
            setBusy(true);
            try {
              await onConfirm();
            } finally {
              setBusy(false);
            }
          }}
        >
          {busy && <LoaderCircleIcon className="animate-spin" />}
          {c.button}
        </Button>
      </DialogFooter>
    </>
  );
}

/** Generates a new password and shows it once. */
function PasswordBody({ detail }: { detail: AdminUserDetail }) {
  const [busy, setBusy] = useState(false);
  const [password, setPassword] = useState<string | null>(null);
  const [signedOut, setSignedOut] = useState(0);

  if (!detail.user.email) {
    return (
      <>
        <DialogHeader>
          <DialogTitle>No password for this account</DialogTitle>
          <DialogDescription>
            Apple hid this account&apos;s email, so there is no email to sign in with. Its owner signs in with
            Apple.
          </DialogDescription>
        </DialogHeader>
        <DialogFooter>
          <DialogClose asChild>
            <Button variant="outline">Close</Button>
          </DialogClose>
        </DialogFooter>
      </>
    );
  }

  if (password) {
    return (
      <>
        <DialogHeader>
          <DialogTitle>New password for {userTitle(detail.user)}</DialogTitle>
          <DialogDescription>
            Shown once: it is not stored anywhere you can read it again. Give it to the account&apos;s owner.{" "}
            {signedOut > 0 && `${signedOut} phone${signedOut === 1 ? " was" : "s were"} signed out.`}
          </DialogDescription>
        </DialogHeader>
        <div className="flex items-center gap-2">
          <output
            className="tabular flex-1 rounded-lg bg-raised px-3 py-2.5 text-center font-mono text-xl tracking-[0.08em] select-all"
            data-testid="new-password"
            aria-label="New password"
          >
            {password}
          </output>
          <Button
            variant="outline"
            size="icon"
            aria-label="Copy the password"
            onClick={async () => {
              try {
                await navigator.clipboard.writeText(password);
                toast.success("Password copied.");
              } catch {
                toast.error("Could not copy: select it instead.");
              }
            }}
          >
            <CopyIcon />
          </Button>
        </div>
        <DialogFooter>
          <DialogClose asChild>
            <Button>Done</Button>
          </DialogClose>
        </DialogFooter>
      </>
    );
  }

  return (
    <>
      <DialogHeader>
        <DialogTitle>Reset the password?</DialogTitle>
        <DialogDescription>
          Blinder makes a new random password and shows it once. Every phone on the account is signed out; its
          owner signs in again with {detail.user.email} and the new password.
        </DialogDescription>
      </DialogHeader>
      <DialogFooter>
        <DialogClose asChild>
          <Button variant="outline">Keep the old one</Button>
        </DialogClose>
        <Button
          disabled={busy}
          onClick={async () => {
            setBusy(true);
            try {
              const result = await admin.resetPassword(detail.user.id);
              setSignedOut(result.phones_signed_out);
              setPassword(result.password);
            } catch (err) {
              toast.error(err instanceof Error ? err.message : "Could not reset the password.");
            } finally {
              setBusy(false);
            }
          }}
        >
          {busy && <LoaderCircleIcon className="animate-spin" />}
          Make a new password
        </Button>
      </DialogFooter>
    </>
  );
}

/** Delete with everything: asks for the email typed out. */
function DeleteBody({ detail, onDeleted }: { detail: AdminUserDetail; onDeleted: () => void }) {
  const [typed, setTyped] = useState("");
  const [busy, setBusy] = useState(false);
  const word = detail.user.email ?? "delete";
  const matches = typed.trim().toLowerCase() === word.toLowerCase();
  const c = detail.counts;

  async function submit(e: FormEvent) {
    e.preventDefault();
    if (!matches) return;
    setBusy(true);
    try {
      await admin.remove(detail.user.id, typed.trim());
      onDeleted();
    } catch (err) {
      setBusy(false);
      toast.error(err instanceof Error ? err.message : "Could not delete the account.");
    }
  }

  return (
    <form onSubmit={submit} className="grid gap-4">
      <DialogHeader>
        <DialogTitle>Delete {userTitle(detail.user)} and all its data?</DialogTitle>
        <DialogDescription>
          This deletes at once: {c.frames} stored frame{c.frames === 1 ? "" : "s"} (database rows, Qdrant
          vectors and images), {c.questions} question{c.questions === 1 ? "" : "s"}, {c.danger_alerts} danger
          alert
          {c.danger_alerts === 1 ? "" : "s"} with their snapshots, the plan, care links, location trail,
          messages and every signed-in phone. It cannot be undone.
        </DialogDescription>
      </DialogHeader>
      <div className="space-y-2">
        <Label htmlFor="delete-confirm">
          Type <span className="font-mono font-semibold">{word}</span> to confirm
        </Label>
        <Input
          id="delete-confirm"
          autoComplete="off"
          autoFocus
          spellCheck={false}
          value={typed}
          onChange={(e) => setTyped(e.target.value)}
          className="h-10"
        />
      </div>
      <DialogFooter>
        <DialogClose asChild>
          <Button type="button" variant="outline">
            Cancel
          </Button>
        </DialogClose>
        <Button type="submit" variant="destructive" disabled={!matches || busy}>
          {busy && <LoaderCircleIcon className="animate-spin" />}
          Delete everything
        </Button>
      </DialogFooter>
    </form>
  );
}

export function UserDetailView() {
  const params = useParams<{ id: string }>();
  const id = params?.id ?? null;
  const router = useRouter();
  const now = useNow();
  const { data, error, reload, setData } = useAdmin<AdminUserDetail>(id ? `/api/admin/users/${id}` : null);
  const features = useAdmin<AdminFeatures>("/api/admin/features");
  const [pending, setPending] = useState<Pending | null>(null);
  const [working, setWorking] = useState<string | null>(null);

  async function run(label: string, call: () => Promise<AdminUserDetail>, message: string) {
    setWorking(label);
    try {
      setData(await call());
      toast.success(message);
      setPending(null);
    } catch (err) {
      toast.error(err instanceof Error ? err.message : "That did not work.");
    } finally {
      setWorking(null);
    }
  }

  function plan(action: PlanAction, days?: 7 | 30) {
    if (!id) return Promise.resolve();
    const messages: Record<PlanAction, string> = {
      extend_trial: `Trial extended by ${days} days.`,
      end_trial: "Trial ended. The phone stops answering.",
      cancel: "Plan canceled.",
      reactivate: "Plan reactivated for a month (demo).",
    };
    return run(action + (days ?? ""), () => admin.plan(id, action, days), messages[action]);
  }

  if (!id) return null;
  const u = data?.user;
  const p = data?.plan;
  const person = u?.role === "person";

  return (
    <>
      <div className="px-4 pt-5 sm:px-6">
        <Link
          href="/admin/users"
          className="inline-flex items-center gap-1.5 text-sm text-primary underline-offset-4 hover:underline"
        >
          <ArrowLeftIcon className="size-3.5" aria-hidden="true" /> Users
        </Link>
      </div>
      <AdminHeader
        title={u ? userTitle(u) : "Account"}
        description={
          u ? (
            <span className="flex flex-wrap items-center gap-2">
              {u.email && u.name ? <span>{u.email}</span> : null}
              <Badge variant="outline">{u.role === "family" ? "Family" : "Person"}</Badge>
              {u.disabled ? <Pill tone="bad">Disabled</Pill> : <Pill tone="ok">Enabled</Pill>}
              {person && data?.plan_state && (
                <Pill tone={planTone(data.plan_state)}>{PLAN_LABEL[data.plan_state]}</Pill>
              )}
            </span>
          ) : undefined
        }
        onRefresh={reload}
      />
      <PageBody>
        <LoadError error={error} onRetry={reload} />
        {!data && !error && <Skeleton className="h-64 w-full rounded-2xl" />}
        {data && u && (
          <>
            <div className="grid gap-4 lg:grid-cols-2">
              <Panel title="Account">
                <Facts>
                  <Fact label="Created">{dateTime(u.created_at)}</Fact>
                  <Fact label="Last sign-in" testId="last-login">
                    <span title={dateTime(u.last_login_at)}>
                      {u.last_login_at
                        ? now
                          ? ago(u.last_login_at, now)
                          : dateTime(u.last_login_at)
                        : "never"}
                    </span>
                  </Fact>
                  <Fact label="Signs in with">
                    {u.sign_in.length
                      ? u.sign_in.map((m) => (m === "apple" ? "Apple" : "Email")).join(", ")
                      : "—"}
                  </Fact>
                  <Fact label="Account id">
                    <span className="font-mono text-xs">{u.id}</span>
                  </Fact>
                  <Fact label="Frames stored">{data.counts.frames}</Fact>
                  <Fact label="Questions">{data.counts.questions}</Fact>
                  <Fact label="Danger alerts">{data.counts.danger_alerts}</Fact>
                  <Fact label="Door alerts">{data.counts.door_alerts}</Fact>
                  <Fact label="AI calls">{data.counts.ai_calls}</Fact>
                  <Fact label="AI cost">{dollars(data.counts.ai_cost_usd)}</Fact>
                </Facts>
              </Panel>

              {person ? (
                <Panel
                  title="Plan"
                  description="Demo checkout: nothing is ever charged."
                  testId="plan-panel"
                  aside={
                    data.plan_state && (
                      <Pill tone={planTone(data.plan_state)}>{PLAN_LABEL[data.plan_state]}</Pill>
                    )
                  }
                >
                  {p ? (
                    <Facts>
                      <Fact label="Status">{p.status}</Fact>
                      <Fact label="Phone can be used">{p.allows_use ? "yes" : "no"}</Fact>
                      <Fact label="Trial ends" testId="trial-ends">
                        {dateTime(p.trial_ends_at)}
                      </Fact>
                      <Fact label="Period ends">{dateTime(p.current_period_end)}</Fact>
                      <Fact label="Price">
                        {cents(p.price_cents, p.currency)} / month{" "}
                        <span className="text-muted-foreground">(demo)</span>
                      </Fact>
                      <Fact label="Card">
                        {p.card_last4 ? `${p.card_brand ?? "card"} •••• ${p.card_last4}` : "—"}
                      </Fact>
                      <Fact label="Started">{date(p.created_at)}</Fact>
                      <Fact label="Canceled">{dateTime(p.canceled_at)}</Fact>
                    </Facts>
                  ) : (
                    <p className="text-sm text-muted-foreground">
                      No plan yet. The phone&apos;s first call starts a 7-day trial, or extend one here.
                    </p>
                  )}
                  <div className="flex flex-wrap gap-2">
                    <Button
                      size="sm"
                      variant="outline"
                      disabled={working !== null}
                      onClick={() => void plan("extend_trial", 7)}
                    >
                      {working === "extend_trial7" ? (
                        <LoaderCircleIcon className="animate-spin" />
                      ) : (
                        <CalendarPlusIcon />
                      )}
                      Trial +7 days
                    </Button>
                    <Button
                      size="sm"
                      variant="outline"
                      disabled={working !== null}
                      onClick={() => void plan("extend_trial", 30)}
                    >
                      {working === "extend_trial30" ? (
                        <LoaderCircleIcon className="animate-spin" />
                      ) : (
                        <CalendarPlusIcon />
                      )}
                      Trial +30 days
                    </Button>
                    {p?.status === "trialing" && p.allows_use && (
                      <Button size="sm" variant="outline" onClick={() => setPending("end_trial")}>
                        <TimerOffIcon /> End trial now
                      </Button>
                    )}
                    {p && p.status !== "canceled" && (
                      <Button size="sm" variant="outline" onClick={() => setPending("cancel")}>
                        <XCircleIcon /> Cancel plan
                      </Button>
                    )}
                    {p && (p.status === "canceled" || p.status === "past_due" || !p.allows_use) && (
                      <Button size="sm" variant="outline" onClick={() => setPending("reactivate")}>
                        <RotateCcwIcon /> Reactivate
                      </Button>
                    )}
                  </div>
                </Panel>
              ) : (
                <Panel
                  title="Plans paid for"
                  description="Plans belong to the people this family looks after."
                >
                  {data.paying_for.length === 0 ? (
                    <p className="text-sm text-muted-foreground">No plan started from this account yet.</p>
                  ) : (
                    <ul className="divide-y divide-border/70">
                      {data.paying_for.map((x) => (
                        <li key={x.id} className="flex items-center justify-between gap-3 py-2">
                          <Link href={`/admin/users/${x.id}`} className="font-medium hover:underline">
                            {userTitle(x)}
                          </Link>
                          <span className="text-xs text-muted-foreground">
                            {x.plan
                              ? `${x.plan.status} · ${cents(x.plan.price_cents, x.plan.currency)}`
                              : "—"}
                            {x.plan?.card_last4 ? ` · •••• ${x.plan.card_last4}` : ""}
                          </span>
                        </li>
                      ))}
                    </ul>
                  )}
                </Panel>
              )}
            </div>

            <Panel title="Actions" description="Every action is written to the audit log.">
              <div className="flex flex-wrap gap-2">
                {u.disabled ? (
                  <Button
                    variant="outline"
                    disabled={working !== null}
                    onClick={() =>
                      void run(
                        "enable",
                        () => admin.setDisabled(u.id, false),
                        "Account enabled. Its owner can sign in.",
                      )
                    }
                  >
                    {working === "enable" ? (
                      <LoaderCircleIcon className="animate-spin" />
                    ) : (
                      <CircleCheckIcon />
                    )}
                    Enable account
                  </Button>
                ) : (
                  <Button variant="outline" onClick={() => setPending("disable")}>
                    <BanIcon /> Disable account
                  </Button>
                )}
                <Button variant="outline" onClick={() => setPending("password")}>
                  <KeyRoundIcon /> Reset password
                </Button>
                <Button variant="outline" onClick={() => setPending("signout")}>
                  <LogOutIcon /> Sign out all phones
                </Button>
                <Button variant="destructive" onClick={() => setPending("delete")}>
                  <Trash2Icon /> Delete account and data
                </Button>
              </div>
            </Panel>

            <div className="grid gap-4 lg:grid-cols-2">
              <Panel title="Phones" description="Every phone that signed in to this account.">
                {data.devices.length === 0 ? (
                  <p className="text-sm text-muted-foreground">No phone has signed in.</p>
                ) : (
                  <ul className="divide-y divide-border/70" data-testid="devices">
                    {data.devices.map((d) => (
                      <li key={d.id} className="flex flex-wrap items-start justify-between gap-3 py-2.5">
                        <span className="flex min-w-0 items-start gap-2.5">
                          <span className="pt-1.5">
                            <Dot tone={d.revoked_at ? "off" : d.live ? "ok" : "warn"} />
                          </span>
                          <span className="min-w-0">
                            <span className="block font-medium">{d.name}</span>
                            <span className="block text-xs text-muted-foreground">
                              {d.revoked_at
                                ? `signed out ${dateTime(d.revoked_at)}`
                                : d.live
                                  ? "online now"
                                  : `last seen ${now ? ago(d.last_seen_at, now) : "—"}`}
                              {d.status?.battery_level != null &&
                                ` · battery ${Math.round(d.status.battery_level * 100)}%`}
                              {d.status?.app_version && ` · app ${d.status.app_version}`}
                            </span>
                          </span>
                        </span>
                        <span className="text-xs text-muted-foreground">since {date(d.created_at)}</span>
                      </li>
                    ))}
                  </ul>
                )}
              </Panel>
              <Panel title="Care links" description="Who looks after whom.">
                {person ? (
                  <LinkList rows={data.cared_for_by} empty="No family member is linked to this person." />
                ) : (
                  <LinkList rows={data.cares_for} empty="This family member has not added anyone yet." />
                )}
              </Panel>
            </div>

            {person && features.data && (
              <Panel
                title="Feature switches for this account"
                description="An account's own switch wins over the switch for everyone. Default = follow everyone."
                testId="account-features"
              >
                <FeatureGrid
                  features={features.data.features}
                  everyone={features.data.everyone}
                  accountRows={features.data.accounts.filter((r) => r.user_id === u.id)}
                  userId={u.id}
                  onChanged={(next) => {
                    features.setData(next);
                    reload();
                  }}
                />
              </Panel>
            )}

            <Panel title="Recent admin actions" description="On this account, newest first.">
              {data.audit.length === 0 ? (
                <p className="text-sm text-muted-foreground">Nothing yet.</p>
              ) : (
                <ul className="divide-y divide-border/70" data-testid="user-audit">
                  {data.audit.map((a) => (
                    <li
                      key={a.id}
                      className="flex flex-wrap items-baseline justify-between gap-3 py-2 text-sm"
                    >
                      <span>
                        {actionLabel(a.action)}
                        {typeof a.details.key === "string" && (
                          <span className="text-muted-foreground"> · {a.details.key}</span>
                        )}
                        {typeof a.details.days === "number" && (
                          <span className="text-muted-foreground"> · {a.details.days} days</span>
                        )}
                      </span>
                      <span className="tabular text-xs text-muted-foreground">
                        {a.actor} · {dateTime(a.at)}
                      </span>
                    </li>
                  ))}
                </ul>
              )}
            </Panel>
          </>
        )}
      </PageBody>

      <Dialog
        open={pending !== null}
        onOpenChange={(open) => {
          if (open) return;
          if (pending === "password") reload(); // its phones were signed out
          setPending(null);
        }}
      >
        <DialogContent className="sm:max-w-md">
          {data && pending === "password" && <PasswordBody detail={data} />}
          {data && pending === "delete" && (
            <DeleteBody
              detail={data}
              onDeleted={() => {
                toast.success(`Deleted ${userTitle(data.user)} and everything it stored.`);
                setPending(null);
                router.push("/admin/users");
              }}
            />
          )}
          {data && pending && pending !== "password" && pending !== "delete" && (
            <ConfirmBody
              what={pending}
              onConfirm={async () => {
                if (pending === "disable") {
                  await run(
                    "disable",
                    () => admin.setDisabled(data.user.id, true),
                    "Account disabled. Its phones were signed out.",
                  );
                } else if (pending === "signout") {
                  setWorking("signout");
                  try {
                    const r = await admin.signOutAll(data.user.id);
                    toast.success(
                      `${r.phones_signed_out} phone${r.phones_signed_out === 1 ? "" : "s"} signed out.`,
                    );
                    setPending(null);
                    reload();
                  } catch (err) {
                    toast.error(err instanceof Error ? err.message : "That did not work.");
                  } finally {
                    setWorking(null);
                  }
                } else {
                  await plan(pending);
                }
              }}
            />
          )}
        </DialogContent>
      </Dialog>
    </>
  );
}
