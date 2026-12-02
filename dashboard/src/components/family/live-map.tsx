"use client";

import {
  BriefcaseIcon,
  GraduationCapIcon,
  HeartPulseIcon,
  HouseIcon,
  LocateFixedIcon,
  MapIcon,
  MapPinIcon,
  PencilIcon,
  PlusIcon,
  ShoppingBagIcon,
  Trash2Icon,
} from "lucide-react";
import { useCallback, useEffect, useRef, useState, type FormEvent } from "react";
import {
  OsmMap,
  fitZoom,
  type LatLng,
  type MapCircle,
  type MapMarker,
  type MapView,
} from "@/components/family/osm-map";
import { PanelCard, Quiet, Toggle } from "@/components/family/panel-card";
import { Field, FormError, Group, PrimaryButton, SecondaryButton } from "@/components/family/ui";
import { when } from "@/lib/danger";
import {
  PLACE_KINDS,
  localMidnightIso,
  panel,
  possessive,
  usePolled,
  type Place,
  type PlaceInput,
  type PlaceKind,
} from "@/lib/family-panel";
import { useNow } from "@/lib/use-now";
import { cn } from "@/lib/utils";

const LOCATION_POLL_MS = 15_000;
const PLACES_POLL_MS = 30_000;
const BEIRUT: MapView = { lat: 33.8938, lng: 35.5018, zoom: 13 };
const STALE_MS = 15 * 60_000;
const INSIDE = "#34c759";
const PLACE = "#5856d6";
const DRAFT = "#ff9500";
const PERSON = "#0071e3";

const KIND_ICON: Record<PlaceKind, typeof MapPinIcon> = {
  home: HouseIcon,
  work: BriefcaseIcon,
  school: GraduationCapIcon,
  health: HeartPulseIcon,
  shop: ShoppingBagIcon,
  other: MapPinIcon,
};

interface Editor {
  /** null: a new place */
  id: string | null;
  draft: PlaceInput;
}

function newDraft(at: LatLng, name = ""): PlaceInput {
  return {
    name,
    kind: "other",
    latitude: at.lat,
    longitude: at.lng,
    radius_m: 150,
    notify_leave: true,
    notify_arrive: true,
  };
}

function metres(m: number): string {
  return m < 1000 ? `${Math.round(m)} m` : `${(m / 1000).toFixed(1)} km`;
}

/** Where the person is now, today's trail, and the family's places with left / arrived alerts. */
export function LiveMapCard({ personId, name }: { personId: string; name: string }) {
  const locFetcher = useCallback(() => panel.locations(personId, localMidnightIso()), [personId]);
  const loc = usePolled(locFetcher, LOCATION_POLL_MS);
  const placesFetcher = useCallback(() => panel.places(personId), [personId]);
  const places = usePolled(placesFetcher, PLACES_POLL_MS);
  const [view, setView] = useState<MapView>(BEIRUT);
  const fitted = useRef(false);
  const [editor, setEditor] = useState<Editor | null>(null);
  const [error, setError] = useState<string | null>(null);
  const now = useNow();
  const id = `map-${personId}`;

  const latest = loc.data?.latest ?? null;
  const placeList = places.data?.places ?? [];

  // First data: show the person (or, without a location, the family's places).
  useEffect(() => {
    if (fitted.current || loc.data === null || places.data === null) return;
    fitted.current = true;
    const here = loc.data.latest;
    const saved = places.data.places;
    if (here) {
      // eslint-disable-next-line react-hooks/set-state-in-effect -- one-time fit once both lists arrive
      setView({ lat: here.latitude, lng: here.longitude, zoom: 16 });
    } else if (saved.length) {
      const pts = saved.map((p) => ({ lat: p.latitude, lng: p.longitude }));
      const lat = pts.reduce((a, p) => a + p.lat, 0) / pts.length;
      const lng = pts.reduce((a, p) => a + p.lng, 0) / pts.length;
      setView({ lat, lng, zoom: Math.min(16, fitZoom(pts, 640, 380)) });
    }
  }, [loc.data, places.data]);

  function pick(at: LatLng) {
    setError(null);
    setEditor((e) =>
      e
        ? { ...e, draft: { ...e.draft, latitude: at.lat, longitude: at.lng } }
        : { id: null, draft: newDraft(at) },
    );
  }

  function saveHere() {
    if (!latest) return;
    setError(null);
    setEditor({ id: null, draft: newDraft({ lat: latest.latitude, lng: latest.longitude }) });
    setView((v) => ({ lat: latest.latitude, lng: latest.longitude, zoom: Math.max(v.zoom, 16) }));
  }

  function centerOnPerson() {
    if (!latest) return;
    setView((v) => ({ lat: latest.latitude, lng: latest.longitude, zoom: Math.max(v.zoom, 16) }));
  }

  async function save(draft: PlaceInput) {
    setError(null);
    try {
      if (editor?.id) await panel.updatePlace(personId, editor.id, draft);
      else await panel.addPlace(personId, draft);
      setEditor(null);
      await places.reload();
    } catch (err) {
      setError(err instanceof Error ? err.message : "The place was not saved.");
    }
  }

  async function patch(place: Place, change: Partial<PlaceInput>) {
    setError(null);
    places.setData((prev) =>
      prev ? { places: prev.places.map((p) => (p.id === place.id ? { ...p, ...change } : p)) } : prev,
    );
    try {
      await panel.updatePlace(personId, place.id, change);
    } catch (err) {
      setError(err instanceof Error ? err.message : "The change was not saved.");
    }
    await places.reload();
  }

  async function remove(place: Place) {
    setError(null);
    try {
      await panel.deletePlace(personId, place.id);
      if (editor?.id === place.id) setEditor(null);
    } catch (err) {
      setError(err instanceof Error ? err.message : "The place was not deleted.");
    }
    await places.reload();
  }

  // What the map draws
  const circles: MapCircle[] = placeList
    .filter((p) => p.id !== editor?.id)
    .map((p) => ({
      id: p.id,
      lat: p.latitude,
      lng: p.longitude,
      radiusM: p.radius_m,
      color: p.is_inside ? INSIDE : PLACE,
      label: p.name,
    }));
  const markers: MapMarker[] = [];
  if (editor) {
    circles.push({
      id: "draft",
      lat: editor.draft.latitude,
      lng: editor.draft.longitude,
      radiusM: editor.draft.radius_m,
      color: DRAFT,
      dashed: true,
    });
    markers.push({
      id: "draft-pin",
      kind: "pin",
      lat: editor.draft.latitude,
      lng: editor.draft.longitude,
      label: "The place you are adding",
    });
  }
  if (latest) {
    if (latest.accuracy_m)
      circles.push({
        id: "accuracy",
        lat: latest.latitude,
        lng: latest.longitude,
        radiusM: latest.accuracy_m,
        color: PERSON,
      });
    markers.push({
      id: "person",
      kind: "person",
      lat: latest.latitude,
      lng: latest.longitude,
      label: `${name} is here`,
    });
  }
  const trail = (loc.data?.points ?? [])
    .filter((p) => p.accuracy_m === null || p.accuracy_m <= 200)
    .map((p) => ({ lat: p.latitude, lng: p.longitude }));

  const age = latest ? now - new Date(latest.recorded_at).getTime() : 0;
  const stale = latest !== null && now > 0 && age > STALE_MS;

  return (
    <PanelCard icon={<MapIcon className="size-5" />} title={`Where ${name} is`} labelledBy={id}>
      <div className="-mx-2 overflow-hidden rounded-2xl ring-1 ring-black/[0.06] sm:mx-0 dark:ring-white/[0.08]">
        <OsmMap
          view={view}
          onViewChange={setView}
          circles={circles}
          markers={markers}
          trail={trail}
          onPick={pick}
          label={`Map of where ${name} is. Click the map to add a place.`}
          className="h-[22rem] sm:h-[26rem]"
        >
          {latest && (
            <div
              data-map-control
              className="pointer-events-none absolute top-3 left-3 max-w-[70%] rounded-xl bg-card/95 px-3 py-2 text-sm shadow-card"
            >
              <p className="flex items-center gap-2 font-medium">
                <span
                  className={cn("size-2 rounded-full", stale ? "bg-[#8e8e93]" : "bg-[#0071e3]")}
                  aria-hidden="true"
                />
                {stale ? "Last known position" : `${name} is here`}
              </p>
              <p className="text-muted-foreground">
                Updated {when(latest.recorded_at, now) || "…"}
                {latest.accuracy_m ? ` · within ${metres(latest.accuracy_m)}` : ""}
              </p>
            </div>
          )}
        </OsmMap>
      </div>

      {!latest && loc.data !== null && (
        <p className="mt-4 text-[0.9375rem] text-muted-foreground">
          No location yet. {possessive(name)} iPhone shares it while Blinder is open and “Share my location
          with my family” is on.
        </p>
      )}
      {loc.error && loc.data === null && <FormError>{loc.error}</FormError>}

      <div className="mt-4 flex flex-wrap items-center gap-3">
        <SecondaryButton type="button" onClick={saveHere} disabled={!latest}>
          <PlusIcon className="size-4" aria-hidden="true" />
          Save where {name} is now
        </SecondaryButton>
        <SecondaryButton type="button" onClick={centerOnPerson} disabled={!latest}>
          <LocateFixedIcon className="size-4" aria-hidden="true" />
          Show {name}
        </SecondaryButton>
        {!editor && <span className="text-sm text-muted-foreground">Or click the map to add a place.</span>}
      </div>

      {editor && (
        <PlaceForm
          key={editor.id ?? "new"}
          editor={editor}
          name={name}
          onDraft={(draft) => setEditor((e) => (e ? { ...e, draft } : e))}
          onSave={save}
          onCancel={() => {
            setEditor(null);
            setError(null);
          }}
        />
      )}
      <FormError>{error}</FormError>

      <div className="mt-7">
        <h4 className="mb-3 px-1 text-[1rem] font-semibold">Places</h4>
        {places.data === null ? (
          <div className="h-16 animate-pulse rounded-2xl bg-black/[0.04] dark:bg-white/[0.06]" />
        ) : placeList.length === 0 ? (
          <Quiet>
            No places yet. Add home, work or the pharmacy: you’ll get a quiet notice when {name} leaves or
            arrives.
          </Quiet>
        ) : (
          <Group>
            {placeList.map((p) => (
              <PlaceRow
                key={p.id}
                place={p}
                name={name}
                now={now}
                onEdit={() => {
                  setError(null);
                  setEditor({
                    id: p.id,
                    draft: {
                      name: p.name,
                      kind: p.kind,
                      latitude: p.latitude,
                      longitude: p.longitude,
                      radius_m: p.radius_m,
                      notify_leave: p.notify_leave,
                      notify_arrive: p.notify_arrive,
                    },
                  });
                  setView((v) => ({ lat: p.latitude, lng: p.longitude, zoom: Math.max(v.zoom, 15) }));
                }}
                onPatch={(change) => void patch(p, change)}
                onDelete={() => void remove(p)}
              />
            ))}
          </Group>
        )}
      </div>
    </PanelCard>
  );
}

function PlaceRow({
  place,
  name,
  now,
  onEdit,
  onPatch,
  onDelete,
}: {
  place: Place;
  name: string;
  now: number;
  onEdit: () => void;
  onPatch: (change: Partial<PlaceInput>) => void;
  onDelete: () => void;
}) {
  const [confirming, setConfirming] = useState(false);
  const Icon = KIND_ICON[place.kind] ?? MapPinIcon;
  const state =
    place.is_inside === null ? "Not known yet" : place.is_inside ? `${name} is here` : `${name} is away`;
  const since = place.state_changed_at ? ` · since ${when(place.state_changed_at, now)}` : "";
  return (
    <div className="px-4 py-3.5">
      <div className="flex items-center gap-3">
        <span
          className={cn(
            "grid size-9 shrink-0 place-items-center rounded-full",
            place.is_inside
              ? "bg-[#34c759]/14 text-[#248a3d] dark:text-[#30d158]"
              : "bg-[#5856d6]/10 text-[#5856d6]",
          )}
        >
          <Icon className="size-[1.1rem]" aria-hidden="true" />
        </span>
        <div className="min-w-0 flex-1">
          <p className="truncate font-medium">{place.name}</p>
          <p className="text-sm text-muted-foreground">
            {metres(place.radius_m)} · {state}
            {place.is_inside !== null && since}
          </p>
        </div>
        {confirming ? (
          <div className="flex items-center gap-2">
            <button
              type="button"
              onClick={onDelete}
              className="inline-flex h-9 items-center rounded-full bg-destructive px-4 text-sm font-medium text-white"
            >
              Delete
            </button>
            <SecondaryButton type="button" className="h-9 px-4" onClick={() => setConfirming(false)}>
              Keep
            </SecondaryButton>
          </div>
        ) : (
          <div className="flex items-center gap-1">
            <button
              type="button"
              onClick={onEdit}
              aria-label={`Edit ${place.name}`}
              className="grid size-9 place-items-center rounded-full text-muted-foreground hover:bg-secondary hover:text-foreground"
            >
              <PencilIcon className="size-4" aria-hidden="true" />
            </button>
            <button
              type="button"
              onClick={() => setConfirming(true)}
              aria-label={`Delete ${place.name}`}
              className="grid size-9 place-items-center rounded-full text-muted-foreground hover:bg-secondary hover:text-destructive"
            >
              <Trash2Icon className="size-4" aria-hidden="true" />
            </button>
          </div>
        )}
      </div>
      <div className="mt-2.5 flex flex-wrap gap-x-8 gap-y-2 pl-12">
        <Toggle
          label={`When ${name} leaves`}
          checked={place.notify_leave}
          onChange={(v) => onPatch({ notify_leave: v })}
        />
        <Toggle
          label={`When ${name} arrives`}
          checked={place.notify_arrive}
          onChange={(v) => onPatch({ notify_arrive: v })}
        />
      </div>
    </div>
  );
}

function PlaceForm({
  editor,
  name,
  onDraft,
  onSave,
  onCancel,
}: {
  editor: Editor;
  name: string;
  onDraft: (draft: PlaceInput) => void;
  onSave: (draft: PlaceInput) => Promise<void>;
  onCancel: () => void;
}) {
  const [busy, setBusy] = useState(false);
  const d = editor.draft;
  const fid = `place-${editor.id ?? "new"}`;
  const set = (change: Partial<PlaceInput>) => onDraft({ ...d, ...change });

  async function submit(e: FormEvent) {
    e.preventDefault();
    if (!d.name.trim()) return;
    setBusy(true);
    try {
      await onSave({ ...d, name: d.name.trim() });
    } finally {
      setBusy(false);
    }
  }

  return (
    <form
      onSubmit={submit}
      aria-label={editor.id ? "Edit the place" : "Add a place"}
      className="mt-5 space-y-5 rounded-2xl bg-background p-4 ring-1 ring-black/[0.04] sm:p-5 dark:ring-white/[0.06]"
    >
      <div className="flex items-baseline justify-between gap-3">
        <h4 className="text-[1rem] font-semibold">{editor.id ? "Edit the place" : "Add a place"}</h4>
        <span className="text-sm text-muted-foreground">Click the map to move it.</span>
      </div>
      <Group>
        <Field
          id={`${fid}-name`}
          label="Name"
          value={d.name}
          maxLength={80}
          required
          autoFocus
          placeholder="Home, Work, Pharmacy…"
          onChange={(e) => set({ name: e.target.value })}
        />
      </Group>

      <fieldset>
        <legend className="mb-2 px-1 text-[0.8rem] font-medium text-muted-foreground">Kind</legend>
        <div className="flex flex-wrap gap-2" role="radiogroup">
          {PLACE_KINDS.map((k) => {
            const Icon = KIND_ICON[k.value];
            const on = d.kind === k.value;
            return (
              <button
                key={k.value}
                type="button"
                role="radio"
                aria-checked={on}
                onClick={() => set({ kind: k.value })}
                className={cn(
                  "inline-flex h-9 items-center gap-1.5 rounded-full px-3.5 text-[0.9375rem] font-medium ring-1 transition-colors",
                  on
                    ? "bg-primary text-primary-foreground ring-primary"
                    : "bg-card text-foreground ring-black/[0.08] hover:bg-secondary dark:ring-white/[0.1]",
                )}
              >
                <Icon className="size-4" aria-hidden="true" />
                {k.label}
              </button>
            );
          })}
        </div>
      </fieldset>

      <div>
        <label htmlFor={`${fid}-radius`} className="mb-2 flex justify-between px-1 text-[0.8rem] font-medium">
          <span className="text-muted-foreground">Size of the area</span>
          <span className="tabular-nums">{metres(d.radius_m)}</span>
        </label>
        <input
          id={`${fid}-radius`}
          type="range"
          min={30}
          max={2000}
          step={10}
          value={d.radius_m}
          onChange={(e) => set({ radius_m: Number(e.target.value) })}
          className="w-full accent-[#0071e3]"
        />
      </div>

      <div className="space-y-3 px-1">
        <Toggle
          label={`Tell me when ${name} leaves`}
          checked={d.notify_leave}
          onChange={(v) => set({ notify_leave: v })}
        />
        <Toggle
          label={`Tell me when ${name} arrives`}
          checked={d.notify_arrive}
          onChange={(v) => set({ notify_arrive: v })}
        />
      </div>

      <div className="flex flex-wrap gap-3">
        <PrimaryButton
          type="submit"
          busy={busy}
          disabled={!d.name.trim()}
          className="h-10 px-6 text-[0.9375rem]"
        >
          {editor.id ? "Save" : "Add place"}
        </PrimaryButton>
        <SecondaryButton type="button" onClick={onCancel}>
          Cancel
        </SecondaryButton>
      </div>
    </form>
  );
}
