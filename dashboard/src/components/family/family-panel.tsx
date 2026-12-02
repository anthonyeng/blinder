"use client";

import { useMemo } from "react";
import { DailySummaryCard } from "@/components/family/daily-summary";
import { LiveMapCard } from "@/components/family/live-map";
import { MessagesCard } from "@/components/family/messages";
import { NotificationsCard } from "@/components/family/notifications";
import { PhoneStatusCard } from "@/components/family/phone-status";
import { displayName, firstName, type CaredPerson, type FamilyMe } from "@/lib/family";
import { possessive, useFamilyNotices } from "@/lib/family-panel";

function PersonPanel({ person }: { person: CaredPerson }) {
  const name = firstName(person.profile?.preferred_name ?? person.name);
  return (
    <section aria-labelledby={`panel-${person.id}`} className="space-y-6">
      <h2
        id={`panel-${person.id}`}
        className="px-1 text-[1.75rem] leading-tight font-semibold tracking-[-0.02em]"
      >
        {possessive(name)} day with Blinder
      </h2>
      <div className="grid gap-6 lg:grid-cols-[minmax(0,1.45fr)_minmax(0,1fr)]">
        <div className="space-y-6">
          <LiveMapCard personId={person.id} name={name} />
          <MessagesCard personId={person.id} name={name} />
        </div>
        <div className="space-y-6">
          <PhoneStatusCard personId={person.id} name={name} />
          <DailySummaryCard personId={person.id} name={name} />
        </div>
      </div>
    </section>
  );
}

/** The family panel on /home: calm notifications for everyone, then per person the map, messages,
 * the phone's status and the summary of the day (docs/API.md "Family panel"). */
export function FamilyPanel({ me }: { me: FamilyMe }) {
  const names = useMemo(() => Object.fromEntries(me.people.map((p) => [p.id, displayName(p)])), [me.people]);
  const notices = useFamilyNotices(me.people.length > 0, names);
  if (!me.people.length) return null;
  const who = me.people.length === 1 ? displayName(me.people[0]) : "someone you look after";
  return (
    <div className="mt-14 space-y-12">
      <NotificationsCard notices={notices} personName={who} names={names} />
      {me.people.map((p) => (
        <PersonPanel key={p.id} person={p} />
      ))}
    </div>
  );
}
