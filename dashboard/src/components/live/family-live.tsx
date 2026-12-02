"use client";

import { SparklesIcon, VideoIcon } from "lucide-react";
import dynamic from "next/dynamic";
import { useState } from "react";
import { DetectedNowList } from "@/components/live/detected-now";
import { STAGE_SIZE } from "@/components/live/live-badge";
import { itemName, useItemNameLanguage } from "@/lib/detections";
import { firstName, type CaredPerson } from "@/lib/family";
import { possessive } from "@/lib/family-panel";
import { useFamilyScene } from "@/lib/family-ws";
import type { Scene } from "@/lib/types";

// LiveKit touches browser-only APIs (WebRTC), so the stage is never rendered on the server.
const FamilyLiveStage = dynamic(() => import("@/components/live/family-live-stage"), {
  ssr: false,
  loading: () => <div className={STAGE_SIZE} />,
});

/** Claude's short "what's around" for this person, every few seconds while the page is open. */
function AroundNow({ scene, them }: { scene: Scene | null; them: string }) {
  const lang = useItemNameLanguage();
  return (
    <section className="rounded-2xl bg-background p-5" aria-label="What's around" data-testid="family-scene">
      <h4 className="mb-2 flex items-center gap-1.5 font-semibold">
        <SparklesIcon className="size-4 text-muted-foreground" aria-hidden="true" />
        What&apos;s around
      </h4>
      {scene ? (
        <>
          <p className="leading-snug" lang={scene.language} dir="auto">
            {scene.summary}
          </p>
          {scene.items.length > 0 && (
            <ul className="mt-2.5 flex flex-wrap gap-1.5" aria-label="Things Claude saw">
              {scene.items.map((item, k) => (
                <li key={`${item.name}-${k}`} className="rounded-md bg-card px-2 py-0.5 text-sm">
                  <span lang={item.id ? lang : scene.language} dir="auto">
                    {item.id ? itemName(item.id, lang) : item.name}
                  </span>{" "}
                  <span className="text-muted-foreground">· {item.where}</span>
                </li>
              ))}
            </ul>
          )}
        </>
      ) : (
        <p className="text-sm text-muted-foreground">
          A short description of {possessive(them)} surroundings appears here every few seconds while{" "}
          {possessive(them)} iPhone is streaming.
        </p>
      )}
    </section>
  );
}

/**
 * The family home's live view of one person: their iPhone's camera with the detection boxes on
 * it, what the phone names, and Claude's "what's around". Only this person's: the server gives
 * this browser their room alone (docs/STREAMING.md, "One room per person").
 */
export function FamilyLive({ person }: { person: CaredPerson }) {
  const them = firstName(person.profile?.preferred_name ?? person.name);
  const [phone, setPhone] = useState<string | null>(null);
  const scene = useFamilyScene(person.id);
  return (
    <section
      aria-labelledby={`live-${person.id}`}
      className="rounded-3xl bg-card p-6 shadow-card sm:p-7"
      data-testid="family-live"
    >
      <div className="mb-5 flex flex-wrap items-baseline justify-between gap-x-4 gap-y-1">
        <h3
          id={`live-${person.id}`}
          className="flex items-center gap-2.5 text-[1.125rem] font-semibold tracking-[-0.01em]"
        >
          <span className="text-primary">
            <VideoIcon className="size-5" />
          </span>
          Live from {possessive(them)} iPhone
        </h3>
        <p className="text-sm text-muted-foreground">
          Private: only {possessive(them)} family on Blinder and the Blinder team can watch.
        </p>
      </div>
      <div className="grid gap-5 lg:grid-cols-[minmax(0,1.7fr)_minmax(0,1fr)] lg:items-start">
        <FamilyLiveStage personId={person.id} them={them} onPhone={setPhone} />
        <div className="space-y-4">
          <DetectedNowList
            identity={phone}
            title="What the phone sees"
            className="bg-background shadow-none"
            empty={
              phone ? "Nothing named right now." : `Shown here while ${possessive(them)} iPhone is streaming.`
            }
          />
          <AroundNow scene={scene} them={them} />
        </div>
      </div>
    </section>
  );
}
