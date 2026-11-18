"use client";

import {
  BanIcon,
  CircleCheckIcon,
  EyeIcon,
  KeyRoundIcon,
  LoaderCircleIcon,
  LogOutIcon,
  RefreshCwIcon,
  Trash2Icon,
} from "lucide-react";
import { useRouter } from "next/navigation";
import { useEffect, useRef, useState, type FormEvent } from "react";
import { toast } from "sonner";
import { PageHeader } from "@/components/shell/console-shell";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Checkbox } from "@/components/ui/checkbox";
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
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table";
import { accountTitle, useAccounts } from "@/lib/accounts";
import { ApiError, apiJson } from "@/lib/api";
import { ago, dateTime } from "@/lib/format";
import type { AccountAdmin, SignInMethod } from "@/lib/types";
import { useNow } from "@/lib/use-now";

type Action = "password" | "signout" | "disable" | "delete";

interface Pending {
  action: Action;
  account: AccountAdmin;
}

const MIN_PASSWORD = 8;

const METHOD_LABEL: Record<SignInMethod, string> = { apple: "Apple", password: "Email" };

function plural(n: number, word: string): string {
  return `${n} ${word}${n === 1 ? "" : "s"}`;
}

function errorText(err: unknown, fallback: string): string {
  return err instanceof Error ? err.message : fallback;
}

// ------------------------------------------------------------------ dialogs

/** Set a new password: the "forgot password" path until the server can send email. */
function PasswordForm({ account, onDone }: { account: AccountAdmin; onDone: (message: string) => void }) {
  const [password, setPassword] = useState("");
  const [show, setShow] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const inputRef = useRef<HTMLInputElement>(null);
  const { updateAccount, reloadAccounts } = useAccounts();

  if (!account.email) {
    return (
      <>
        <DialogHeader>
          <DialogTitle>No password for this account</DialogTitle>
          <DialogDescription>
            Apple hid this account&apos;s email, so there is no email address to sign in with. Its owner signs
            in with Apple only.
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

  async function submit(e: FormEvent) {
    e.preventDefault();
    if (password.length < MIN_PASSWORD) {
      setError(`Use at least ${MIN_PASSWORD} characters.`);
      inputRef.current?.focus();
      return;
    }
    setBusy(true);
    setError(null);
    try {
      await apiJson(`/api/accounts/${account.id}/password`, { method: "POST", json: { password } });
      const sign_in: SignInMethod[] = account.sign_in.includes("password")
        ? account.sign_in
        : [...account.sign_in, "password"];
      updateAccount({ ...account, devices: 0, sign_in });
      reloadAccounts();
      onDone(`New password saved for ${accountTitle(account)}. Every phone on the account was signed out.`);
    } catch (err) {
      setBusy(false);
      setError(
        err instanceof ApiError && err.status === 422
          ? `Use at least ${MIN_PASSWORD} characters.`
          : errorText(err, "Could not save the password."),
      );
      inputRef.current?.select();
    }
  }

  return (
    <form onSubmit={submit} noValidate className="grid gap-4">
      <DialogHeader>
        <DialogTitle>Reset the password for {accountTitle(account)}</DialogTitle>
        <DialogDescription>
          Saving signs out every phone on this account. Tell its owner the new password; they sign in with it
          and their email.
        </DialogDescription>
      </DialogHeader>
      <div className="space-y-2">
        <Label htmlFor="new-password">New password</Label>
        <Input
          ref={inputRef}
          id="new-password"
          name="new-password"
          type={show ? "text" : "password"}
          autoComplete="new-password"
          autoFocus
          value={password}
          onChange={(e) => setPassword(e.target.value)}
          aria-invalid={error ? true : undefined}
          aria-describedby={error ? "new-password-hint new-password-error" : "new-password-hint"}
          className="h-10"
        />
        <p id="new-password-hint" className="text-xs text-muted-foreground">
          At least {MIN_PASSWORD} characters.
        </p>
        {error && (
          <p id="new-password-error" role="alert" className="text-sm font-medium text-destructive">
            {error}
          </p>
        )}
        <div className="flex items-center gap-2 pt-1">
          <Checkbox id="show-password" checked={show} onCheckedChange={(v) => setShow(v === true)} />
          <Label htmlFor="show-password" className="font-normal">
            Show the password
          </Label>
        </div>
      </div>
      <DialogFooter>
        <DialogClose asChild>
          <Button type="button" variant="outline">
            Cancel
          </Button>
        </DialogClose>
        <Button type="submit" disabled={busy}>
          {busy && <LoaderCircleIcon className="animate-spin" />}
          Save new password
        </Button>
      </DialogFooter>
    </form>
  );
}

/** Sign out every phone, or disable the account: both ask once. */
function ConfirmForm({
  action,
  account,
  onDone,
}: {
  action: "signout" | "disable";
  account: AccountAdmin;
  onDone: (message: string) => void;
}) {
  const [busy, setBusy] = useState(false);
  const { updateAccount, reloadAccounts } = useAccounts();
  const title = accountTitle(account);

  async function confirm() {
    setBusy(true);
    try {
      if (action === "signout") {
        await apiJson(`/api/accounts/${account.id}/signout`, { method: "POST" });
        updateAccount({ ...account, devices: 0 });
        reloadAccounts();
        onDone(`Every phone on ${title} was signed out.`);
      } else {
        updateAccount(
          await apiJson<AccountAdmin>(`/api/accounts/${account.id}`, {
            method: "PATCH",
            json: { disabled: true },
          }),
        );
        onDone(`${title} is disabled. Its phones were signed out and nobody can sign in to it.`);
      }
    } catch (err) {
      setBusy(false);
      toast.error(errorText(err, "That did not work."));
    }
  }

  return (
    <>
      <DialogHeader>
        <DialogTitle>
          {action === "signout" ? `Sign out every phone on ${title}?` : `Disable ${title}?`}
        </DialogTitle>
        <DialogDescription>
          {action === "signout"
            ? `${plural(account.devices, "phone")} signed in right now. Each one goes back to its sign-in screen; the account and its data stay.`
            : "Every phone on this account is signed out at once, and nobody can sign in to it until you enable it again. Its frames and questions stay until they expire."}
        </DialogDescription>
      </DialogHeader>
      <DialogFooter>
        <DialogClose asChild>
          <Button variant="outline">Cancel</Button>
        </DialogClose>
        <Button variant={action === "disable" ? "destructive" : "default"} onClick={confirm} disabled={busy}>
          {busy && <LoaderCircleIcon className="animate-spin" />}
          {action === "signout" ? "Sign out phones" : "Disable account"}
        </Button>
      </DialogFooter>
    </>
  );
}

/** Delete an account and everything it stored. Asks for the email (or "delete") typed out. */
function DeleteForm({ account, onDone }: { account: AccountAdmin; onDone: (message: string) => void }) {
  const [typed, setTyped] = useState("");
  const [busy, setBusy] = useState(false);
  const { removeAccount } = useAccounts();
  const word = account.email ?? "delete";
  const matches = typed.trim().toLowerCase() === word.toLowerCase();
  const title = accountTitle(account);

  async function submit(e: FormEvent) {
    e.preventDefault();
    if (!matches) return;
    setBusy(true);
    try {
      await apiJson(`/api/accounts/${account.id}`, { method: "DELETE" });
      removeAccount(account.id);
      onDone(`Deleted ${title} and everything it stored.`);
    } catch (err) {
      setBusy(false);
      toast.error(errorText(err, "Could not delete the account."));
    }
  }

  return (
    <form onSubmit={submit} className="grid gap-4">
      <DialogHeader>
        <DialogTitle>Delete {title}?</DialogTitle>
        <DialogDescription>
          This deletes the account and everything that came from it, at once: its{" "}
          {plural(account.frames, "frame")} (database rows, vectors and images),{" "}
          {plural(account.questions, "question")}, its door alerts and every signed-in phone. It cannot be
          undone.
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
          Delete account
        </Button>
      </DialogFooter>
    </form>
  );
}

// ------------------------------------------------------------------ page

export function AccountsView() {
  const { accounts, accountsError, reloadAccounts, updateAccount, setAccountId } = useAccounts();
  const [pending, setPending] = useState<Pending | null>(null);
  const [announcement, setAnnouncement] = useState("");
  const [enabling, setEnabling] = useState<string | null>(null);
  const listRef = useRef<HTMLElement>(null);
  const deleted = useRef(false);
  const router = useRouter();
  const now = useNow();

  // Fresh counts every time the page opens (the picker loaded the list earlier).
  useEffect(() => {
    reloadAccounts();
  }, [reloadAccounts]);

  function done(message: string) {
    deleted.current = pending?.action === "delete";
    setPending(null);
    setAnnouncement(message);
    toast.success(message);
  }

  async function enable(account: AccountAdmin) {
    setEnabling(account.id);
    try {
      updateAccount(
        await apiJson<AccountAdmin>(`/api/accounts/${account.id}`, {
          method: "PATCH",
          json: { disabled: false },
        }),
      );
      const message = `${accountTitle(account)} is enabled again. Its owner can sign in.`;
      setAnnouncement(message);
      toast.success(message);
    } catch (err) {
      toast.error(errorText(err, "Could not enable the account."));
    } finally {
      setEnabling(null);
    }
  }

  function view(account: AccountAdmin) {
    setAccountId(account.id);
    router.push("/live");
  }

  const loading = accounts === null && !accountsError;

  return (
    <>
      <PageHeader
        title="Accounts"
        description="People who signed in to the Sighter app, with Apple or with an email and password. Each account only ever sees its own camera."
        actions={
          <Button variant="outline" onClick={reloadAccounts}>
            <RefreshCwIcon /> Refresh
          </Button>
        }
      />
      <p className="sr-only" role="status" aria-live="polite" data-testid="accounts-announcement">
        {announcement}
      </p>
      <section
        ref={listRef}
        tabIndex={-1}
        className="px-3 py-4 outline-none sm:px-6"
        aria-label="Accounts list"
      >
        {accountsError && (
          <p role="alert" className="mb-4 text-destructive">
            {accountsError}{" "}
            <Button variant="link" className="h-auto p-0" onClick={reloadAccounts}>
              Retry
            </Button>
          </p>
        )}
        {accounts && accounts.length === 0 ? (
          <div className="mx-auto max-w-md py-16 text-center">
            <p className="text-lg font-semibold">No accounts yet</p>
            <p className="mt-1 text-muted-foreground">
              People create one in the Sighter app: Sign in with Apple, or an email and password.
            </p>
          </div>
        ) : (
          <Table className="min-w-[74rem]">
            <TableHeader>
              <TableRow className="hover:bg-transparent">
                <TableHead>Account</TableHead>
                <TableHead className="w-28">Sign-in</TableHead>
                <TableHead className="w-16">Plan</TableHead>
                <TableHead className="w-32">Created</TableHead>
                <TableHead className="w-24">Last seen</TableHead>
                <TableHead className="w-16 text-end">Phones</TableHead>
                <TableHead className="w-16 text-end">Frames</TableHead>
                <TableHead className="w-20 text-end">Questions</TableHead>
                <TableHead className="w-20">Status</TableHead>
                <TableHead className="w-[22rem]">Actions</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {(accounts ?? []).map((a) => {
                const title = accountTitle(a);
                const forWhom = <span className="sr-only"> for {title}</span>;
                return (
                  <TableRow key={a.id} data-testid="account-row" data-account-id={a.id} className="align-top">
                    <TableCell className="min-w-[14rem] py-3 whitespace-normal">
                      <p className="font-medium [overflow-wrap:anywhere]">{title}</p>
                      {a.name && <p className="text-sm text-muted-foreground">{a.name}</p>}
                      <p className="font-mono text-[0.7rem] text-muted-foreground">{a.id.slice(0, 8)}</p>
                    </TableCell>
                    <TableCell className="pt-3">
                      <ul className="flex flex-wrap gap-1" aria-label="Sign-in methods">
                        {a.sign_in.map((m) => (
                          <li key={m}>
                            <Badge variant="outline">{METHOD_LABEL[m] ?? m}</Badge>
                          </li>
                        ))}
                      </ul>
                    </TableCell>
                    <TableCell className="pt-3">
                      <Badge variant="secondary">{a.plan}</Badge>
                    </TableCell>
                    <TableCell className="tabular pt-3 font-mono text-xs">{dateTime(a.created_at)}</TableCell>
                    <TableCell className="tabular pt-3 font-mono text-xs" title={dateTime(a.last_seen_at)}>
                      {now ? ago(a.last_seen_at, now) : "—"}
                    </TableCell>
                    <TableCell className="tabular pt-3 text-end font-mono">{a.devices}</TableCell>
                    <TableCell className="tabular pt-3 text-end font-mono">{a.frames}</TableCell>
                    <TableCell className="tabular pt-3 text-end font-mono">{a.questions}</TableCell>
                    <TableCell className="pt-3">
                      {a.disabled ? (
                        <Badge variant="destructive">Disabled</Badge>
                      ) : (
                        <Badge variant="outline">Active</Badge>
                      )}
                    </TableCell>
                    <TableCell className="py-2.5 whitespace-normal">
                      <div className="flex flex-wrap gap-1.5">
                        <Button size="sm" variant="outline" onClick={() => view(a)}>
                          <EyeIcon /> View<span className="sr-only"> {title} in the console</span>
                        </Button>
                        <Button
                          size="sm"
                          variant="outline"
                          onClick={() => setPending({ action: "password", account: a })}
                        >
                          <KeyRoundIcon /> Reset password{forWhom}
                        </Button>
                        <Button
                          size="sm"
                          variant="outline"
                          onClick={() => setPending({ action: "signout", account: a })}
                        >
                          <LogOutIcon /> Sign out phones{forWhom}
                        </Button>
                        {a.disabled ? (
                          <Button
                            size="sm"
                            variant="outline"
                            onClick={() => enable(a)}
                            disabled={enabling === a.id}
                          >
                            <CircleCheckIcon /> Enable{forWhom}
                          </Button>
                        ) : (
                          <Button
                            size="sm"
                            variant="outline"
                            onClick={() => setPending({ action: "disable", account: a })}
                          >
                            <BanIcon /> Disable{forWhom}
                          </Button>
                        )}
                        <Button
                          size="sm"
                          variant="destructive"
                          onClick={() => setPending({ action: "delete", account: a })}
                        >
                          <Trash2Icon /> Delete{forWhom}
                        </Button>
                      </div>
                    </TableCell>
                  </TableRow>
                );
              })}
              {loading &&
                Array.from({ length: 3 }, (_, i) => (
                  <TableRow key={`s${i}`} className="hover:bg-transparent">
                    <TableCell colSpan={10}>
                      <Skeleton className="h-10 w-full" />
                    </TableCell>
                  </TableRow>
                ))}
            </TableBody>
          </Table>
        )}
        <p className="mt-4 max-w-prose text-sm text-muted-foreground">
          Plan is kept for payments, which come later; every account is on &ldquo;free&rdquo; for now. A
          forgotten password is reset here until the server can send email.
        </p>
      </section>

      <Dialog open={pending !== null} onOpenChange={(open) => !open && setPending(null)}>
        <DialogContent
          className="sm:max-w-md"
          onCloseAutoFocus={(e) => {
            // The deleted row's button is gone: put focus back on the list instead of the page body.
            if (deleted.current) {
              e.preventDefault();
              deleted.current = false;
              listRef.current?.focus();
            }
          }}
        >
          {pending?.action === "password" && <PasswordForm account={pending.account} onDone={done} />}
          {(pending?.action === "signout" || pending?.action === "disable") && (
            <ConfirmForm action={pending.action} account={pending.account} onDone={done} />
          )}
          {pending?.action === "delete" && <DeleteForm account={pending.account} onDone={done} />}
        </DialogContent>
      </Dialog>
    </>
  );
}
