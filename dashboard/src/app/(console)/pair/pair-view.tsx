"use client";

import { QrCodeIcon, RefreshCwIcon, SmartphoneIcon, Trash2Icon } from "lucide-react";
import { QRCodeSVG } from "qrcode.react";
import { useCallback, useEffect, useState } from "react";
import { toast } from "sonner";
import { PageHeader } from "@/components/shell/console-shell";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogClose,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Skeleton } from "@/components/ui/skeleton";
import { apiJson } from "@/lib/api";
import { ago, dateTime, mmss } from "@/lib/format";
import type { Device, PairCode } from "@/lib/types";
import { useNow } from "@/lib/use-now";
import { cn } from "@/lib/utils";

function PairingPanel({ onPaired }: { onPaired: () => void }) {
  const [pair, setPair] = useState<PairCode | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const now = useNow();
  const left = pair && now ? (new Date(pair.expires_at).getTime() - now) / 1000 : null;
  const expired = left != null && left <= 0;

  async function generate() {
    setBusy(true);
    setError(null);
    try {
      setPair(await apiJson<PairCode>("/api/pair/code", { method: "POST" }));
    } catch (e) {
      setError(e instanceof Error ? e.message : "Could not create a code.");
    } finally {
      setBusy(false);
    }
  }

  // While a code is showing, refresh the device list so a new phone appears.
  useEffect(() => {
    if (!pair || expired) return;
    const t = setInterval(onPaired, 4000);
    return () => clearInterval(t);
  }, [pair, expired, onPaired]);

  return (
    <section className="rounded-lg border border-border bg-card p-5 sm:p-6" aria-labelledby="pair-title">
      <h2 id="pair-title" className="text-lg font-semibold">
        Pair an iPhone
      </h2>
      <ol className="mt-2 list-decimal space-y-1 ps-5 text-muted-foreground">
        <li>Open Blinder on the iPhone and choose “Pair with a server”.</li>
        <li>Scan this code with the phone. It works once, for 5 minutes.</li>
        <li>The phone then gets its own device token; no API key ever goes to the phone.</li>
      </ol>

      <div className="mt-6 flex flex-col items-center gap-5 sm:flex-row sm:items-start">
        <div
          className={cn(
            "flex size-56 shrink-0 items-center justify-center rounded-lg border border-border bg-white p-3",
            expired && "opacity-30",
          )}
          data-testid="pair-qr"
        >
          {pair ? (
            <QRCodeSVG
              value={pair.qr}
              size={200}
              level="M"
              marginSize={0}
              title={`Pairing QR code for ${pair.server_url}`}
            />
          ) : (
            <QrCodeIcon className="size-12 text-black/25" aria-hidden="true" />
          )}
        </div>
        <div className="min-w-0 space-y-4 text-center sm:text-start">
          {pair ? (
            <>
              <div>
                <p className="text-sm text-muted-foreground">Or type this code on the phone</p>
                <p
                  className="tabular font-mono text-[2.6rem] leading-tight font-medium tracking-[0.18em]"
                  data-testid="pair-code"
                  aria-label={`Pairing code ${pair.code.split("").join(" ")}`}
                >
                  {pair.code}
                </p>
              </div>
              <p
                className={cn(
                  "tabular text-sm",
                  expired ? "font-medium text-destructive" : "text-muted-foreground",
                )}
              >
                {expired ? "This code has expired." : `Expires in ${left == null ? "—" : mmss(left)}`}
              </p>
              <p className="text-sm break-all text-muted-foreground">
                Server: <span className="font-mono text-foreground">{pair.server_url}</span>
              </p>
            </>
          ) : (
            <p className="max-w-xs text-muted-foreground">
              Generate a one-time code to connect a phone to this server.
            </p>
          )}
          <Button onClick={generate} disabled={busy} size="lg">
            {pair ? <RefreshCwIcon /> : <QrCodeIcon />}
            {pair ? "New code" : "Generate pairing code"}
          </Button>
          {error && (
            <p role="alert" className="text-sm text-destructive">
              {error}
            </p>
          )}
        </div>
      </div>
    </section>
  );
}

function DevicesPanel({
  devices,
  loading,
  error,
  onRevoked,
}: {
  devices: Device[];
  loading: boolean;
  error: string | null;
  onRevoked: () => void;
}) {
  const [target, setTarget] = useState<Device | null>(null);
  const [busy, setBusy] = useState(false);
  const now = useNow();

  async function revoke() {
    if (!target) return;
    setBusy(true);
    try {
      await apiJson(`/api/devices/${target.id}`, { method: "DELETE" });
      toast.success(`${target.name} can no longer connect.`);
      setTarget(null);
      onRevoked();
    } catch (e) {
      toast.error(e instanceof Error ? e.message : "Could not revoke.");
    } finally {
      setBusy(false);
    }
  }

  return (
    <section className="rounded-lg border border-border bg-card p-5 sm:p-6" aria-labelledby="devices-title">
      <h2 id="devices-title" className="text-lg font-semibold">
        Paired devices
      </h2>
      <p className="mt-1 text-sm text-muted-foreground">Revoking a device stops its token immediately.</p>
      {error && (
        <p role="alert" className="mt-4 text-sm text-destructive">
          {error}
        </p>
      )}
      {loading && !devices.length ? (
        <div className="mt-4 space-y-2">
          <Skeleton className="h-14 w-full" />
          <Skeleton className="h-14 w-full" />
        </div>
      ) : devices.length === 0 && !error ? (
        <p className="mt-6 text-muted-foreground">No phone paired yet.</p>
      ) : (
        <ul className="mt-4 divide-y divide-border" data-testid="devices">
          {devices.map((d) => (
            <li key={d.id} className="flex flex-wrap items-center gap-x-4 gap-y-2 py-3">
              <SmartphoneIcon className="size-5 shrink-0 text-muted-foreground" aria-hidden="true" />
              <div className="min-w-0 flex-1">
                <p className={cn("font-medium", d.revoked && "text-muted-foreground line-through")}>
                  {d.name}
                </p>
                <p className="text-xs text-muted-foreground">
                  Paired {dateTime(d.created_at)} · last seen {now ? ago(d.last_seen_at, now) : "—"}
                </p>
              </div>
              {d.revoked ? (
                <span className="text-sm text-muted-foreground">Revoked</span>
              ) : (
                <Button variant="destructive" onClick={() => setTarget(d)}>
                  <Trash2Icon /> Revoke
                </Button>
              )}
            </li>
          ))}
        </ul>
      )}
      <Dialog open={target !== null} onOpenChange={(o) => !o && setTarget(null)}>
        <DialogContent>
          <DialogHeader>
            <DialogTitle>Revoke {target?.name}?</DialogTitle>
            <DialogDescription>
              The phone stops streaming and asking right away. To use it again, pair it with a new code.
            </DialogDescription>
          </DialogHeader>
          <DialogFooter>
            <DialogClose asChild>
              <Button variant="outline">Cancel</Button>
            </DialogClose>
            <Button variant="destructive" onClick={revoke} disabled={busy}>
              Revoke device
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </section>
  );
}

export function PairView() {
  const [devices, setDevices] = useState<Device[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);

  const load = useCallback(async () => {
    try {
      const res = await apiJson<{ items: Device[] }>("/api/devices");
      setDevices(res.items);
      setError(null);
    } catch (e) {
      setError(e instanceof Error ? e.message : "Could not load devices.");
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    // Load the device list once; later refreshes come from pairing and revoking.
    // eslint-disable-next-line react-hooks/set-state-in-effect
    void load();
  }, [load]);

  return (
    <>
      <PageHeader
        title="Pair phone"
        description="Connect an iPhone to this server and manage the phones that can stream."
      />
      <div className="grid gap-4 px-3 py-4 sm:px-6 xl:grid-cols-[minmax(0,1.1fr)_minmax(0,1fr)]">
        <PairingPanel onPaired={load} />
        <DevicesPanel devices={devices} loading={loading} error={error} onRevoked={load} />
      </div>
    </>
  );
}
