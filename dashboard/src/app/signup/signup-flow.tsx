"use client";

import {
  CheckIcon,
  EyeIcon,
  EyeOffIcon,
  InfoIcon,
  LockIcon,
  ShieldCheckIcon,
  SmartphoneIcon,
  SparklesIcon,
} from "lucide-react";
import Link from "next/link";
import { useState, type FormEvent, type ReactNode } from "react";
import {
  BRAND_LABEL,
  cardBrand,
  cardLength,
  expiryValid,
  formatCard,
  formatExpiry,
  luhn,
} from "@/components/family/card";
import { Survey } from "@/components/family/survey";
import { Chip, FamilyBar, Field, FormError, Group, PrimaryButton } from "@/components/family/ui";
import { AppIcon } from "@/components/shell/brand-mark";
import { ApiError, validationMessage } from "@/lib/api";
import {
  RELATIONSHIPS,
  family,
  firstName,
  longDate,
  money,
  nextStep,
  useFamily,
  type FamilyMe,
  type Relationship,
  type SignupStep,
} from "@/lib/family";
import { possessive } from "@/lib/family-panel";
import { cn } from "@/lib/utils";

const STEPS: { key: SignupStep; label: (name: string) => string }[] = [
  { key: "account", label: () => "Your account" },
  { key: "person", label: () => "Who it's for" },
  { key: "plan", label: () => "Free trial" },
  { key: "about", label: (n) => `About ${n}` },
  { key: "done", label: () => "Get the app" },
];

function message(err: unknown, fallback: string): string {
  if (err instanceof ApiError && err.status === 409) return "An account with this email already exists.";
  if (err instanceof ApiError && err.status === 0)
    return "Cannot reach the Blinder server. Check your connection.";
  return validationMessage(err) ?? (err instanceof Error ? err.message : fallback);
}

export function SignupFlow() {
  const { me, setMe, error } = useFamily();
  const step = nextStep(me);
  const person = me?.people[0];
  const name = firstName(person?.profile?.preferred_name ?? person?.name);
  const current = STEPS.findIndex((s) => s.key === step);

  return (
    <div className="min-h-dvh">
      <FamilyBar home={me ? "/home" : "/signup"}>
        {me ? (
          <span className="hidden text-muted-foreground sm:inline">{me.user.email}</span>
        ) : (
          <Link href="/login" className="font-medium text-primary hover:underline">
            Sign in
          </Link>
        )}
      </FamilyBar>

      <div className="mx-auto grid max-w-6xl gap-10 px-5 pt-8 pb-20 sm:px-8 lg:grid-cols-[15rem_minmax(0,1fr)] lg:gap-16 lg:pt-16">
        {/* Step rail (large screens); a progress bar on small ones */}
        <aside className="lg:sticky lg:top-28 lg:self-start">
          <div className="lg:hidden">
            <p className="text-sm font-medium text-muted-foreground">
              Step {current + 1} of {STEPS.length}
            </p>
            <div className="mt-2 h-1 overflow-hidden rounded-full bg-track">
              <div
                className="h-full rounded-full bg-primary transition-[width] duration-500"
                style={{ width: `${((current + 1) / STEPS.length) * 100}%` }}
              />
            </div>
          </div>
          <ol className="hidden space-y-1 lg:block" aria-label="Sign-up steps">
            {STEPS.map((s, i) => {
              const done = i < current;
              const active = i === current;
              return (
                <li
                  key={s.key}
                  aria-current={active ? "step" : undefined}
                  className={cn(
                    "flex items-center gap-3 rounded-xl px-3 py-2.5 text-[0.9375rem]",
                    active && "bg-card font-medium shadow-card",
                    !active && !done && "text-muted-foreground",
                  )}
                >
                  <span
                    className={cn(
                      "grid size-6 shrink-0 place-items-center rounded-full text-xs font-semibold",
                      done && "bg-primary text-primary-foreground",
                      active && "bg-primary/10 text-primary ring-1 ring-primary",
                      !done && !active && "ring-1 ring-border",
                    )}
                  >
                    {done ? <CheckIcon className="size-3.5" strokeWidth={3} /> : i + 1}
                  </span>
                  {s.label(name === "them" ? "them" : name)}
                </li>
              );
            })}
          </ol>
          <div className="mt-10 hidden rounded-2xl bg-card p-4 text-sm leading-relaxed text-muted-foreground shadow-card lg:block">
            <ShieldCheckIcon className="mb-2 size-5 text-primary" aria-hidden="true" />
            Faces are blurred on the phone before anything leaves it. What the camera sees is deleted after
            ten minutes.
          </div>
        </aside>

        <main className="max-w-3xl min-w-0">
          {error && (
            <p role="alert" className="mb-6 rounded-xl bg-destructive/10 px-4 py-3 text-destructive">
              {error}
            </p>
          )}
          {me === undefined && !error ? (
            <div className="space-y-4" aria-busy="true">
              <div className="h-10 w-2/3 animate-pulse rounded-lg bg-black/[0.05] dark:bg-white/[0.08]" />
              <div className="h-48 animate-pulse rounded-2xl bg-black/[0.04] dark:bg-white/[0.06]" />
            </div>
          ) : step === "account" ? (
            <AccountStep onDone={setMe} />
          ) : step === "person" ? (
            <PersonStep me={me!} onDone={setMe} />
          ) : step === "plan" ? (
            <PlanStep me={me!} onDone={setMe} />
          ) : step === "about" ? (
            <Title
              title={`Tell us about ${name}`}
              lead={`Two minutes. Blinder uses this to decide what to say first, how fast, and in which language. You can change it any time.`}
            >
              <Survey person={person!} submitLabel="Finish setup" onSaved={setMe} />
            </Title>
          ) : (
            <DoneStep me={me!} />
          )}
        </main>
      </div>
    </div>
  );
}

function Title({ title, lead, children }: { title: string; lead: ReactNode; children: ReactNode }) {
  return (
    <div>
      <h1 className="text-[2.25rem] leading-[1.08] font-semibold tracking-[-0.03em] text-balance sm:text-[2.75rem]">
        {title}
      </h1>
      <p className="mt-3 max-w-xl text-[1.125rem] leading-relaxed text-muted-foreground">{lead}</p>
      <div className="mt-10">{children}</div>
    </div>
  );
}

function PasswordToggle({ shown, onToggle }: { shown: boolean; onToggle: () => void }) {
  return (
    <button
      type="button"
      onClick={onToggle}
      aria-label={shown ? "Hide password" : "Show password"}
      className="grid size-9 shrink-0 place-items-center rounded-full text-muted-foreground hover:bg-secondary"
    >
      {shown ? <EyeOffIcon className="size-4" /> : <EyeIcon className="size-4" />}
    </button>
  );
}

// ---------------------------------------------------------------------- 1. the family member
function AccountStep({ onDone }: { onDone: (me: FamilyMe) => void }) {
  const [name, setName] = useState("");
  const [email, setEmail] = useState("");
  const [password, setPassword] = useState("");
  const [shown, setShown] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  async function submit(e: FormEvent) {
    e.preventDefault();
    if (!name.trim() || !email.trim()) return setError("Enter your name and email.");
    if (password.length < 8) return setError("Use at least 8 characters for your password.");
    setBusy(true);
    setError(null);
    try {
      onDone(await family.register({ name: name.trim(), email: email.trim(), password }));
    } catch (err) {
      setError(message(err, "Could not create the account."));
      setBusy(false);
    }
  }

  return (
    <Title
      title="Help someone see the street."
      lead="Blinder is a voice that tells a blind person what their iPhone camera sees: signs, doors, crossings, buses. Start by creating your account; you'll set it up for them next."
    >
      <form onSubmit={submit} noValidate className="max-w-md">
        <Group>
          <Field
            id="name"
            label="Your name"
            autoComplete="name"
            value={name}
            onChange={(e) => setName(e.target.value)}
          />
          <Field
            id="email"
            label="Email"
            type="email"
            autoComplete="email"
            value={email}
            onChange={(e) => setEmail(e.target.value)}
          />
          <Field
            id="password"
            label="Password"
            type={shown ? "text" : "password"}
            autoComplete="new-password"
            placeholder="At least 8 characters"
            value={password}
            onChange={(e) => setPassword(e.target.value)}
            trailing={<PasswordToggle shown={shown} onToggle={() => setShown(!shown)} />}
          />
        </Group>
        <FormError>{error}</FormError>
        <div className="mt-6 flex flex-wrap items-center gap-x-6 gap-y-3">
          <PrimaryButton type="submit" busy={busy}>
            Continue
          </PrimaryButton>
          <p className="text-sm text-muted-foreground">
            Already have an account?{" "}
            <Link href="/login" className="font-medium text-primary hover:underline">
              Sign in
            </Link>
          </p>
        </div>
      </form>
    </Title>
  );
}

// ---------------------------------------------------------------------- 2. the person they help
function PersonStep({ me, onDone }: { me: FamilyMe; onDone: (me: FamilyMe) => void }) {
  const [relationship, setRelationship] = useState<Relationship | null>(null);
  const [name, setName] = useState("");
  const [email, setEmail] = useState("");
  const [password, setPassword] = useState("");
  const [shown, setShown] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const them = name.trim() ? firstName(name) : "them";

  async function submit(e: FormEvent) {
    e.preventDefault();
    if (!name.trim()) return setError("Enter their name.");
    if (!email.trim()) return setError("Enter the email they will sign in with.");
    if (password.length < 8) return setError("Use at least 8 characters for their password.");
    setBusy(true);
    setError(null);
    try {
      onDone(await family.addPerson({ name: name.trim(), relationship, email: email.trim(), password }));
    } catch (err) {
      setError(message(err, "Could not add them."));
      setBusy(false);
    }
  }

  return (
    <Title
      title="Who will use Blinder?"
      lead={`Hi ${firstName(me.user.name)}. Blinder runs on their iPhone. Create the sign-in they will use there; you stay in charge from this website.`}
    >
      <form onSubmit={submit} noValidate className="max-w-xl">
        <fieldset>
          <legend className="mb-3 px-1 text-[0.9375rem] font-medium">They are…</legend>
          <div className="flex flex-wrap gap-2">
            {RELATIONSHIPS.map((r) => (
              <Chip
                key={r.value}
                checked={relationship === r.value}
                onChange={() => setRelationship(r.value)}
              >
                {r.label}
              </Chip>
            ))}
          </div>
        </fieldset>
        <Group className="mt-8">
          <Field
            id="pname"
            label="Their name"
            autoComplete="off"
            value={name}
            onChange={(e) => setName(e.target.value)}
          />
          <Field
            id="pemail"
            label="Their email"
            type="email"
            autoComplete="off"
            value={email}
            onChange={(e) => setEmail(e.target.value)}
          />
          <Field
            id="ppassword"
            label="Password for their iPhone"
            type={shown ? "text" : "password"}
            autoComplete="new-password"
            placeholder="At least 8 characters"
            value={password}
            onChange={(e) => setPassword(e.target.value)}
            trailing={<PasswordToggle shown={shown} onToggle={() => setShown(!shown)} />}
          />
        </Group>
        <p className="mt-3 flex gap-2 px-1 text-sm text-muted-foreground">
          <SmartphoneIcon className="mt-0.5 size-4 shrink-0" aria-hidden="true" />
          {them === "them" ? "They sign" : `${them} signs`} in once on the Blinder iPhone app with this email
          and password. Sign in with Apple works too, with the same email.
        </p>
        <FormError>{error}</FormError>
        <PrimaryButton type="submit" busy={busy} className="mt-6">
          Continue
        </PrimaryButton>
      </form>
    </Title>
  );
}

// ---------------------------------------------------------------------- 3. the plan (demo checkout)
const FEATURES = [
  "Unlimited questions, answered out loud in about two seconds",
  "Warnings for doors, crossings and obstacles",
  "English, Arabic and French",
  "You set it up and look after it from this website",
];

function PlanStep({ me, onDone }: { me: FamilyMe; onDone: (me: FamilyMe) => void }) {
  const person = me.people[0];
  const them = firstName(person.profile?.preferred_name ?? person.name);
  const { price_cents, currency, trial_days } = me.offer;
  const [firstCharge] = useState(() => new Date(Date.now() + trial_days * 86400_000).toISOString());

  const [number, setNumber] = useState("");
  const [expiry, setExpiry] = useState("");
  const [cvc, setCvc] = useState("");
  const [holder, setHolder] = useState(me.user.name ?? "");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const brand = cardBrand(number);

  async function submit(e: FormEvent) {
    e.preventDefault();
    if (number.length !== cardLength(brand) || !luhn(number)) return setError("Check the card number.");
    if (!expiryValid(expiry)) return setError("Check the expiry date.");
    if (cvc.length < (brand === "amex" ? 4 : 3)) return setError("Check the security code.");
    if (!holder.trim()) return setError("Enter the name on the card.");
    setBusy(true);
    setError(null);
    try {
      // Only the brand and the last four digits leave this page.
      onDone(
        await family.checkout(person.id, { card_brand: brand ?? "other", card_last4: number.slice(-4) }),
      );
    } catch (err) {
      setError(message(err, "The payment did not go through."));
      setBusy(false);
    }
  }

  return (
    <Title
      title={`Start ${possessive(them)} free week`}
      lead={`Try everything for ${trial_days} days. You won't be charged today, and you can cancel any time before ${longDate(firstCharge)}.`}
    >
      <div className="grid gap-6 xl:grid-cols-[minmax(0,1fr)_minmax(0,1.1fr)]">
        <div className="relative overflow-hidden rounded-3xl bg-[linear-gradient(160deg,#1a8bff_0%,#0866e6_55%,#003fb3_100%)] p-7 text-white shadow-card">
          <div className="flex items-center gap-3">
            <AppIcon className="size-11 ring-1 ring-white/25" />
            <div>
              <p className="text-[1.25rem] font-semibold tracking-[-0.015em]">Blinder Plus</p>
              <p className="text-sm text-white/75">For {person.name}</p>
            </div>
          </div>
          <p className="mt-8 flex items-baseline gap-1.5">
            <span className="text-[3rem] leading-none font-semibold tracking-[-0.03em]">
              {money(price_cents, currency)}
            </span>
            <span className="text-white/75">/ month</span>
          </p>
          <p className="mt-2 inline-flex items-center gap-1.5 rounded-full bg-white/15 px-3 py-1 text-sm font-medium">
            <SparklesIcon className="size-3.5" aria-hidden="true" /> First {trial_days} days free
          </p>
          <ul className="mt-8 space-y-3 text-[0.9375rem]">
            {FEATURES.map((f) => (
              <li key={f} className="flex gap-2.5">
                <CheckIcon className="mt-0.5 size-4 shrink-0" strokeWidth={2.6} aria-hidden="true" />
                {f}
              </li>
            ))}
          </ul>
        </div>

        <form onSubmit={submit} noValidate>
          <Group>
            <Field
              id="card"
              label="Card number"
              inputMode="numeric"
              autoComplete="cc-number"
              placeholder="1234 1234 1234 1234"
              value={formatCard(number)}
              onChange={(e) =>
                setNumber(
                  e.target.value
                    .replace(/\D/g, "")
                    .slice(0, cardLength(cardBrand(e.target.value.replace(/\D/g, "")))),
                )
              }
              trailing={
                brand && brand !== "other" ? (
                  <span className="rounded-md bg-secondary px-2 py-1 text-xs font-semibold">
                    {BRAND_LABEL[brand]}
                  </span>
                ) : null
              }
            />
            <div className="grid grid-cols-2 divide-x divide-border">
              <Field
                id="exp"
                label="Expires"
                inputMode="numeric"
                autoComplete="cc-exp"
                placeholder="MM / YY"
                value={formatExpiry(expiry)}
                onChange={(e) => setExpiry(e.target.value.replace(/\D/g, "").slice(0, 4))}
              />
              <Field
                id="cvc"
                label="Security code"
                inputMode="numeric"
                autoComplete="cc-csc"
                placeholder={brand === "amex" ? "4 digits" : "3 digits"}
                value={cvc}
                onChange={(e) => setCvc(e.target.value.replace(/\D/g, "").slice(0, brand === "amex" ? 4 : 3))}
              />
            </div>
            <Field
              id="holder"
              label="Name on card"
              autoComplete="cc-name"
              value={holder}
              onChange={(e) => setHolder(e.target.value)}
            />
          </Group>

          <Group className="mt-4">
            <div className="flex justify-between px-4 py-3 text-[0.9375rem]">
              <span className="text-muted-foreground">Due today</span>
              <span className="font-semibold tabular-nums">{money(0, currency)}</span>
            </div>
            <div className="flex justify-between gap-4 px-4 py-3 text-[0.9375rem]">
              <span className="text-muted-foreground">From {longDate(firstCharge)}</span>
              <span className="font-medium tabular-nums">{money(price_cents, currency)} / month</span>
            </div>
          </Group>

          <FormError>{error}</FormError>
          <PrimaryButton type="submit" busy={busy} className="mt-6 w-full">
            <LockIcon className="size-4" aria-hidden="true" /> Start free trial
          </PrimaryButton>
          <p className="mt-4 flex items-start justify-center gap-1.5 text-center text-[0.8rem] text-muted-foreground">
            <InfoIcon className="mt-0.5 size-3.5 shrink-0" aria-hidden="true" />
            Demo checkout: no card is charged, and the card number never leaves this page.
          </p>
        </form>
      </div>
    </Title>
  );
}

// ---------------------------------------------------------------------- 5. get the app
function DoneStep({ me }: { me: FamilyMe }) {
  const person = me.people[0];
  const them = firstName(person.profile?.preferred_name ?? person.name);
  const steps = [
    { title: `On ${possessive(them)} iPhone, get Blinder`, detail: "Search for Blinder in the App Store." },
    {
      title: "Sign in once",
      detail: (
        <>
          With <span className="font-medium text-foreground">{person.email}</span> and the password you chose,
          or with Sign in with Apple.
        </>
      ),
    },
    {
      title: "That's it",
      detail: `Blinder already knows how ${them} likes it. ${them} asks a question out loud, Blinder answers.`,
    },
  ];
  return (
    <div>
      <div className="grid size-16 place-items-center rounded-full bg-[#34c759] text-white shadow-card">
        <CheckIcon className="size-8" strokeWidth={3} aria-hidden="true" />
      </div>
      <h1 className="mt-6 text-[2.25rem] leading-[1.08] font-semibold tracking-[-0.03em] sm:text-[2.75rem]">
        Blinder is ready for {them}.
      </h1>
      <p className="mt-3 max-w-xl text-[1.125rem] leading-relaxed text-muted-foreground">
        Your free week has started. Here&apos;s how {them} gets going:
      </p>
      <Group className="mt-10 max-w-xl">
        {steps.map((s, i) => (
          <div key={i} className="flex gap-4 px-5 py-4">
            <span className="grid size-7 shrink-0 place-items-center rounded-full bg-primary text-sm font-semibold text-primary-foreground">
              {i + 1}
            </span>
            <div>
              <p className="font-medium">{s.title}</p>
              <p className="mt-0.5 text-[0.9375rem] text-muted-foreground">{s.detail}</p>
            </div>
          </div>
        ))}
      </Group>
      <Link
        href="/home"
        className="mt-8 inline-flex h-12 items-center rounded-full bg-primary px-7 text-[1.0625rem] font-medium text-primary-foreground hover:bg-primary/90"
      >
        Go to your home
      </Link>
    </div>
  );
}
