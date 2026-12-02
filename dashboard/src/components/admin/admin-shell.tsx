"use client";

import {
  ArrowLeftIcon,
  ClipboardListIcon,
  GaugeIcon,
  LayoutGridIcon,
  RefreshCwIcon,
  ToggleRightIcon,
  UsersIcon,
  type LucideIcon,
} from "lucide-react";
import Link from "next/link";
import { usePathname } from "next/navigation";
import { Suspense, useCallback, useEffect, useState, type ReactNode } from "react";
import { Wordmark } from "@/components/shell/brand-mark";
import { ThemeToggle } from "@/components/shell/theme-toggle";
import { Button } from "@/components/ui/button";
import { ApiError, apiBase, apiFetch } from "@/lib/api";
import { cn } from "@/lib/utils";

const NAV: { href: string; label: string; icon: LucideIcon }[] = [
  { href: "/admin", label: "Overview", icon: LayoutGridIcon },
  { href: "/admin/users", label: "Users", icon: UsersIcon },
  { href: "/admin/costs", label: "AI cost & health", icon: GaugeIcon },
  { href: "/admin/features", label: "Feature switches", icon: ToggleRightIcon },
  { href: "/admin/audit", label: "Audit log", icon: ClipboardListIcon },
];

function isActive(pathname: string, href: string) {
  if (href === "/admin") return pathname === "/admin";
  return pathname === href || pathname.startsWith(`${href}/`);
}

function NavLinks({ orientation, pathname }: { orientation: "vertical" | "horizontal"; pathname: string }) {
  return (
    <ul className={cn(orientation === "vertical" ? "flex flex-col gap-px" : "flex flex-wrap gap-1")}>
      {NAV.map(({ href, label, icon: Icon }) => {
        const active = isActive(pathname, href);
        return (
          <li key={href}>
            <Link
              href={href}
              aria-current={active ? "page" : undefined}
              className={cn(
                "flex items-center gap-2.5 rounded-lg px-2.5 py-1.5 text-[0.9375rem] text-foreground transition-colors",
                orientation === "horizontal" && "rounded-full px-3",
                active ? "bg-sidebar-accent font-medium" : "hover:bg-sidebar-accent/60",
              )}
            >
              <Icon className="size-[1.1rem] shrink-0 text-primary" strokeWidth={2} aria-hidden="true" />
              <span className="whitespace-nowrap">{label}</span>
            </Link>
          </li>
        );
      })}
    </ul>
  );
}

/** The nav with the current page marked. The path is URL data, so it streams in (Suspense); until
 *  then the same links show unmarked. */
function ActiveNavLinks({ orientation }: { orientation: "vertical" | "horizontal" }) {
  const pathname = usePathname();
  return <NavLinks orientation={orientation} pathname={pathname} />;
}

function Nav({ orientation }: { orientation: "vertical" | "horizontal" }) {
  return (
    <Suspense fallback={<NavLinks orientation={orientation} pathname="" />}>
      <ActiveNavLinks orientation={orientation} />
    </Suspense>
  );
}

type GateState = { kind: "checking" } | { kind: "ok" } | { kind: "unreachable"; message: string };

/** The same team-session check as the console: a 401 sends the browser to /login?next=/admin… */
function AdminGate({ children }: { children: ReactNode }) {
  const [state, setState] = useState<GateState>({ kind: "checking" });

  const check = useCallback(async () => {
    try {
      await apiFetch("/api/auth/me");
      setState({ kind: "ok" });
    } catch (err) {
      if (err instanceof ApiError && err.status === 401) return; // redirecting to /login
      setState({
        kind: "unreachable",
        message: err instanceof Error ? err.message : "Cannot reach the Blinder server.",
      });
    }
  }, []);

  useEffect(() => {
    // eslint-disable-next-line react-hooks/set-state-in-effect -- the state changes after the request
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
          <h1 className="text-2xl font-bold">The Blinder server is not answering</h1>
          <p className="mt-3 text-muted-foreground">
            The admin panel tried <span className="text-foreground">{apiBase()}</span>. Check that the server
            is running, then try again.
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
      {/* Mounted at once (its requests start in parallel), shown once the session is confirmed. */}
      <div hidden={state.kind !== "ok"}>{children}</div>
    </>
  );
}

function BackToConsole({ className }: { className?: string }) {
  return (
    <Link
      href="/"
      className={cn(
        "inline-flex min-h-7 items-center gap-1.5 text-sm text-muted-foreground underline-offset-4 hover:text-foreground hover:underline",
        className,
      )}
    >
      <ArrowLeftIcon className="size-3.5" aria-hidden="true" />
      Team console
    </Link>
  );
}

/** The admin area: its own sidebar, behind the team sign-in. */
export function AdminShell({ children }: { children: ReactNode }) {
  return (
    <AdminGate>
      <a
        href="#main"
        className="sr-only z-50 rounded-md bg-primary px-3 py-2 text-primary-foreground focus:not-sr-only focus:fixed focus:start-3 focus:top-3"
      >
        Skip to content
      </a>
      <div className="min-h-dvh lg:grid lg:grid-cols-[15rem_minmax(0,1fr)]">
        <aside className="material hidden border-e border-sidebar-border lg:block">
          <div className="sticky top-0 flex h-dvh flex-col gap-6 overflow-y-auto px-3 py-5">
            <Link href="/admin" className="rounded-lg px-2 py-1" aria-label="Blinder admin — overview">
              <Wordmark />
              <span className="mt-1 block text-xs font-semibold tracking-[0.08em] text-muted-foreground uppercase">
                Admin
              </span>
            </Link>
            <nav aria-label="Admin">
              <Nav orientation="vertical" />
            </nav>
            <div className="mt-auto flex items-center justify-between gap-2 border-t border-sidebar-border px-2 pt-4">
              <BackToConsole />
              <ThemeToggle />
            </div>
          </div>
        </aside>
        <div className="flex min-w-0 flex-col">
          <header className="material sticky top-0 z-30 border-b border-sidebar-border lg:hidden">
            <div className="flex flex-wrap items-center justify-between gap-3 px-4 py-3">
              <Link href="/admin" className="flex items-baseline gap-2 rounded-md" aria-label="Blinder admin">
                <Wordmark />
                <span className="text-xs font-semibold tracking-[0.08em] text-muted-foreground uppercase">
                  Admin
                </span>
              </Link>
              <div className="flex items-center gap-3">
                <BackToConsole />
                <ThemeToggle />
              </div>
            </div>
            <nav aria-label="Admin" className="px-3 pb-3">
              <Nav orientation="horizontal" />
            </nav>
          </header>
          <main id="main" tabIndex={-1} className="min-w-0 flex-1 outline-none">
            {children}
          </main>
        </div>
      </div>
    </AdminGate>
  );
}
