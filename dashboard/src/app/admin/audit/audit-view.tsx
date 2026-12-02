"use client";

import Link from "next/link";
import { useEffect, useState, type FormEvent } from "react";
import { AdminHeader, LoadError, PageBody } from "@/components/admin/bits";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table";
import { actionLabel, type AuditEntry, type AuditPage, useAdmin } from "@/lib/admin";
import { apiJson } from "@/lib/api";
import { dateTime } from "@/lib/format";

const PAGE = 50;

/** The details worth reading in one line (never a password: the server does not log it). */
function summary(a: AuditEntry): string {
  const d = a.details;
  const parts: string[] = [];
  if (typeof d.key === "string") parts.push(`${d.key}: ${d.from ?? "?"} → ${d.to ?? "?"} (${d.scope ?? ""})`);
  if (typeof d.days === "number") parts.push(`${d.days} days`);
  const to = d.to as Record<string, unknown> | undefined;
  if (to && typeof to === "object" && typeof to.status === "string") {
    parts.push(
      `now ${to.status}${to.trial_ends_at ? `, trial ends ${dateTime(String(to.trial_ends_at))}` : ""}`,
    );
  }
  if (typeof d.phones_signed_out === "number") parts.push(`${d.phones_signed_out} phone(s) signed out`);
  if (typeof d.frames === "number") parts.push(`${d.frames} frame(s) deleted`);
  if (typeof d.note === "string" && d.note) parts.push(`“${d.note}”`);
  return parts.join(" · ");
}

export function AuditView() {
  const [action, setAction] = useState("");
  const [typedUser, setTypedUser] = useState("");
  const [user, setUser] = useState("");
  const [older, setOlder] = useState<AuditEntry[]>([]);
  const [next, setNext] = useState<number | null>(null);
  const [loadingMore, setLoadingMore] = useState(false);
  const params = new URLSearchParams({ limit: String(PAGE) });
  if (action) params.set("action", action);
  if (user) params.set("user", user);
  const query = params.toString();
  const { data, error, reload } = useAdmin<AuditPage>(`/api/admin/audit?${query}`);

  // A new first page (filter changed or refreshed): forget the older pages loaded before.
  useEffect(() => {
    // eslint-disable-next-line react-hooks/set-state-in-effect -- resets paging when the first page changes
    setOlder([]);
    setNext(data?.next_before_id ?? null);
  }, [data]);

  async function more() {
    if (next == null) return;
    setLoadingMore(true);
    try {
      const page = await apiJson<AuditPage>(`/api/admin/audit?${query}&before_id=${next}`);
      setOlder((rows) => [...rows, ...page.items]);
      setNext(page.next_before_id);
    } finally {
      setLoadingMore(false);
    }
  }

  function filterUser(e: FormEvent) {
    e.preventDefault();
    setUser(typedUser.trim());
  }

  const rows = [...(data?.items ?? []), ...older];

  return (
    <>
      <AdminHeader
        title="Audit log"
        description="Every change made in the admin panel, newest first. Kept 180 days."
        onRefresh={reload}
      />
      <PageBody>
        <div className="flex flex-wrap items-end gap-3">
          <div className="space-y-1.5">
            <Label htmlFor="audit-action">Action</Label>
            <select
              id="audit-action"
              value={action}
              onChange={(e) => setAction(e.target.value)}
              className="h-9 rounded-lg border border-input bg-card px-2.5 text-sm"
            >
              <option value="">All actions</option>
              <option value="plan.">Any plan change</option>
              <option value="account.">Any account change</option>
              {(data?.actions ?? []).map((a) => (
                <option key={a} value={a}>
                  {actionLabel(a)}
                </option>
              ))}
            </select>
          </div>
          <form onSubmit={filterUser} className="flex items-end gap-2" role="search">
            <div className="space-y-1.5">
              <Label htmlFor="audit-user">Account (email or id)</Label>
              <Input
                id="audit-user"
                type="search"
                value={typedUser}
                onChange={(e) => setTypedUser(e.target.value)}
                className="h-9 w-64"
                autoComplete="off"
              />
            </div>
            <Button type="submit" variant="outline" className="h-9">
              Filter
            </Button>
          </form>
        </div>
        <LoadError error={error} onRetry={reload} />
        <div className="overflow-x-auto rounded-2xl bg-card shadow-card">
          <Table className="min-w-[52rem]">
            <TableHeader>
              <TableRow className="hover:bg-transparent">
                <TableHead className="w-40 ps-4">When</TableHead>
                <TableHead className="w-20">Who</TableHead>
                <TableHead className="w-56">What</TableHead>
                <TableHead className="w-56">Account</TableHead>
                <TableHead className="pe-4">Details</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {rows.map((a) => (
                <TableRow key={a.id} data-testid="audit-row" data-action={a.action} className="align-top">
                  <TableCell className="tabular ps-4 text-sm">{dateTime(a.at)}</TableCell>
                  <TableCell className="text-sm">{a.actor}</TableCell>
                  <TableCell className="text-sm font-medium">{actionLabel(a.action)}</TableCell>
                  <TableCell className="text-sm [overflow-wrap:anywhere] whitespace-normal">
                    {a.target_user_id ? (
                      <Link
                        href={`/admin/users/${a.target_user_id}`}
                        className="text-primary hover:underline"
                      >
                        {a.target_email ?? a.target_user_id.slice(0, 8)}
                      </Link>
                    ) : (
                      (a.target_email ?? (a.details.scope === "everyone" ? "everyone" : "—"))
                    )}
                  </TableCell>
                  <TableCell className="pe-4 text-sm whitespace-normal text-muted-foreground">
                    {summary(a)}
                  </TableCell>
                </TableRow>
              ))}
              {data && rows.length === 0 && (
                <TableRow className="hover:bg-transparent">
                  <TableCell colSpan={5} className="py-10 text-center text-muted-foreground">
                    Nothing logged{action || user ? " for this filter" : " yet"}.
                  </TableCell>
                </TableRow>
              )}
            </TableBody>
          </Table>
        </div>
        {next != null && (
          <Button
            variant="outline"
            className="self-center"
            onClick={() => void more()}
            disabled={loadingMore}
          >
            Load older entries
          </Button>
        )}
      </PageBody>
    </>
  );
}
