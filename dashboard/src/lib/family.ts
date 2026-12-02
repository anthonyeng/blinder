// The family website: a family member signs up, adds the blind person they help, starts the
// plan (demo checkout) and fills the setup survey. Server routes: /api/family/* (docs/API.md).

import { useCallback, useEffect, useState } from "react";
import { ApiError, apiJson } from "@/lib/api";

export type Relationship =
  "daughter" | "son" | "partner" | "parent" | "sibling" | "friend" | "caregiver" | "other";
export type Vision = "no_light" | "light_only" | "low_vision";
export type MobilityAid = "white_cane" | "guide_dog" | "both" | "none";
export type Language = "en" | "fr" | "ar";
export type Detail = "short" | "normal" | "detailed";
export type Priority =
  "crossings" | "doors" | "obstacles" | "signs" | "buses" | "shops" | "people" | "stairs";
export type CardBrand = "visa" | "mastercard" | "amex" | "discover" | "other";

export interface FamilySubscription {
  plan: string;
  status: "trialing" | "active" | "past_due" | "canceled";
  price_cents: number;
  currency: string;
  trial_ends_at: string | null;
  current_period_end: string | null;
  card_brand: CardBrand | null;
  card_last4: string | null;
  demo: boolean;
  canceled_at: string | null;
}

export interface Profile {
  preferred_name: string | null;
  vision: Vision | null;
  mobility_aid: MobilityAid | null;
  languages: Language[];
  voice_speed: number;
  detail_level: Detail;
  priorities: Priority[];
  usual_places: { name: string; note?: string | null }[];
  notes: string | null;
  completed_at: string | null;
  updated_at: string | null;
}

export interface CaredPerson {
  id: string;
  name: string | null;
  email: string | null;
  created_at: string | null;
  relationship: Relationship | null;
  subscription: FamilySubscription | null;
  profile: Profile | null;
  phone: { devices: number; last_seen_at: string | null };
}

export interface FamilyMe {
  user: { id: string; name: string | null; email: string | null; created_at: string | null };
  people: CaredPerson[];
  offer: { plan: string; price_cents: number; currency: string; trial_days: number };
}

export type ProfileAnswers = Partial<Omit<Profile, "completed_at" | "updated_at">> & { complete?: boolean };

export const family = {
  me: () => apiJson<FamilyMe>("/api/family/me", { allowUnauthorized: true }),
  register: (body: { name: string; email: string; password: string }) =>
    apiJson<FamilyMe>("/api/family/register", { method: "POST", json: body, allowUnauthorized: true }),
  login: (body: { email: string; password: string }) =>
    apiJson<FamilyMe>("/api/family/login", { method: "POST", json: body, allowUnauthorized: true }),
  logout: () => apiJson<{ ok: boolean }>("/api/family/logout", { method: "POST", allowUnauthorized: true }),
  addPerson: (body: { name: string; relationship: Relationship | null; email: string; password: string }) =>
    apiJson<FamilyMe & { id: string }>("/api/family/people", { method: "POST", json: body }),
  checkout: (personId: string, body: { card_brand: CardBrand; card_last4: string }) =>
    apiJson<FamilyMe>(`/api/family/people/${personId}/checkout`, { method: "POST", json: body }),
  cancel: (personId: string) =>
    apiJson<FamilyMe>(`/api/family/people/${personId}/cancel`, { method: "POST" }),
  saveProfile: (personId: string, answers: ProfileAnswers) =>
    apiJson<FamilyMe>(`/api/family/people/${personId}/profile`, { method: "PATCH", json: answers }),
};

/** The signed-in family member, or null when signed out. `undefined` while loading. */
export function useFamily() {
  const [me, setMe] = useState<FamilyMe | null | undefined>(undefined);
  const [error, setError] = useState<string | null>(null);

  const reload = useCallback(async () => {
    try {
      setMe(await family.me());
      setError(null);
    } catch (err) {
      if (err instanceof ApiError && err.status === 401) setMe(null);
      else setError(err instanceof Error ? err.message : "Cannot reach the Sighter server.");
    }
  }, []);

  useEffect(() => {
    // eslint-disable-next-line react-hooks/set-state-in-effect -- the state is set after the request resolves
    void reload();
  }, [reload]);

  return { me, setMe, error, reload };
}

export const RELATIONSHIPS: { value: Relationship; label: string }[] = [
  { value: "parent", label: "My parent" },
  { value: "partner", label: "My partner" },
  { value: "son", label: "My son" },
  { value: "daughter", label: "My daughter" },
  { value: "sibling", label: "My brother or sister" },
  { value: "friend", label: "A friend" },
  { value: "caregiver", label: "Someone I care for" },
  { value: "other", label: "Someone else" },
];

export const VISION: { value: Vision; label: string; detail: string }[] = [
  {
    value: "no_light",
    label: "No light at all",
    detail: "Sighter describes everything, including light and dark.",
  },
  {
    value: "light_only",
    label: "Light and shapes",
    detail: "Sees light, maybe large shapes, but cannot read.",
  },
  {
    value: "low_vision",
    label: "Low vision",
    detail: "Sees some things up close; signs and faces are hard.",
  },
];

export const MOBILITY: { value: MobilityAid; label: string }[] = [
  { value: "white_cane", label: "White cane" },
  { value: "guide_dog", label: "Guide dog" },
  { value: "both", label: "Both" },
  { value: "none", label: "Neither" },
];

export const LANGUAGES: { value: Language; label: string; native: string }[] = [
  { value: "en", label: "English", native: "English" },
  { value: "ar", label: "Arabic", native: "العربية" },
  { value: "fr", label: "French", native: "Français" },
];

export const DETAIL: { value: Detail; label: string }[] = [
  { value: "short", label: "Short" },
  { value: "normal", label: "Balanced" },
  { value: "detailed", label: "Detailed" },
];

export const PRIORITIES: { value: Priority; label: string }[] = [
  { value: "crossings", label: "Street crossings" },
  { value: "doors", label: "Doors and entrances" },
  { value: "obstacles", label: "Obstacles in the way" },
  { value: "stairs", label: "Stairs and steps" },
  { value: "signs", label: "Signs and text" },
  { value: "buses", label: "Bus numbers" },
  { value: "shops", label: "Shop names" },
  { value: "people", label: "People nearby" },
];

export function money(cents: number, currency = "usd"): string {
  return new Intl.NumberFormat("en-US", { style: "currency", currency: currency.toUpperCase() }).format(
    cents / 100,
  );
}

export function longDate(iso: string | null): string {
  if (!iso) return "—";
  return new Intl.DateTimeFormat("en-US", { month: "long", day: "numeric", year: "numeric" }).format(
    new Date(iso),
  );
}

export function firstName(name: string | null | undefined): string {
  return (name ?? "").trim().split(/\s+/)[0] || "them";
}

/** What the family page calls a person everywhere: the survey's preferred name, else the account's first name. */
export function displayName(p: {
  name: string | null;
  profile?: { preferred_name: string | null } | null;
}): string {
  return firstName(p.profile?.preferred_name ?? p.name);
}

/** Where the sign-up flow should resume for this family member. */
export type SignupStep = "account" | "person" | "plan" | "about" | "done";

export function nextStep(me: FamilyMe | null | undefined): SignupStep {
  if (!me) return "account";
  const person = me.people[0];
  if (!person) return "person";
  if (!person.subscription) return "plan";
  if (!person.profile?.completed_at) return "about";
  return "done";
}
