"use client";

import {
  createContext,
  useCallback,
  useContext,
  useEffect,
  useMemo,
  useState,
  useSyncExternalStore,
  type ReactNode,
} from "react";
import { apiJson } from "@/lib/api";
import type { Account, AccountAdmin, PhoneStatus } from "@/lib/types";

/** Value of the account picker that means "every account". */
export const ALL_ACCOUNTS = "all";
const STORAGE_KEY = "blinder.account";

// ------------------------------------------------------------------ chosen account
// The account the console shows, remembered in localStorage. A tiny external store so the
// first client render already knows it (no flash of "all accounts", no double fetch).

let chosen: string | undefined;
const chosenListeners = new Set<() => void>();

function readChosen(): string {
  if (chosen === undefined) {
    try {
      chosen = window.localStorage.getItem(STORAGE_KEY) || ALL_ACCOUNTS;
    } catch {
      chosen = ALL_ACCOUNTS; // private window, blocked storage: start with every account
    }
  }
  return chosen;
}

function writeChosen(value: string) {
  chosen = value;
  try {
    if (value === ALL_ACCOUNTS) window.localStorage.removeItem(STORAGE_KEY);
    else window.localStorage.setItem(STORAGE_KEY, value);
  } catch {
    // not remembered; still applied for this tab
  }
  chosenListeners.forEach((l) => l());
}

function subscribeChosen(listener: () => void) {
  chosenListeners.add(listener);
  return () => {
    chosenListeners.delete(listener);
  };
}

/** Empty during server rendering and hydration: the choice lives in the browser only. */
const UNKNOWN = "";

// ------------------------------------------------------------------ labels

/** "maya@example.com", or what to call an account whose email Apple hid. */
export function accountTitle(a: Pick<Account, "email"> | null | undefined): string {
  return a?.email ?? "Apple ID, email hidden";
}

/** One line for pickers and badges: name and email when both exist. */
export function accountLabel(a: Pick<Account, "id" | "email" | "name"> | null | undefined): string {
  if (!a) return "Unknown account";
  if (a.email && a.name) return `${a.name} · ${a.email}`;
  if (a.email) return a.email;
  if (a.name) return `${a.name} (Apple ID, email hidden)`;
  return `Apple ID, email hidden · ${a.id.slice(0, 8)}`;
}

/** Does an item (frame, question, alert) belong to the account being shown? */
export function belongsTo(userId: string | null | undefined, accountId: string | null): boolean {
  return accountId === null || userId === accountId;
}

/** Adds `user_id=` to an API path when one account is chosen. */
export function withAccount(path: string, accountId: string | null): string {
  if (!accountId) return path;
  return `${path}${path.includes("?") ? "&" : "?"}user_id=${encodeURIComponent(accountId)}`;
}

/**
 * The phone the Live page shows: the chosen account's (connected first), or with every
 * account the first connected phone.
 */
export function pickPhone(phones: PhoneStatus[] | undefined, accountId: string | null): PhoneStatus | null {
  const candidates = (phones ?? []).filter((p) => accountId === null || p.user_id === accountId);
  return candidates.find((p) => p.connected) ?? candidates[0] ?? null;
}

// ------------------------------------------------------------------ context

interface AccountsValue {
  /**
   * False during server rendering and hydration, until the browser has read the remembered
   * account. Lists that load by account wait for it, so they never load "every account" first.
   */
  ready: boolean;
  /** The account the console shows, or null for every account. */
  accountId: string | null;
  setAccountId: (id: string | null) => void;
  /** GET /api/accounts; null until it loads. */
  accounts: AccountAdmin[] | null;
  accountsError: string | null;
  reloadAccounts: () => void;
  /** Replace one account in the list (after a PATCH), or drop it (after a DELETE). */
  updateAccount: (account: AccountAdmin) => void;
  removeAccount: (id: string) => void;
  accountById: (id: string | null | undefined) => AccountAdmin | undefined;
}

const AccountsContext = createContext<AccountsValue | null>(null);

export function AccountsProvider({ children }: { children: ReactNode }) {
  const stored = useSyncExternalStore(subscribeChosen, readChosen, () => UNKNOWN);
  const [list, setList] = useState<{ items: AccountAdmin[] | null; error: string | null }>({
    items: null,
    error: null,
  });
  const [generation, setGeneration] = useState(0);

  useEffect(() => {
    let alive = true;
    apiJson<{ items: AccountAdmin[] }>("/api/accounts")
      .then((res) => alive && setList({ items: res.items, error: null }))
      .catch(
        (err: unknown) =>
          alive &&
          setList((l) => ({ ...l, error: err instanceof Error ? err.message : "Could not load accounts." })),
      );
    return () => {
      alive = false;
    };
  }, [generation]);

  const accountId = stored === UNKNOWN || stored === ALL_ACCOUNTS ? null : stored;

  // The remembered account was deleted (here or elsewhere): go back to every account.
  useEffect(() => {
    if (accountId && list.items && !list.items.some((a) => a.id === accountId)) writeChosen(ALL_ACCOUNTS);
  }, [accountId, list.items]);

  const setAccountId = useCallback((id: string | null) => writeChosen(id ?? ALL_ACCOUNTS), []);
  const reloadAccounts = useCallback(() => setGeneration((g) => g + 1), []);
  const updateAccount = useCallback((account: AccountAdmin) => {
    setList((l) => ({
      ...l,
      items: l.items ? l.items.map((a) => (a.id === account.id ? account : a)) : l.items,
    }));
  }, []);
  const removeAccount = useCallback((id: string) => {
    setList((l) => ({ ...l, items: l.items ? l.items.filter((a) => a.id !== id) : l.items }));
    if (readChosen() === id) writeChosen(ALL_ACCOUNTS);
  }, []);

  const ready = stored !== UNKNOWN;
  const value = useMemo<AccountsValue>(
    () => ({
      ready,
      accountId,
      setAccountId,
      accounts: list.items,
      accountsError: list.error,
      reloadAccounts,
      updateAccount,
      removeAccount,
      accountById: (id) => (id ? list.items?.find((a) => a.id === id) : undefined),
    }),
    [ready, accountId, setAccountId, list, reloadAccounts, updateAccount, removeAccount],
  );

  return <AccountsContext.Provider value={value}>{children}</AccountsContext.Provider>;
}

export function useAccounts(): AccountsValue {
  const value = useContext(AccountsContext);
  if (!value) throw new Error("useAccounts must be used inside <AccountsProvider>");
  return value;
}
