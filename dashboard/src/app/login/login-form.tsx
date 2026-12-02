"use client";

import { ArrowRightIcon, LoaderCircleIcon } from "lucide-react";
import Link from "next/link";
import { useEffect, useRef, useState, type FormEvent } from "react";
import { ApiError, apiBase, apiFetch, validationMessage } from "@/lib/api";
import { family, nextStep } from "@/lib/family";
import { safeNextPath } from "@/lib/safe-next";
import { cn } from "@/lib/utils";

/** The ?next= path the browser came from (same site only, see safeNextPath), or null. */
function requested(): string | null {
  return safeNextPath(new URLSearchParams(window.location.search).get("next"), window.location.origin);
}

/** Family pages: /home and /signup. Everything else is the team console. */
function isFamilyPath(path: string): boolean {
  return path === "/home" || path.startsWith("/home/") || path.startsWith("/signup");
}

/** Where a signed-in family member goes: back to a family page they asked for, else home. */
function familyDestination(done: boolean): string {
  if (!done) return "/signup";
  const next = requested();
  return next && isFamilyPath(next) ? next : "/home";
}

/** Where the team goes: back to the console page they asked for, else the overview. */
function teamDestination(): string {
  const next = requested();
  return next && !isFamilyPath(next) ? next : "/";
}

function failure(err: unknown, wrong: string): string {
  if (err instanceof ApiError && err.status === 401) return wrong;
  if (err instanceof ApiError && err.status === 403)
    return "This account signs in on the Blinder iPhone app.";
  if (err instanceof ApiError && err.status === 429) return "Too many attempts. Wait a minute and try again.";
  if (err instanceof ApiError && err.status === 0) return `Cannot reach the Blinder server at ${apiBase()}.`;
  const invalid = validationMessage(err);
  if (invalid) return invalid;
  return err instanceof Error ? err.message : "Sign-in failed.";
}

const FIELD =
  "h-12 w-full min-w-0 bg-transparent px-4 text-[1.0625rem] outline-none placeholder:text-muted-foreground";

/**
 * Family members sign in with their email and password and land on /home (or back in the
 * sign-up flow). The Blinder team signs in with the team password and lands on the console.
 */
export function LoginForm() {
  const [team, setTeam] = useState(false);
  const [email, setEmail] = useState("");
  const [password, setPassword] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const firstRef = useRef<HTMLInputElement>(null);

  // Sent here from a team page (e.g. ?next=/live)? Show the team password form first.
  useEffect(() => {
    const next = requested();
    // eslint-disable-next-line react-hooks/set-state-in-effect -- reads the URL once, after hydration
    if (next !== null && !isFamilyPath(next)) setTeam(true);
  }, []);

  // Already signed in? Skip the form, but only towards a page that session may open: a family
  // member sent here by a team page stays on this form (going back would bounce here again).
  useEffect(() => {
    let cancelled = false;
    (async () => {
      try {
        await apiFetch("/api/auth/me", { allowUnauthorized: true });
        if (!cancelled) window.location.replace(teamDestination());
        return;
      } catch {
        // not the team
      }
      try {
        const me = await family.me();
        const next = requested();
        if (!cancelled && (next === null || isFamilyPath(next))) {
          window.location.replace(familyDestination(nextStep(me) === "done"));
        }
      } catch {
        // signed out: show the form
      }
    })();
    return () => {
      cancelled = true;
    };
  }, []);

  useEffect(() => {
    firstRef.current?.focus();
  }, [team]);

  async function submit(e: FormEvent) {
    e.preventDefault();
    if ((!team && !email.trim()) || !password) {
      setError(team ? "Enter the team password." : "Enter your email and password.");
      return;
    }
    setBusy(true);
    setError(null);
    try {
      if (team) {
        await apiFetch("/api/auth/login", { method: "POST", json: { password }, allowUnauthorized: true });
        window.location.replace(teamDestination());
      } else {
        const me = await family.login({ email: email.trim(), password });
        window.location.replace(familyDestination(nextStep(me) === "done"));
      }
    } catch (err) {
      setBusy(false);
      setError(failure(err, team ? "That password is not right." : "Wrong email or password."));
    }
  }

  return (
    <form onSubmit={submit} className="mt-8 text-start" noValidate>
      <div
        className={cn(
          "divide-y divide-border overflow-hidden rounded-xl bg-card shadow-card ring-1 transition-shadow focus-within:ring-2",
          error ? "ring-destructive" : "ring-border focus-within:ring-primary",
        )}
      >
        {!team && (
          <>
            <label htmlFor="email" className="sr-only">
              Email
            </label>
            <input
              ref={firstRef}
              id="email"
              type="email"
              placeholder="Email"
              autoComplete="email"
              value={email}
              onChange={(e) => {
                setEmail(e.target.value);
                setError(null);
              }}
              className={FIELD}
            />
          </>
        )}
        <div className="flex items-center">
          <label htmlFor="password" className="sr-only">
            {team ? "Team password" : "Password"}
          </label>
          <input
            ref={team ? firstRef : undefined}
            id="password"
            type="password"
            placeholder={team ? "Team password" : "Password"}
            autoComplete="current-password"
            value={password}
            onChange={(e) => {
              setPassword(e.target.value);
              setError(null);
            }}
            aria-invalid={error ? true : undefined}
            aria-describedby={error ? "login-error" : undefined}
            className={FIELD}
          />
          <button
            type="submit"
            disabled={busy || !password}
            aria-label="Sign in"
            className="me-2 grid size-8 shrink-0 place-items-center rounded-full border border-border text-muted-foreground transition-colors enabled:border-primary enabled:bg-primary enabled:text-primary-foreground disabled:opacity-60"
          >
            {busy ? (
              <LoaderCircleIcon className="size-4 animate-spin" />
            ) : (
              <ArrowRightIcon className="size-4" />
            )}
          </button>
        </div>
      </div>
      <p
        id="login-error"
        role="alert"
        className={cn("mt-3 min-h-5 text-center text-sm", error ? "text-destructive" : "invisible")}
      >
        {error ?? " "}
      </p>
      <div className="mt-6 space-y-3 text-center text-[0.9375rem]">
        {!team && (
          <p className="text-muted-foreground">
            New to Blinder?{" "}
            <Link href="/signup" className="font-medium text-primary hover:underline">
              Get started
            </Link>
          </p>
        )}
        <button
          type="button"
          onClick={() => {
            setTeam(!team);
            setError(null);
            setPassword("");
          }}
          className="text-sm text-muted-foreground hover:text-foreground hover:underline"
        >
          {team ? "Sign in with your email instead" : "Blinder team sign-in"}
        </button>
      </div>
    </form>
  );
}
