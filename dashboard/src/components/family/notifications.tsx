"use client";

import { BatteryLowIcon, BellIcon, CloudOffIcon, LogInIcon, LogOutIcon, SmartphoneIcon } from "lucide-react";
import { useState } from "react";
import { PanelCard, Quiet } from "@/components/family/panel-card";
import { when } from "@/lib/danger";
import { noticeDetail, noticeText, type FamilyNotice, type FamilyNotices } from "@/lib/family-panel";
import { useNow } from "@/lib/use-now";
import { cn } from "@/lib/utils";

const SHOWN = 6;

const LOOK: Record<string, { Icon: typeof BellIcon; tint: string }> = {
  left_place: { Icon: LogOutIcon, tint: "bg-[#ff9500]/12 text-[#c93400] dark:text-[#ff9f0a]" },
  arrived_place: { Icon: LogInIcon, tint: "bg-[#34c759]/14 text-[#248a3d] dark:text-[#30d158]" },
  phone_offline: { Icon: CloudOffIcon, tint: "bg-[#8e8e93]/16 text-[#636366] dark:text-[#aeaeb2]" },
  phone_back: { Icon: SmartphoneIcon, tint: "bg-primary/10 text-primary" },
  low_battery: { Icon: BatteryLowIcon, tint: "bg-[#ff9500]/12 text-[#c93400] dark:text-[#ff9f0a]" },
};

function Notice({ n, now, names }: { n: FamilyNotice; now: number; names?: Record<string, string> }) {
  const look = LOOK[n.kind] ?? { Icon: BellIcon, tint: "bg-secondary text-muted-foreground" };
  const detail = noticeDetail(n);
  return (
    <li className="flex items-start gap-3.5 px-4 py-3">
      <span className={cn("mt-0.5 grid size-9 shrink-0 place-items-center rounded-full", look.tint)}>
        <look.Icon className="size-[1.1rem]" aria-hidden="true" />
      </span>
      <div className="min-w-0 flex-1">
        <p className="font-medium">{noticeText(n, names)}</p>
        {detail && <p className="text-sm text-muted-foreground">{detail}</p>}
      </div>
      <time dateTime={n.created_at} className="shrink-0 pt-0.5 text-sm text-muted-foreground tabular-nums">
        {when(n.created_at, now)}
      </time>
    </li>
  );
}

/** Calm news about the people this family member looks after: left / arrived, phone offline / back,
 * low battery. New ones play a gentle chime (lib/family-panel.ts); danger alerts stay separate. */
export function NotificationsCard({
  notices,
  personName,
  names,
}: {
  notices: FamilyNotices;
  personName: string;
  names?: Record<string, string>;
}) {
  const now = useNow();
  const [all, setAll] = useState(false);
  const list = notices.notices;
  const shown = list ? (all ? list : list.slice(0, SHOWN)) : [];

  return (
    <PanelCard
      icon={<BellIcon className="size-5" />}
      title="Notifications"
      labelledBy="family-notices"
      action={
        list && list.length > SHOWN ? (
          <button
            type="button"
            onClick={() => setAll((v) => !v)}
            className="text-[0.9375rem] font-medium text-primary hover:underline"
          >
            {all ? "Show fewer" : `Show all ${list.length}`}
          </button>
        ) : undefined
      }
    >
      <p className="sr-only" aria-live="polite">
        {notices.announcement}
      </p>
      {list === null ? (
        notices.error ? (
          <Quiet role="alert">{notices.error}</Quiet>
        ) : (
          <div className="h-20 animate-pulse rounded-2xl bg-black/[0.04] dark:bg-white/[0.06]" />
        )
      ) : list.length === 0 ? (
        <Quiet>
          Nothing yet. You’ll see here when {personName} leaves or arrives at a place you saved on the map,
          when the iPhone stops reporting while Sighter is in use, and when its battery runs low.
        </Quiet>
      ) : (
        <ul className="-mx-2 divide-y divide-border overflow-hidden rounded-2xl bg-background/60 sm:mx-0">
          {shown.map((n) => (
            <Notice key={n.id} n={n} now={now} names={names} />
          ))}
        </ul>
      )}
    </PanelCard>
  );
}
