"use client";

import { ArrowRightIcon, LoaderCircleIcon } from "lucide-react";
import { useEffect, useRef, useState, type FormEvent } from "react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { ApiError, apiBase, apiFetch } from "@/lib/api";

function nextPath(): string {
  const raw = new URLSearchParams(window.location.search).get("next");
  // Only same-site paths; never an absolute URL.
  return raw && raw.startsWith("/") && !raw.startsWith("//") ? raw : "/live";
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
      setError("Enter the dashboard password.");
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
    <form onSubmit={submit} className="space-y-5" noValidate>
      <div className="space-y-2">
        <Label htmlFor="password" className="text-base">
          Dashboard password
        </Label>
        <Input
          ref={inputRef}
          id="password"
          name="password"
          type="password"
          autoComplete="current-password"
          autoFocus
          value={password}
          onChange={(e) => setPassword(e.target.value)}
          aria-invalid={error ? true : undefined}
          aria-describedby={error ? "login-error" : "login-hint"}
          className="h-11 text-base"
        />
        {error ? (
          <p id="login-error" role="alert" className="text-sm font-medium text-destructive">
            {error}
          </p>
        ) : (
          <p id="login-hint" className="text-sm text-muted-foreground">
            It is DASHBOARD_PASSWORD in the server&apos;s .env (printed by make env).
          </p>
        )}
      </div>
      <Button type="submit" size="lg" className="h-11 w-full text-base" disabled={busy}>
        {busy ? <LoaderCircleIcon className="animate-spin" /> : null}
        Sign in
        {!busy ? <ArrowRightIcon data-icon="inline-end" /> : null}
      </Button>
    </form>
  );
}
