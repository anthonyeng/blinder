"use client";

import { CheckCircle2Icon, LoaderCircleIcon } from "lucide-react";
import { Direction } from "radix-ui";
import { useEffect, useRef, useState, type FormEvent } from "react";
import { BrandMark } from "@/components/shell/brand-mark";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Textarea } from "@/components/ui/textarea";
import { ApiError, apiFetch } from "@/lib/api";
import type { FeedbackInput, Language, RatingKey } from "@/lib/types";
import { cn } from "@/lib/utils";
import { FEEDBACK_STRINGS } from "./strings";

const RATING_KEYS: RatingKey[] = ["usefulness", "speed", "clarity", "trust"];
const LANGUAGE_CHOICES: { value: Language; label: string }[] = [
  { value: "en", label: "English" },
  { value: "fr", label: "Français" },
  { value: "ar", label: "العربية" },
];
const MAX_COMMENTS = 2000;

type Ratings = Partial<Record<RatingKey, number>>;

/** Five numbered choices that behave like one radio group (arrow keys move). */
function RatingScale({
  name,
  value,
  onChange,
  legend,
  hint,
  low,
  high,
  invalid,
}: {
  name: RatingKey;
  value: number | undefined;
  onChange: (v: number) => void;
  legend: string;
  hint: string;
  low: string;
  high: string;
  invalid: boolean;
}) {
  const hintId = `${name}-hint`;
  return (
    <fieldset className="space-y-2" aria-describedby={hintId} aria-invalid={invalid || undefined}>
      <legend className="text-base font-semibold">{legend}</legend>
      <p id={hintId} className="text-sm text-muted-foreground">
        {hint}
      </p>
      <div className="flex flex-wrap gap-2" data-testid={`rating-${name}`}>
        {[1, 2, 3, 4, 5].map((n) => (
          <label
            key={n}
            className={cn(
              "flex h-12 min-w-12 cursor-pointer items-center justify-center rounded-md border-2 px-3 text-lg font-semibold transition-colors",
              "has-[:focus-visible]:outline-2 has-[:focus-visible]:outline-offset-2 has-[:focus-visible]:outline-ring",
              value === n
                ? "border-foreground bg-foreground text-background"
                : "border-input bg-card hover:border-foreground/60",
              invalid && value == null && "border-destructive/70",
            )}
          >
            <input
              type="radio"
              name={name}
              value={n}
              checked={value === n}
              onChange={() => onChange(n)}
              className="sr-only"
              aria-label={n === 1 ? `1 (${low})` : n === 5 ? `5 (${high})` : String(n)}
            />
            <span aria-hidden="true">{n}</span>
          </label>
        ))}
      </div>
      <div className="flex max-w-[18.5rem] justify-between text-xs text-muted-foreground" aria-hidden="true">
        <span>1 · {low}</span>
        <span>5 · {high}</span>
      </div>
    </fieldset>
  );
}

/** The participant feedback form (public, no login). Consent is required. */
export function FeedbackForm() {
  const [lang, setLang] = useState<Language>("en");
  const s = FEEDBACK_STRINGS[lang];
  const [ratings, setRatings] = useState<Ratings>({});
  const [again, setAgain] = useState<boolean | null>(null);
  const [alias, setAlias] = useState("");
  const [comments, setComments] = useState("");
  const [consent, setConsent] = useState(false);
  const [errors, setErrors] = useState<{
    consent?: string;
    ratings?: string;
    again?: string;
    server?: string;
  }>({});
  const [busy, setBusy] = useState(false);
  const [sent, setSent] = useState(false);
  const consentRef = useRef<HTMLInputElement>(null);
  const firstFieldRef = useRef<HTMLDivElement>(null);
  const thanksRef = useRef<HTMLHeadingElement>(null);

  // ?lang=fr|ar opens the form in that language (a link the team can share).
  useEffect(() => {
    const requested = new URLSearchParams(window.location.search).get("lang");
    if (requested === "fr" || requested === "ar" || requested === "en") {
      // Reading the URL is only possible in the browser, after hydration.
      // eslint-disable-next-line react-hooks/set-state-in-effect
      setLang(requested);
    }
  }, []);

  useEffect(() => {
    if (sent) thanksRef.current?.focus();
  }, [sent]);

  function reset() {
    setRatings({});
    setAgain(null);
    setAlias("");
    setComments("");
    setConsent(false);
    setErrors({});
    setSent(false);
  }

  async function submit(e: FormEvent) {
    e.preventDefault();
    const next: typeof errors = {};
    // Consent first: without it nothing is sent to the server at all.
    if (!consent) next.consent = s.consentRequired;
    if (RATING_KEYS.some((k) => ratings[k] == null)) next.ratings = s.ratingsRequired;
    if (again === null) next.again = s.againRequired;
    setErrors(next);
    if (next.consent) {
      consentRef.current?.focus();
      return;
    }
    if (next.ratings || next.again) {
      firstFieldRef.current?.querySelector<HTMLInputElement>("input")?.focus();
      return;
    }

    const body: FeedbackInput = {
      consent: true,
      language: lang,
      ratings: ratings as Record<RatingKey, number>,
      would_use_again: again === true,
      ...(alias.trim() ? { alias: alias.trim() } : {}),
      ...(comments.trim() ? { comments: comments.trim() } : {}),
    };
    setBusy(true);
    try {
      await apiFetch("/api/feedback", { method: "POST", json: body, allowUnauthorized: true });
      setSent(true);
    } catch (err) {
      setErrors({
        server:
          err instanceof ApiError && err.status === 429
            ? "Too many forms from this network. Please try again later."
            : err instanceof Error
              ? err.message
              : "Could not send.",
      });
    } finally {
      setBusy(false);
    }
  }

  return (
    <Direction.Provider dir={s.dir}>
      <div lang={lang} dir={s.dir} className="min-h-dvh" data-testid="feedback-root">
        <header className="border-b border-border bg-sidebar">
          <div className="mx-auto flex max-w-3xl flex-wrap items-center justify-between gap-3 px-5 py-4">
            <span className="flex items-center gap-2.5" dir="ltr" lang="en">
              <BrandMark />
              <span className="text-lg font-bold tracking-tight">Blinder</span>
            </span>
            <fieldset className="flex flex-wrap items-center gap-1.5">
              <legend className="sr-only">{s.languageLabel}</legend>
              {LANGUAGE_CHOICES.map((l) => (
                <label
                  key={l.value}
                  lang={l.value}
                  className={cn(
                    "cursor-pointer rounded-md border px-3 py-1.5 text-sm font-medium",
                    "has-[:focus-visible]:outline-2 has-[:focus-visible]:outline-offset-2 has-[:focus-visible]:outline-ring",
                    lang === l.value
                      ? "border-foreground bg-foreground text-background"
                      : "border-border hover:border-foreground/60",
                  )}
                >
                  <input
                    type="radio"
                    name="form-language"
                    value={l.value}
                    checked={lang === l.value}
                    onChange={() => setLang(l.value)}
                    className="sr-only"
                  />
                  {l.label}
                </label>
              ))}
            </fieldset>
          </div>
        </header>

        <main className="mx-auto max-w-3xl px-5 py-10">
          {sent ? (
            <div className="rounded-lg border border-border bg-card p-8" role="status">
              <CheckCircle2Icon className="size-8 text-ok" aria-hidden="true" />
              <h1 ref={thanksRef} tabIndex={-1} className="mt-3 text-2xl font-bold outline-none">
                {s.thanksTitle}
              </h1>
              <p className="mt-2 text-lg text-muted-foreground">{s.thanksBody}</p>
              <Button variant="outline" className="mt-6" onClick={reset}>
                {s.another}
              </Button>
            </div>
          ) : (
            <>
              <h1 className="text-[1.9rem] leading-tight font-bold">{s.title}</h1>
              <p className="mt-3 max-w-prose text-lg text-muted-foreground">{s.intro}</p>

              <form onSubmit={submit} noValidate className="mt-10 space-y-10" aria-label={s.title}>
                <section className="space-y-6" aria-labelledby="ratings-title">
                  <div>
                    <h2 id="ratings-title" className="text-xl font-bold">
                      {s.ratingsLegend}
                    </h2>
                    <p className="text-sm text-muted-foreground">{s.ratingScale}</p>
                  </div>
                  <div ref={firstFieldRef} className="space-y-7">
                    {RATING_KEYS.map((k) => (
                      <RatingScale
                        key={k}
                        name={k}
                        value={ratings[k]}
                        onChange={(v) => setRatings((r) => ({ ...r, [k]: v }))}
                        legend={s.ratings[k].label}
                        hint={s.ratings[k].hint}
                        low={s.low}
                        high={s.high}
                        invalid={Boolean(errors.ratings)}
                      />
                    ))}
                  </div>
                  {errors.ratings && (
                    <p role="alert" className="font-medium text-destructive">
                      {errors.ratings}
                    </p>
                  )}
                </section>

                <fieldset className="space-y-3">
                  <legend className="text-xl font-bold">{s.againLegend}</legend>
                  <div className="flex flex-wrap gap-2">
                    {[
                      { v: true, label: s.yes },
                      { v: false, label: s.no },
                    ].map((o) => (
                      <label
                        key={String(o.v)}
                        className={cn(
                          "flex h-12 min-w-24 cursor-pointer items-center justify-center rounded-md border-2 px-5 text-lg font-semibold",
                          "has-[:focus-visible]:outline-2 has-[:focus-visible]:outline-offset-2 has-[:focus-visible]:outline-ring",
                          again === o.v
                            ? "border-foreground bg-foreground text-background"
                            : "border-input bg-card hover:border-foreground/60",
                        )}
                      >
                        <input
                          type="radio"
                          name="would-use-again"
                          checked={again === o.v}
                          onChange={() => setAgain(o.v)}
                          className="sr-only"
                        />
                        {o.label}
                      </label>
                    ))}
                  </div>
                  {errors.again && (
                    <p role="alert" className="font-medium text-destructive">
                      {errors.again}
                    </p>
                  )}
                </fieldset>

                <div className="space-y-2">
                  <label htmlFor="alias" className="block text-base font-semibold">
                    {s.alias}
                  </label>
                  <p id="alias-hint" className="text-sm text-muted-foreground">
                    {s.aliasHint}
                  </p>
                  <Input
                    id="alias"
                    value={alias}
                    onChange={(e) => setAlias(e.target.value)}
                    maxLength={20}
                    autoComplete="off"
                    aria-describedby="alias-hint"
                    className="h-11 max-w-48 text-base"
                    dir="ltr"
                  />
                </div>

                <div className="space-y-2">
                  <label htmlFor="comments" className="block text-base font-semibold">
                    {s.comments}
                  </label>
                  <p id="comments-hint" className="text-sm text-muted-foreground">
                    {s.commentsHint}
                  </p>
                  <Textarea
                    id="comments"
                    value={comments}
                    onChange={(e) => setComments(e.target.value.slice(0, MAX_COMMENTS))}
                    maxLength={MAX_COMMENTS}
                    rows={5}
                    aria-describedby="comments-hint comments-count"
                    className="min-h-32 text-base"
                    dir="auto"
                  />
                  <p id="comments-count" className="tabular text-xs text-muted-foreground">
                    {s.charsLeft(MAX_COMMENTS - comments.length)}
                  </p>
                </div>

                <section
                  className={cn(
                    "space-y-3 rounded-lg border-2 bg-card p-5",
                    errors.consent ? "border-destructive" : "border-border",
                  )}
                  aria-labelledby="consent-title"
                >
                  <h2 id="consent-title" className="text-xl font-bold">
                    {s.consentTitle}
                  </h2>
                  <p id="consent-body" className="text-muted-foreground">
                    {s.consentBody}
                  </p>
                  <label className="flex cursor-pointer items-start gap-3 text-base font-medium">
                    <input
                      ref={consentRef}
                      type="checkbox"
                      checked={consent}
                      onChange={(e) => {
                        setConsent(e.target.checked);
                        if (e.target.checked) setErrors((er) => ({ ...er, consent: undefined }));
                      }}
                      aria-describedby={errors.consent ? "consent-error consent-body" : "consent-body"}
                      aria-invalid={errors.consent ? true : undefined}
                      className="mt-0.5 size-6 shrink-0 cursor-pointer accent-[var(--foreground)]"
                      data-testid="consent"
                    />
                    <span>{s.consentLabel}</span>
                  </label>
                  {errors.consent && (
                    <p id="consent-error" role="alert" className="font-medium text-destructive">
                      {errors.consent}
                    </p>
                  )}
                </section>

                {errors.server && (
                  <p role="alert" className="font-medium text-destructive">
                    {errors.server}
                  </p>
                )}

                <Button type="submit" size="lg" className="h-12 px-6 text-base" disabled={busy}>
                  {busy && <LoaderCircleIcon className="animate-spin" />}
                  {busy ? s.sending : s.submit}
                </Button>
              </form>
            </>
          )}
          <p className="mt-16 border-t border-border pt-5 text-sm text-muted-foreground">{s.helper}</p>
        </main>
      </div>
    </Direction.Provider>
  );
}
