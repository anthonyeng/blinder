"use client";

import {
  ClipboardListIcon,
  ExternalLinkIcon,
  ImagesIcon,
  LogOutIcon,
  MessageSquareTextIcon,
  RadioIcon,
  RefreshCwIcon,
  UsersIcon,
  type LucideIcon,
} from "lucide-react";
import Link from "next/link";
import { usePathname } from "next/navigation";
import { useCallback, useEffect, useState, type ReactNode } from "react";
import { Button } from "@/components/ui/button";
import { AccountsProvider } from "@/lib/accounts";
import { ApiError, apiBase, apiFetch } from "@/lib/api";
import { cn } from "@/lib/utils";
import { WsProvider } from "@/lib/ws";
import { AccountPicker } from "./account-picker";
import { Wordmark } from "./brand-mark";
import { ConnectionIndicator } from "./connection-indicator";
import { MemoryGauge } from "./memory-gauge";
import { ThemeToggle } from "./theme-toggle";

interface NavItem {
  href: string;
  label: string;
  icon: LucideIcon;
}

const NAV: NavItem[] = [
  { href: "/live", label: "Live", icon: RadioIcon },
  { href: "/timeline", label: "Timeline", icon: ImagesIcon },
  { href: "/questions", label: "Questions", icon: MessageSquareTextIcon },
  { href: "/accounts", label: "Accounts", icon: UsersIcon },
  { href: "/feedback/results", label: "Feedback", icon: ClipboardListIcon },
];

function isActive(pathname: string, href: string) {
  return pathname === href || pathname.startsWith(`${href}/`);
}

function NavLinks({ orientation }: { orientation: "vertical" | "horizontal" }) {
  const pathname = usePathname();
  return (
    <ul className={cn(orientation === "vertical" ? "flex flex-col gap-0.5" : "flex flex-wrap gap-1")}>
      {NAV.map(({ href, label, icon: Icon }) => {
        const active = isActive(pathname, href);
        return (
          <li key={href}>
            <Link
              href={href}
              aria-current={active ? "page" : undefined}
              className={cn(
                "relative flex items-center gap-2.5 rounded-md px-3 py-2 text-[0.95rem] transition-colors",
                "hover:bg-sidebar-accent hover:text-sidebar-accent-foreground",
                active
                  ? "bg-sidebar-accent font-semibold text-sidebar-accent-foreground"
                  : "text-muted-foreground",
                orientation === "vertical" &&
                  active &&
                  "before:absolute before:inset-y-2 before:start-0 before:w-[3px] before:rounded-full before:bg-tactile",
              )}
            >
              <Icon className="size-4 shrink-0" aria-hidden="true" />
              <span className="whitespace-nowrap">{label}</span>
            </Link>
          </li>
        );
      })}
    </ul>
  );
}

function SignOutButton({ compact = false }: { compact?: boolean }) {
  const [busy, setBusy] = useState(false);
  async function signOut() {
    setBusy(true);
    try {
      await apiFetch("/api/auth/logout", { method: "POST", allowUnauthorized: true });
    } catch {
      // signing out locally is enough if the server is unreachable
    }
    // Full page load on purpose: it drops the socket and every cached list.
    // eslint-disable-next-line @next/next/no-location-assign-relative-destination
    window.location.assign("/login");
  }
  return (
    <Button
      variant="ghost"
      size={compact ? "icon" : "default"}
      onClick={signOut}
      disabled={busy}
      aria-label="Sign out"
      title="Sign out"
    >
      <LogOutIcon />
      {!compact && <span>Sign out</span>}
    </Button>
  );
}

type GateState = { kind: "checking" } | { kind: "ok" } | { kind: "unreachable"; message: string };

/**
 * Confirms the admin session before showing any console page. The page is mounted
 * straight away (so its requests start in parallel) but stays hidden until the
 * check passes; a 401 anywhere sends the browser to /login.
 */
function AuthGate({ children }: { children: ReactNode }) {
  const [state, setState] = useState<GateState>({ kind: "checking" });

  const check = useCallback(async () => {
    try {
      await apiFetch("/api/auth/me");
      setState({ kind: "ok" });
    } catch (err) {
      if (err instanceof ApiError && err.status === 401) return; // redirecting to /login
      setState({
        kind: "unreachable",
        message: err instanceof Error ? err.message : "Cannot reach the Sighter server.",
      });
    }
  }, []);

  useEffect(() => {
    // Initial session check; the state update happens after the request resolves.
    // eslint-disable-next-line react-hooks/set-state-in-effect
    void check();
  }, [check]);

  return (
    <>
      {state.kind === "checking" && (
        <p className="sr-only" role="status">
          Checking your session…
        </p>
      )}
      {state.kind === "unreachable" && (
        <div className="mx-auto max-w-lg px-6 py-24" role="alert">
          <h1 className="text-2xl font-bold">The Sighter server is not answering</h1>
          <p className="mt-3 text-muted-foreground">
            The dashboard tried <span className="font-mono text-foreground">{apiBase()}</span>. Start it with{" "}
            <span className="font-mono text-foreground">make up</span>, then try again.
          </p>
          <p className="mt-2 text-sm text-muted-foreground">{state.message}</p>
          <Button
            className="mt-6"
            onClick={() => {
              setState({ kind: "checking" });
              void check();
            }}
          >
            <RefreshCwIcon /> Try again
          </Button>
        </div>
      )}
      <div hidden={state.kind !== "ok"}>{children}</div>
    </>
  );
}

export function ConsoleShell({ children }: { children: ReactNode }) {
  return (
    <AuthGate>
      <WsProvider>
        <AccountsProvider>
          <a
            href="#main"
            className="sr-only z-50 rounded-md bg-primary px-3 py-2 text-primary-foreground focus:not-sr-only focus:fixed focus:start-3 focus:top-3"
          >
            Skip to content
          </a>
          <div className="min-h-dvh lg:grid lg:grid-cols-[16rem_minmax(0,1fr)]">
            {/* Desktop sidebar */}
            <aside className="ink hidden border-e border-sidebar-border bg-sidebar lg:block">
              <div className="sticky top-0 flex h-dvh flex-col gap-6 overflow-y-auto px-4 py-5">
                <Link href="/live" className="rounded-md px-1 py-1" aria-label="Sighter — live view">
                  <Wordmark />
                </Link>
                <nav aria-label="Main">
                  <NavLinks orientation="vertical" />
                </nav>
                <AccountPicker id="account-picker-side" className="px-1" />
                <div className="mt-auto space-y-5">
                  <MemoryGauge />
                  <ConnectionIndicator />
                  <Link
                    href="/feedback"
                    target="_blank"
                    className="flex min-h-7 items-center gap-1.5 text-sm text-muted-foreground underline-offset-4 hover:text-foreground hover:underline"
                  >
                    Participant form
                    <ExternalLinkIcon className="size-3.5" aria-hidden="true" />
                    <span className="sr-only">(opens in a new tab)</span>
                  </Link>
                  <div className="flex items-center justify-between gap-2 border-t border-sidebar-border pt-4">
                    <SignOutButton />
                    <ThemeToggle />
                  </div>
                </div>
              </div>
            </aside>

            <div className="flex min-w-0 flex-col">
              {/* Tablet / narrow header */}
              <header className="ink border-b border-sidebar-border bg-sidebar lg:hidden">
                <div className="flex flex-wrap items-center justify-between gap-3 px-4 py-3">
                  <Link href="/live" className="rounded-md" aria-label="Sighter — live view">
                    <Wordmark />
                  </Link>
                  <div className="flex flex-wrap items-center gap-2">
                    <ConnectionIndicator />
                    <ThemeToggle />
                    <SignOutButton compact />
                  </div>
                </div>
                <nav aria-label="Main" className="px-3 pb-3">
                  <NavLinks orientation="horizontal" />
                </nav>
                <AccountPicker id="account-picker-top" className="max-w-sm px-4 pb-3" />
              </header>
              <main id="main" tabIndex={-1} className="min-w-0 flex-1 outline-none">
                {children}
              </main>
            </div>
          </div>
        </AccountsProvider>
      </WsProvider>
    </AuthGate>
  );
}

/** Title block at the top of each console page. */
export function PageHeader({
  title,
  description,
  actions,
}: {
  title: string;
  description?: ReactNode;
  actions?: ReactNode;
}) {
  return (
    <div className="flex flex-wrap items-end justify-between gap-x-6 gap-y-3 px-4 pt-6 pb-2 sm:px-6 lg:pt-8">
      <div className="min-w-0">
        <h1 className="text-[1.75rem] leading-tight font-bold tracking-[-0.02em]">{title}</h1>
        {description && <p className="mt-1 max-w-prose text-muted-foreground">{description}</p>}
      </div>
      {actions && <div className="flex flex-wrap items-center gap-2">{actions}</div>}
    </div>
  );
}
