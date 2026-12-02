"use client";

// The admin panel's data (docs/API.md "Admin panel", /api/admin/*). Team session only.

import { useCallback, useEffect, useState } from "react";
import { apiJson } from "@/lib/api";

export type Role = "person" | "family";
export type PlanState = "none" | "trialing" | "active" | "canceled" | "past_due" | "ended";
export type FeatureState = "default" | "off" | "allowed";

export interface DayCount {
  day: string;
  count: number;
}

export interface LivePhone {
  device_id: string;
  device_name: string;
  user_id: string;
  email: string | null;
  name: string | null;
  last_seen_at: string | null;
  streaming?: boolean;
  camera_on?: boolean | null;
  battery_level?: number | null;
}

export interface AdminOverview {
  generated_at: string;
  families: number;
  people: number;
  plans: Record<PlanState, number>;
  demo_revenue: { mrr_cents: number; currency: string; note: string };
  signups_per_day: { day: string; families: number; people: number }[];
  questions_per_day: DayCount[];
  danger_alerts_per_day: DayCount[];
  answers_last_7_days: number;
  median_answer_ms: number | null;
  median_first_sentence_ms: number | null;
  phones_live: { count: number; streaming: number; publishing_video: number; phones: LivePhone[] };
}

export interface AdminPlan {
  id: string;
  plan: string;
  status: string;
  price_cents: number;
  currency: string;
  trial_ends_at: string | null;
  current_period_end: string | null;
  canceled_at: string | null;
  created_at: string | null;
  card_brand: string | null;
  card_last4: string | null;
  demo: boolean;
  payer_user_id: string | null;
  allows_use: boolean;
}

export interface AdminUserRow {
  id: string;
  email: string | null;
  name: string | null;
  role: Role;
  created_at: string;
  last_login_at: string | null;
  last_seen_at: string | null;
  disabled: boolean;
  devices: number;
  plan_state: PlanState | null;
  plan: AdminPlan | null;
}

export interface AdminDevice {
  id: string;
  name: string;
  created_at: string;
  last_seen_at: string | null;
  revoked_at: string | null;
  live: boolean;
  status: {
    reported_at: string | null;
    battery_level: number | null;
    battery_state: string | null;
    camera_on: boolean | null;
    streaming: boolean | null;
    network: string | null;
    app_version: string | null;
  } | null;
}

export interface CareLinkRow {
  id: string;
  email: string | null;
  name: string | null;
  role: Role;
  relationship: string | null;
  since: string | null;
}

export interface FeatureFlagRow {
  key: string;
  user_id: string | null;
  enabled: boolean;
  state: "off" | "allowed";
  note: string | null;
  updated_by: string;
  updated_at: string;
  email?: string | null;
  name?: string | null;
}

export interface AuditEntry {
  id: number;
  at: string;
  actor: string;
  action: string;
  target_user_id: string | null;
  target_email: string | null;
  details: Record<string, unknown>;
}

export interface AdminUserDetail {
  user: {
    id: string;
    email: string | null;
    name: string | null;
    role: Role;
    sign_in: string[];
    created_at: string;
    last_login_at: string | null;
    disabled: boolean;
    disabled_at: string | null;
  };
  plan_state: PlanState | null;
  plan: AdminPlan | null;
  devices: AdminDevice[];
  cares_for: CareLinkRow[];
  cared_for_by: CareLinkRow[];
  paying_for: { id: string; email: string | null; name: string | null; plan: AdminPlan | null }[];
  counts: {
    frames: number;
    questions: number;
    door_alerts: number;
    danger_alerts: number;
    ai_calls: number;
    ai_cost_usd: number;
  };
  features: FeatureFlagRow[];
  audit: AuditEntry[];
}

export interface UsageRow {
  provider: string;
  purpose: string;
  today_usd: number;
  week_usd: number;
  month_usd: number;
  calls_today: number;
  calls_week: number;
  calls_month: number;
  failed_week: number;
}

export interface AdminUsage {
  generated_at: string;
  month_start: string;
  totals: { today_usd: number; week_usd: number; month_usd: number };
  by_provider: { provider: string; today_usd: number; week_usd: number; month_usd: number }[];
  by_purpose: UsageRow[];
  daily: { day: string; anthropic: number; elevenlabs: number; gemini: number }[];
  per_question: {
    questions_week: number;
    answers_week: number;
    claude_usd_per_answer: number | null;
    all_usd_per_question: number | null;
  };
  claude_tokens_month: { input: number; output: number };
  elevenlabs: {
    characters_month: number;
    monthly_limit: number;
    share: number;
    warning: boolean;
    over: boolean;
    plan: string;
    note: string;
  };
  latency: {
    provider: string;
    purpose: string;
    p50_ms: number | null;
    p90_ms: number | null;
    calls: number;
  }[];
  prices: Record<string, Record<string, number>>;
}

export interface AdminHealth {
  generated_at: string;
  api: { status: "ok" | "degraded"; checks: Record<string, boolean> };
  embedder: boolean;
  services: {
    name: string;
    last_seen_at: string;
    age_seconds: number;
    up: boolean;
    info: Record<string, unknown>;
  }[];
  disk: { total_bytes: number; used_bytes: number; free_bytes: number; free_share: number | null } | null;
  load: number[] | null;
  cpus: number | null;
  db_size_bytes: number;
  frames_stored: number;
  oldest_frame_at: string | null;
  retention_seconds: number;
}

export interface FeatureDef {
  key: string;
  label: string;
  group: string;
}

export interface AdminFeatures {
  features: FeatureDef[];
  everyone: Record<string, FeatureFlagRow>;
  accounts: FeatureFlagRow[];
  history: AuditEntry[];
}

export interface AuditPage {
  items: AuditEntry[];
  actions: string[];
  next_before_id: number | null;
}

// ------------------------------------------------------------------ actions
export type PlanAction = "extend_trial" | "end_trial" | "cancel" | "reactivate";

export const admin = {
  plan: (id: string, action: PlanAction, days?: 7 | 30) =>
    apiJson<AdminUserDetail>(`/api/admin/users/${id}/plan`, { method: "POST", json: { action, days } }),
  setDisabled: (id: string, disabled: boolean) =>
    apiJson<AdminUserDetail>(`/api/admin/users/${id}`, { method: "PATCH", json: { disabled } }),
  resetPassword: (id: string) =>
    apiJson<{ password: string; phones_signed_out: number }>(`/api/admin/users/${id}/password`, {
      method: "POST",
    }),
  signOutAll: (id: string) =>
    apiJson<{ phones_signed_out: number }>(`/api/admin/users/${id}/signout`, { method: "POST" }),
  remove: (id: string, confirm: string) =>
    apiJson<void>(`/api/admin/users/${id}?confirm=${encodeURIComponent(confirm)}`, { method: "DELETE" }),
  setFeature: (key: string, userId: string | null, state: FeatureState, note?: string) =>
    apiJson<AdminFeatures>(`/api/admin/features/${key}`, {
      method: "POST",
      json: { user_id: userId, state, note: note || null },
    }),
};

// ------------------------------------------------------------------ loading
interface Loaded<T> {
  data: T | null;
  error: string | null;
  reload: () => void;
  setData: (data: T) => void;
}

/** GET an admin endpoint; `path` null = do not load yet. `refreshMs` reloads it on a timer. */
export function useAdmin<T>(path: string | null, refreshMs?: number): Loaded<T> {
  const [data, setData] = useState<T | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [tick, setTick] = useState(0);

  useEffect(() => {
    if (!path) return;
    let cancelled = false;
    apiJson<T>(path).then(
      (value) => {
        if (cancelled) return;
        setData(value);
        setError(null);
      },
      (err: unknown) => {
        if (!cancelled) setError(err instanceof Error ? err.message : "Could not load this page.");
      },
    );
    return () => {
      cancelled = true;
    };
  }, [path, tick]);

  useEffect(() => {
    if (!refreshMs) return;
    const timer = setInterval(() => setTick((t) => t + 1), refreshMs);
    return () => clearInterval(timer);
  }, [refreshMs]);

  const reload = useCallback(() => setTick((t) => t + 1), []);
  return { data, error, reload, setData };
}

// ------------------------------------------------------------------ formatting
const usd = new Intl.NumberFormat("en-US", { style: "currency", currency: "USD" });
const usdSmall = new Intl.NumberFormat("en-US", {
  style: "currency",
  currency: "USD",
  minimumFractionDigits: 4,
  maximumFractionDigits: 4,
});

/** Dollars: cents for amounts ≥ $1, four decimals below (one Claude call costs fractions of a cent). */
export function dollars(value: number | null | undefined): string {
  if (value == null || Number.isNaN(value)) return "—";
  return value !== 0 && Math.abs(value) < 1 ? usdSmall.format(value) : usd.format(value);
}

export function cents(value: number, currency = "usd"): string {
  return new Intl.NumberFormat("en-US", { style: "currency", currency: currency.toUpperCase() }).format(
    value / 100,
  );
}

export function bytes(value: number | null | undefined): string {
  if (value == null) return "—";
  const units = ["B", "KB", "MB", "GB", "TB"];
  let v = value;
  let i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i += 1;
  }
  return `${v.toFixed(v >= 100 || i === 0 ? 0 : 1)} ${units[i]}`;
}

const dayFmt = new Intl.DateTimeFormat("en-GB", { day: "numeric", month: "short", timeZone: "UTC" });
const dateFmt = new Intl.DateTimeFormat(undefined, { day: "numeric", month: "short", year: "numeric" });

/** "2 Dec" for a "2026-12-02" day (UTC, as the server counts them). */
export function shortDay(day: string): string {
  const d = new Date(`${day}T00:00:00Z`);
  return Number.isNaN(d.getTime()) ? day : dayFmt.format(d);
}

export function date(iso: string | null | undefined): string {
  if (!iso) return "—";
  const d = new Date(iso);
  return Number.isNaN(d.getTime()) ? "—" : dateFmt.format(d);
}

export const PLAN_LABEL: Record<PlanState, string> = {
  none: "No plan",
  trialing: "Trial",
  active: "Active",
  canceled: "Canceled",
  past_due: "Past due",
  ended: "Ended",
};

export const PURPOSE_LABEL: Record<string, string> = {
  answer: "Answers",
  understand: "Question understanding",
  verify: "Live verifier",
  tts: "Voice (answers)",
  phrase: "Voice (fixed phrases)",
  stt: "Speech to text",
  label: "Labelling",
};

export const PROVIDER_LABEL: Record<string, string> = {
  anthropic: "Claude",
  elevenlabs: "ElevenLabs",
  gemini: "Gemini",
};

export const ACTION_LABEL: Record<string, string> = {
  "plan.extend_trial": "Extended the trial",
  "plan.end_trial": "Ended the trial",
  "plan.cancel": "Canceled the plan",
  "plan.reactivate": "Reactivated the plan",
  "account.disable": "Disabled the account",
  "account.enable": "Enabled the account",
  "account.password_reset": "Reset the password",
  "account.signout_all": "Signed out every phone",
  "account.delete": "Deleted the account",
  "feature.set": "Changed a feature switch",
};

export function planTone(state: PlanState | null): "ok" | "warn" | "bad" | "off" | "info" {
  if (state === "active") return "ok";
  if (state === "trialing") return "info";
  if (state === "ended" || state === "past_due") return "warn";
  if (state === "canceled") return "bad";
  return "off";
}

export function actionLabel(action: string): string {
  return ACTION_LABEL[action] ?? action;
}

export function userTitle(u: { email: string | null; name: string | null; id: string }): string {
  return u.name || u.email || `Account ${u.id.slice(0, 8)}`;
}
