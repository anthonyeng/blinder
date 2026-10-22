"use client";

import { ChevronDownIcon } from "lucide-react";
import { ALL_ACCOUNTS, accountLabel, useAccounts } from "@/lib/accounts";
import { cn } from "@/lib/utils";

/**
 * Which account the console shows. Live, Timeline and Questions follow it; "All accounts"
 * shows everyone's. A native <select>: keyboard and screen readers handle it natively.
 */
export function AccountPicker({ id, className }: { id: string; className?: string }) {
  const { accountId, setAccountId, accounts, accountsError } = useAccounts();
  const known = accountId === null || accounts?.some((a) => a.id === accountId);
  const hint =
    accounts === null
      ? accountsError
        ? "Could not load the accounts."
        : "Loading accounts…"
      : accounts.length === 0
        ? "No account yet: people create one in the app."
        : "Live, Timeline and Questions show this account.";

  return (
    <div className={cn("space-y-1.5", className)}>
      <label htmlFor={id} className="text-sm font-medium">
        Account
      </label>
      <div className="relative">
        <select
          id={id}
          data-testid="account-picker"
          value={accountId ?? ALL_ACCOUNTS}
          onChange={(e) => setAccountId(e.target.value === ALL_ACCOUNTS ? null : e.target.value)}
          aria-describedby={`${id}-hint`}
          className={cn(
            "h-9 w-full min-w-0 appearance-none truncate rounded-lg border border-input bg-background ps-2.5 pe-8 text-sm",
            "outline-none focus-visible:border-ring focus-visible:ring-3 focus-visible:ring-ring/50 dark:bg-input/30",
          )}
        >
          <option value={ALL_ACCOUNTS}>All accounts</option>
          {!known && accountId && <option value={accountId}>Account {accountId.slice(0, 8)}</option>}
          {accounts?.map((a) => (
            <option key={a.id} value={a.id}>
              {accountLabel(a)}
              {a.disabled ? " (disabled)" : ""}
            </option>
          ))}
        </select>
        <ChevronDownIcon
          className="pointer-events-none absolute end-2.5 top-1/2 size-4 -translate-y-1/2 text-muted-foreground"
          aria-hidden="true"
        />
      </div>
      <p id={`${id}-hint`} className="text-xs text-muted-foreground">
        {hint}
      </p>
    </div>
  );
}
