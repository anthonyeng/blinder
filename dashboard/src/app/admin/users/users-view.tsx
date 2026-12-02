"use client";

import { ChevronRightIcon, SearchIcon } from "lucide-react";
import Link from "next/link";
import { useState, type FormEvent } from "react";
import { AdminHeader, LoadError, PageBody, Pill } from "@/components/admin/bits";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Segmented } from "@/components/ui/segmented";
import { Skeleton } from "@/components/ui/skeleton";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table";
import { PLAN_LABEL, date, type AdminUserRow, planTone, type Role, useAdmin, userTitle } from "@/lib/admin";
import { ago } from "@/lib/format";
import { useNow } from "@/lib/use-now";

type RoleFilter = "all" | Role;
const PAGE = 50;

export function UsersView() {
  const [typed, setTyped] = useState("");
  const [query, setQuery] = useState("");
  const [role, setRole] = useState<RoleFilter>("all");
  const [offset, setOffset] = useState(0);
  const params = new URLSearchParams({ limit: String(PAGE), offset: String(offset) });
  if (query) params.set("q", query);
  if (role !== "all") params.set("role", role);
  const { data, error, reload } = useAdmin<{ total: number; items: AdminUserRow[] }>(
    `/api/admin/users?${params.toString()}`,
  );
  const now = useNow();

  function search(e: FormEvent) {
    e.preventDefault();
    setOffset(0);
    setQuery(typed.trim());
  }

  return (
    <>
      <AdminHeader
        title="Users"
        description="Every account: families on the website and the people who use Blinder on their iPhone."
        onRefresh={reload}
      />
      <PageBody>
        <div className="flex flex-wrap items-end gap-3">
          <form onSubmit={search} className="flex min-w-[16rem] flex-1 items-end gap-2" role="search">
            <div className="min-w-0 flex-1 space-y-1.5">
              <Label htmlFor="user-search">Search by email or name</Label>
              <Input
                id="user-search"
                type="search"
                value={typed}
                onChange={(e) => setTyped(e.target.value)}
                placeholder="nadia@… or Georges"
                className="h-9"
                autoComplete="off"
              />
            </div>
            <Button type="submit" className="h-9">
              <SearchIcon /> Search
            </Button>
          </form>
          <Segmented
            name="role"
            legend="Role"
            size="md"
            value={role}
            onChange={(v) => {
              setOffset(0);
              setRole(v);
            }}
            options={[
              { value: "all", label: "All" },
              { value: "person", label: "People" },
              { value: "family", label: "Families" },
            ]}
          />
        </div>
        <LoadError error={error} onRetry={reload} />
        <p className="text-sm text-muted-foreground" role="status" aria-live="polite">
          {data
            ? `${data.total} account${data.total === 1 ? "" : "s"}${query ? ` matching “${query}”` : ""}`
            : ""}
        </p>
        <div className="overflow-x-auto rounded-2xl bg-card shadow-card">
          <Table className="min-w-[52rem]">
            <TableHeader>
              <TableRow className="hover:bg-transparent">
                <TableHead className="ps-4">Account</TableHead>
                <TableHead className="w-24">Role</TableHead>
                <TableHead className="w-40">Plan</TableHead>
                <TableHead className="w-28">Created</TableHead>
                <TableHead className="w-28">Last seen</TableHead>
                <TableHead className="w-16 text-end">Phones</TableHead>
                <TableHead className="w-24">Status</TableHead>
                <TableHead className="w-10 pe-4">
                  <span className="sr-only">Open</span>
                </TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {data?.items.map((u) => (
                <TableRow key={u.id} data-testid="user-row" className="relative">
                  <TableCell className="py-3 ps-4 whitespace-normal">
                    <Link
                      href={`/admin/users/${u.id}`}
                      className="font-medium [overflow-wrap:anywhere] after:absolute after:inset-0 hover:underline"
                    >
                      {userTitle(u)}
                    </Link>
                    {u.name && u.email && <p className="text-sm text-muted-foreground">{u.email}</p>}
                  </TableCell>
                  <TableCell>
                    <Badge variant="outline">{u.role === "family" ? "Family" : "Person"}</Badge>
                  </TableCell>
                  <TableCell>
                    {u.role === "person" && u.plan_state ? (
                      <span className="flex flex-col items-start gap-0.5">
                        <Pill tone={planTone(u.plan_state)}>{PLAN_LABEL[u.plan_state]}</Pill>
                        {u.plan?.status === "trialing" && u.plan_state === "trialing" && (
                          <span className="text-xs text-muted-foreground">
                            until {date(u.plan.trial_ends_at)}
                          </span>
                        )}
                      </span>
                    ) : (
                      <span className="text-muted-foreground">—</span>
                    )}
                  </TableCell>
                  <TableCell className="tabular text-sm">{date(u.created_at)}</TableCell>
                  <TableCell className="tabular text-sm">
                    {now ? ago(u.last_seen_at ?? u.last_login_at, now) : "—"}
                  </TableCell>
                  <TableCell className="tabular text-end">{u.devices}</TableCell>
                  <TableCell>
                    {u.disabled ? <Pill tone="bad">Disabled</Pill> : <Pill tone="off">Enabled</Pill>}
                  </TableCell>
                  <TableCell className="pe-4 text-muted-foreground">
                    <ChevronRightIcon className="size-4" aria-hidden="true" />
                  </TableCell>
                </TableRow>
              ))}
              {!data &&
                !error &&
                Array.from({ length: 4 }, (_, i) => (
                  <TableRow key={`s${i}`} className="hover:bg-transparent">
                    <TableCell colSpan={8} className="px-4">
                      <Skeleton className="h-9 w-full" />
                    </TableCell>
                  </TableRow>
                ))}
              {data && data.items.length === 0 && (
                <TableRow className="hover:bg-transparent">
                  <TableCell colSpan={8} className="py-10 text-center text-muted-foreground">
                    No account matches.
                  </TableCell>
                </TableRow>
              )}
            </TableBody>
          </Table>
        </div>
        {data && data.total > PAGE && (
          <div className="flex items-center justify-between gap-3 text-sm">
            <span className="text-muted-foreground">
              {offset + 1}–{Math.min(offset + PAGE, data.total)} of {data.total}
            </span>
            <span className="flex gap-2">
              <Button
                variant="outline"
                disabled={offset === 0}
                onClick={() => setOffset(Math.max(0, offset - PAGE))}
              >
                Previous
              </Button>
              <Button
                variant="outline"
                disabled={offset + PAGE >= data.total}
                onClick={() => setOffset(offset + PAGE)}
              >
                Next
              </Button>
            </span>
          </div>
        )}
      </PageBody>
    </>
  );
}
