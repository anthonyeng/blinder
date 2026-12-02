"use client";

import { MinusIcon, PlusIcon, Trash2Icon } from "lucide-react";
import { useState, type FormEvent } from "react";
import { Segmented } from "@/components/ui/segmented";
import {
  DETAIL,
  LANGUAGES,
  MOBILITY,
  PRIORITIES,
  VISION,
  family,
  firstName,
  type CaredPerson,
  type Detail,
  type FamilyMe,
  type Language,
  type MobilityAid,
  type Priority,
  type Vision,
} from "@/lib/family";
import { ChoiceCard, Chip, FormError, Group, PrimaryButton, SecondaryButton, SectionTitle } from "./ui";

const SPEEDS = [
  { value: 0.8, label: "Slower" },
  { value: 1.0, label: "Normal" },
  { value: 1.2, label: "Faster" },
  { value: 1.5, label: "Fastest" },
];

function toggle<T>(list: T[], item: T): T[] {
  return list.includes(item) ? list.filter((x) => x !== item) : [...list, item];
}

/** The setup survey about the blind person. Sighter reads it to personalise what it says. */
export function Survey({
  person,
  submitLabel,
  onSaved,
  onCancel,
}: {
  person: CaredPerson;
  submitLabel: string;
  onSaved: (me: FamilyMe) => void;
  /** Editing answers already given: a Cancel button that leaves them as they were (nothing is saved). */
  onCancel?: () => void;
}) {
  const p = person.profile;
  const fresh = !p?.completed_at; // first time: start from sensible answers
  const name = firstName(p?.preferred_name ?? person.name);
  const [vision, setVision] = useState<Vision | null>(p?.vision ?? null);
  const [aid, setAid] = useState<MobilityAid | null>(p?.mobility_aid ?? null);
  const [languages, setLanguages] = useState<Language[]>(p?.languages?.length ? p.languages : ["en"]);
  const [speed, setSpeed] = useState<number>(p?.voice_speed ?? 1.0);
  const [detail, setDetail] = useState<Detail>(p?.detail_level ?? "normal");
  const [priorities, setPriorities] = useState<Priority[]>(
    fresh ? ["crossings", "doors", "obstacles"] : (p?.priorities ?? []),
  );
  const [places, setPlaces] = useState<{ name: string; note: string }[]>(
    p?.usual_places?.map((x) => ({ name: x.name, note: x.note ?? "" })) ?? [],
  );
  const [notes, setNotes] = useState(p?.notes ?? "");
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  const speedIndex = Math.max(
    0,
    SPEEDS.findIndex((s) => Math.abs(s.value - speed) < 0.05),
  );

  async function submit(e: FormEvent) {
    e.preventDefault();
    if (!vision || !aid) {
      setError(`Answer the first two questions so Sighter knows how to help ${name}.`);
      return;
    }
    if (languages.length === 0) {
      setError("Choose at least one language.");
      return;
    }
    setBusy(true);
    setError(null);
    try {
      const me = await family.saveProfile(person.id, {
        vision,
        mobility_aid: aid,
        languages,
        voice_speed: speed,
        detail_level: detail,
        priorities,
        usual_places: places
          .filter((x) => x.name.trim())
          .map((x) => ({ name: x.name.trim(), note: x.note.trim() || null })),
        notes: notes.trim() || null,
        complete: true,
      });
      onSaved(me);
    } catch (err) {
      setError(err instanceof Error ? err.message : "Could not save. Try again.");
      setBusy(false);
    }
  }

  return (
    <form onSubmit={submit} className="space-y-10" noValidate>
      <section>
        <SectionTitle detail="This sets how much Sighter describes on its own.">
          How much does {name} see?
        </SectionTitle>
        <div className="grid gap-3 sm:grid-cols-3">
          {VISION.map((v) => (
            <ChoiceCard
              key={v.value}
              name="vision"
              value={v.value}
              checked={vision === v.value}
              onChange={() => setVision(v.value)}
              title={v.label}
              detail={v.detail}
            />
          ))}
        </div>
      </section>

      <section>
        <SectionTitle detail="Sighter stays quiet about what a cane or a dog already finds.">
          How does {name} get around?
        </SectionTitle>
        <div className="grid grid-cols-2 gap-3 sm:grid-cols-4">
          {MOBILITY.map((m) => (
            <ChoiceCard
              key={m.value}
              name="aid"
              value={m.value}
              checked={aid === m.value}
              onChange={() => setAid(m.value)}
              title={m.label}
            />
          ))}
        </div>
      </section>

      <section>
        <SectionTitle detail="Sighter answers in the language of the question.">
          Which languages does {name} speak?
        </SectionTitle>
        <fieldset className="flex flex-wrap gap-2">
          <legend className="sr-only">Languages</legend>
          {LANGUAGES.map((l) => (
            <Chip
              key={l.value}
              checked={languages.includes(l.value)}
              onChange={() => setLanguages(toggle(languages, l.value))}
            >
              {l.label}
              {l.native !== l.label && (
                <span lang={l.value} className="opacity-70">
                  · {l.native}
                </span>
              )}
            </Chip>
          ))}
        </fieldset>
      </section>

      <section>
        <SectionTitle>How should Sighter speak?</SectionTitle>
        <Group>
          <div className="flex flex-wrap items-center justify-between gap-3 px-4 py-3.5">
            <span className="font-medium">Speaking speed</span>
            <div className="flex items-center gap-2">
              <button
                type="button"
                aria-label="Slower"
                disabled={speedIndex === 0}
                onClick={() => setSpeed(SPEEDS[speedIndex - 1].value)}
                className="grid size-8 place-items-center rounded-full bg-secondary disabled:opacity-40"
              >
                <MinusIcon className="size-4" />
              </button>
              <output className="w-20 text-center font-medium tabular-nums" aria-live="polite">
                {SPEEDS[speedIndex].label}
              </output>
              <button
                type="button"
                aria-label="Faster"
                disabled={speedIndex === SPEEDS.length - 1}
                onClick={() => setSpeed(SPEEDS[speedIndex + 1].value)}
                className="grid size-8 place-items-center rounded-full bg-secondary disabled:opacity-40"
              >
                <PlusIcon className="size-4" />
              </button>
            </div>
          </div>
          <div className="flex flex-wrap items-center justify-between gap-3 px-4 py-3.5">
            <span className="font-medium">Answers</span>
            <Segmented
              name="detail"
              legend="How long answers are"
              options={DETAIL}
              value={detail}
              onChange={setDetail}
            />
          </div>
        </Group>
      </section>

      <section>
        <SectionTitle detail="Sighter mentions these first, before anything else it sees.">
          What matters most to {name}?
        </SectionTitle>
        <fieldset className="flex flex-wrap gap-2">
          <legend className="sr-only">Priorities</legend>
          {PRIORITIES.map((x) => (
            <Chip
              key={x.value}
              checked={priorities.includes(x.value)}
              onChange={() => setPriorities(toggle(priorities, x.value))}
            >
              {x.label}
            </Chip>
          ))}
        </fieldset>
      </section>

      <section>
        <SectionTitle detail="Optional. Sighter recognises them sooner, such as the pharmacy entrance or a bus stop.">
          Places {name} goes often
        </SectionTitle>
        <Group>
          {places.map((place, i) => (
            <div key={i} className="flex items-center gap-3 px-4 py-2.5">
              <div className="grid min-w-0 flex-1 gap-0.5 sm:grid-cols-2 sm:gap-4">
                <input
                  aria-label={`Place ${i + 1}`}
                  placeholder="Place, e.g. Pharmacy"
                  value={place.name}
                  maxLength={80}
                  onChange={(e) =>
                    setPlaces(places.map((x, j) => (j === i ? { ...x, name: e.target.value } : x)))
                  }
                  className="h-8 bg-transparent text-[1.0625rem] outline-none placeholder:text-muted-foreground/60"
                />
                <input
                  aria-label={`Place ${i + 1}, where`}
                  placeholder="Where, e.g. Hamra Street"
                  value={place.note}
                  maxLength={200}
                  onChange={(e) =>
                    setPlaces(places.map((x, j) => (j === i ? { ...x, note: e.target.value } : x)))
                  }
                  className="h-8 bg-transparent text-[0.9375rem] text-muted-foreground outline-none placeholder:text-muted-foreground/50"
                />
              </div>
              <button
                type="button"
                aria-label={`Remove ${place.name || `place ${i + 1}`}`}
                onClick={() => setPlaces(places.filter((_, j) => j !== i))}
                className="grid size-8 shrink-0 place-items-center rounded-full text-muted-foreground hover:bg-secondary hover:text-destructive"
              >
                <Trash2Icon className="size-4" />
              </button>
            </div>
          ))}
          {places.length < 10 && (
            <button
              type="button"
              onClick={() => setPlaces([...places, { name: "", note: "" }])}
              className="flex w-full items-center gap-2 px-4 py-3.5 text-start font-medium text-primary hover:bg-primary/[0.04]"
            >
              <PlusIcon className="size-4" /> Add a place
            </button>
          )}
        </Group>
      </section>

      <section>
        <SectionTitle detail="Optional. For example: hard of hearing in the left ear, prefers 'left/right' to clock directions.">
          Anything else Sighter should know?
        </SectionTitle>
        <Group>
          <label htmlFor="notes" className="sr-only">
            Notes
          </label>
          <textarea
            id="notes"
            rows={3}
            maxLength={1000}
            value={notes}
            onChange={(e) => setNotes(e.target.value)}
            className="block w-full resize-none bg-transparent px-4 py-3 text-[1.0625rem] outline-none"
          />
        </Group>
      </section>

      <div>
        <div className="flex flex-col gap-3 sm:flex-row sm:items-center">
          <PrimaryButton type="submit" busy={busy} className="w-full sm:w-auto sm:min-w-56">
            {submitLabel}
          </PrimaryButton>
          {onCancel && (
            <SecondaryButton
              type="button"
              onClick={onCancel}
              disabled={busy}
              className="h-12 w-full sm:w-auto"
            >
              Cancel
            </SecondaryButton>
          )}
        </div>
        <FormError>{error}</FormError>
      </div>
    </form>
  );
}
