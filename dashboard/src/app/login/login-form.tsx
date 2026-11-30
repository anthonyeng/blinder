"use client";

import { ArrowRightIcon, LoaderCircleIcon } from "lucide-react";
import { useEffect, useRef, useState, type FormEvent } from "react";
import { ApiError, apiBase, apiFetch } from "@/lib/api";
import { cn } from "@/lib/utils";

function nextPath(): string {
  const raw = new URLSearchParams(window.location.search).get("next");
  // Only same-site paths; never an absolute URL.
  return raw && raw.startsWith("/") && !raw.startsWith("//") ? raw : "/";
}

export function LoginForm() {
  const [password, setPassword] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const inputRef = useRef<HTMLInputElement>(null);

  // Already signed in? Skip the form.
  useEffect(() => {
    apiFetch("/api/auth/me", { allowUnauthorized: true })
      .then(() => window.location.replace(nextPath()))
      .catch(() => undefined);
  }, []);

  async function submit(e: FormEvent) {
    e.preventDefault();
    if (!password) {
      setError("Enter the password.");
      inputRef.current?.focus();
      return;
    }
    setBusy(true);
    setError(null);
    try {
      await apiFetch("/api/auth/login", {
        method: "POST",
        json: { password },
        allowUnauthorized: true,
      });
      window.location.replace(nextPath());
    } catch (err) {
      setBusy(false);
      if (err instanceof ApiError && err.status === 401) setError("That password is not right.");
      else if (err instanceof ApiError && err.status === 429)
        setError("Too many attempts. Wait a minute and try again.");
      else if (err instanceof ApiError && err.status === 0)
        setError(`Cannot reach the Sighter server at ${apiBase()}.`);
      else setError(err instanceof Error ? err.message : "Sign-in failed.");
      inputRef.current?.select();
    }
  }

  return (
    <form onSubmit={submit} className="mt-8 text-start" noValidate>
      <label htmlFor="password" className="sr-only">
        Dashboard password
      </label>
      <div
        className={cn(
          "flex items-center rounded-xl bg-card shadow-card ring-1 transition-shadow focus-within:ring-2",
          error ? "ring-destructive" : "ring-border focus-within:ring-primary",
        )}
      >
        <input
          ref={inputRef}
          id="password"
          name="password"
          type="password"
          placeholder="Password"
          autoComplete="current-password"
          autoFocus
          value={password}
          onChange={(e) => {
            setPassword(e.target.value);
            if (error) setError(null);
          }}
          aria-invalid={error ? true : undefined}
          aria-describedby={error ? "login-error" : undefined}
          className="h-12 min-w-0 flex-1 rounded-xl bg-transparent px-4 text-[1.0625rem] outline-none placeholder:text-muted-foreground"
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
      <p
        id="login-error"
        role="alert"
        className={cn("mt-3 min-h-5 text-center text-sm", error ? "text-destructive" : "invisible")}
      >
        {error ?? "\u00a0"}
      </p>
    </form>
  );
}
