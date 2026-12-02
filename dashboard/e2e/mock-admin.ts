/**
 * The admin panel's part of the mock API (docs/API.md "Admin panel", /api/admin/*), used by
 * e2e/admin.spec.ts. e2e/mock-api.ts hands every /api/admin/* request (and GET /__test/admin)
 * to `handleAdmin`, and calls `resetAdmin` on /__test/reset.
 *
 * Seed: Maya (person, on a trial, one phone online), Karim (person, no plan) and Nadia
 * (family, looks after Maya and pays for her demo plan).
 */
import type { IncomingMessage, ServerResponse } from "node:http";
import { KARIM, MAYA } from "./fixtures";

const SESSION = "mock-admin-session";
const DAY = 86_400_000;

export const NADIA = {
  id: "5b7e2d10-3c4a-4e8f-9a1b-7c6d5e4f3a21",
  email: "nadia@example.com",
  name: "Nadia",
};

type Json = Record<string, unknown>;

interface User {
  id: string;
  email: string | null;
  name: string;
  role: "person" | "family";
  sign_in: string[];
  created_at: string;
  last_login_at: string | null;
  disabled: boolean;
  password: string | null;
}

interface Sub {
  status: string;
  trial_ends_at: string | null;
  current_period_end: string | null;
  canceled_at: string | null;
  created_at: string;
}

interface Flag {
  key: string;
  user_id: string | null;
  enabled: boolean;
  note: string | null;
  updated_by: string;
  updated_at: string;
}

interface Audit {
  id: number;
  at: string;
  actor: string;
  action: string;
  target_user_id: string | null;
  target_email: string | null;
  details: Json;
}

const FEATURES = [
  ["soundAlerts", "Sound alerts", "Sound + 3D-audio finder"],
  ["objectFinder", "Object finder (3D audio)", "Sound + 3D-audio finder"],
  ["depth", "Depth (distances)", "Vision"],
  ["pointing", "Pointing", "Vision"],
  ["documents", "Documents", "Vision"],
  ["colors", "Colors", "Image"],
  ["light", "Light", "Image"],
  ["pedestrianLight", "Pedestrian light", "Image"],
  ["narration", "Narration", "Narration + photo"],
  ["photoDescribe", "Describe a photo", "Narration + photo"],
  ["locationSharing", "Share my location with my family", "Family link"],
  ["familyMessages", "Family messages", "Family link"],
].map(([key, label, group]) => ({ key, label, group }));

function iso(msFromNow: number): string {
  return new Date(Date.now() + msFromNow).toISOString();
}

function seed() {
  const users: User[] = [
    {
      id: MAYA.id,
      email: MAYA.email,
      name: MAYA.name,
      role: "person",
      sign_in: ["apple", "password"],
      created_at: iso(-3 * DAY),
      last_login_at: iso(-2 * 60_000),
      disabled: false,
      password: "old-password",
    },
    {
      id: KARIM.id,
      email: KARIM.email,
      name: KARIM.name,
      role: "person",
      sign_in: ["apple"],
      created_at: iso(-9 * DAY),
      last_login_at: iso(-DAY),
      disabled: false,
      password: null,
    },
    {
      id: NADIA.id,
      email: NADIA.email,
      name: NADIA.name,
      role: "family",
      sign_in: ["password"],
      created_at: iso(-3 * DAY - 3_600_000),
      last_login_at: iso(-3_600_000),
      disabled: false,
      password: "family-pass",
    },
  ];
  const subs = new Map<string, Sub>([
    [
      MAYA.id,
      {
        status: "trialing",
        trial_ends_at: iso(4 * DAY),
        current_period_end: iso(4 * DAY),
        canceled_at: null,
        created_at: iso(-3 * DAY),
      },
    ],
  ]);
  const devices = new Map<
    string,
    { id: string; name: string; created_at: string; last_seen_at: string; revoked_at: string | null }[]
  >([
    [
      MAYA.id,
      [
        {
          id: "7f3a5e1c-2b9d-4c6e-8f10-3a4b5c6d7e8f",
          name: "Maya's iPhone",
          created_at: iso(-3 * DAY),
          last_seen_at: iso(-20_000),
          revoked_at: null,
        },
      ],
    ],
  ]);
  return { users, subs, devices, flags: [] as Flag[], audit: [] as Audit[], nextAudit: 1 };
}

let state = seed();

export function resetAdmin() {
  state = seed();
}

function send(res: ServerResponse, status: number, body?: unknown) {
  if (body === undefined) {
    res.writeHead(status);
    res.end();
    return;
  }
  res.writeHead(status, { "Content-Type": "application/json" });
  res.end(JSON.stringify(body));
}

async function readJson(req: IncomingMessage): Promise<Json> {
  const chunks: Buffer[] = [];
  for await (const c of req) chunks.push(c as Buffer);
  const raw = Buffer.concat(chunks).toString("utf8");
  return raw ? (JSON.parse(raw) as Json) : {};
}

function authed(req: IncomingMessage): boolean {
  return (req.headers.cookie ?? "").split(/;\s*/).includes(`blinder_session=${SESSION}`);
}

function log(action: string, user: User | null, details: Json = {}, email?: string | null) {
  state.audit.unshift({
    id: state.nextAudit++,
    at: new Date().toISOString(),
    actor: "admin",
    action,
    target_user_id: user ? user.id : null,
    target_email: user ? user.email : (email ?? null),
    details,
  });
}

function allows(sub: Sub | undefined): boolean {
  if (!sub) return true;
  const now = Date.now();
  const end = (v: string | null) => (v ? new Date(v).getTime() : null);
  if (sub.status === "trialing") return (end(sub.trial_ends_at) ?? 0) > now;
  if (sub.status === "active")
    return end(sub.current_period_end) == null || end(sub.current_period_end)! > now;
  if (sub.status === "canceled") return (end(sub.current_period_end) ?? 0) > now;
  return false;
}

function planState(user: User): string | null {
  if (user.role !== "person") return null;
  const sub = state.subs.get(user.id);
  if (!sub) return "none";
  if ((sub.status === "trialing" || sub.status === "active") && !allows(sub)) return "ended";
  return sub.status;
}

function planJson(userId: string): Json | null {
  const sub = state.subs.get(userId);
  if (!sub) return null;
  return {
    id: `sub-${userId}`,
    plan: "sighter_plus",
    price_cents: 999,
    currency: "usd",
    card_brand: userId === MAYA.id ? "visa" : null,
    card_last4: userId === MAYA.id ? "4242" : null,
    demo: true,
    payer_user_id: userId === MAYA.id ? NADIA.id : null,
    allows_use: allows(sub),
    ...sub,
  };
}

function flagJson(f: Flag): Json {
  const u = state.users.find((x) => x.id === f.user_id);
  return { ...f, state: f.enabled ? "allowed" : "off", email: u?.email ?? null, name: u?.name ?? null };
}

function rowJson(u: User): Json {
  const devices = (state.devices.get(u.id) ?? []).filter((d) => !d.revoked_at);
  return {
    id: u.id,
    email: u.email,
    name: u.name,
    role: u.role,
    created_at: u.created_at,
    last_login_at: u.last_login_at,
    last_seen_at: devices[0]?.last_seen_at ?? null,
    disabled: u.disabled,
    devices: devices.length,
    plan_state: planState(u),
    plan: planJson(u.id),
  };
}

function link(u: User, since: string): Json {
  return { id: u.id, email: u.email, name: u.name, role: u.role, relationship: "parent", since };
}

function detail(u: User): Json {
  const maya = state.users.find((x) => x.id === MAYA.id);
  const nadia = state.users.find((x) => x.id === NADIA.id);
  return {
    user: {
      id: u.id,
      email: u.email,
      name: u.name,
      role: u.role,
      sign_in: u.sign_in,
      created_at: u.created_at,
      last_login_at: u.last_login_at,
      disabled: u.disabled,
      disabled_at: u.disabled ? new Date().toISOString() : null,
    },
    plan_state: planState(u),
    plan: planJson(u.id),
    devices: (state.devices.get(u.id) ?? []).map((d) => ({
      ...d,
      live: !d.revoked_at && Date.now() - new Date(d.last_seen_at).getTime() < 120_000,
      status: d.revoked_at
        ? null
        : {
            reported_at: d.last_seen_at,
            battery_level: 0.62,
            battery_state: "unplugged",
            camera_on: true,
            streaming: true,
            network: "wifi",
            app_version: "1.4 (27)",
          },
    })),
    cares_for: u.id === NADIA.id && maya ? [link(maya, maya.created_at)] : [],
    cared_for_by: u.id === MAYA.id && nadia ? [link(nadia, u.created_at)] : [],
    paying_for:
      u.id === NADIA.id && maya
        ? [{ id: maya.id, email: maya.email, name: maya.name, plan: planJson(maya.id) }]
        : [],
    counts: {
      frames: u.id === MAYA.id ? 42 : 0,
      questions: u.id === MAYA.id ? 7 : 0,
      door_alerts: 3,
      danger_alerts: u.id === MAYA.id ? 1 : 0,
      ai_calls: 18,
      ai_cost_usd: 0.0731,
    },
    features: state.flags.filter((f) => f.user_id === u.id).map(flagJson),
    audit: state.audit.filter((a) => a.target_user_id === u.id).slice(0, 20),
  };
}

function days(fn: (i: number) => Json): Json[] {
  const today = new Date();
  today.setUTCHours(0, 0, 0, 0);
  return Array.from({ length: 14 }, (_, i) => {
    const d = new Date(today.getTime() - (13 - i) * DAY);
    return { day: d.toISOString().slice(0, 10), ...fn(i) };
  });
}

function overview(): Json {
  const people = state.users.filter((u) => u.role === "person");
  const plans: Record<string, number> = {
    trialing: 0,
    active: 0,
    canceled: 0,
    past_due: 0,
    ended: 0,
    none: 0,
  };
  let mrr = 0;
  for (const p of people) {
    const s = planState(p) ?? "none";
    plans[s] = (plans[s] ?? 0) + 1;
    if (s === "trialing" || s === "active") mrr += 999;
  }
  return {
    generated_at: new Date().toISOString(),
    families: state.users.filter((u) => u.role === "family").length,
    people: people.length,
    plans,
    demo_revenue: { mrr_cents: mrr, currency: "usd", note: "demo, never charged" },
    signups_per_day: days((i) => ({ families: i === 10 ? 1 : 0, people: i === 10 ? 1 : i === 4 ? 1 : 0 })),
    questions_per_day: days((i) => ({ count: (i * 7) % 11 })),
    danger_alerts_per_day: days((i) => ({ count: i === 12 ? 1 : 0 })),
    answers_last_7_days: 31,
    median_answer_ms: 1120,
    median_first_sentence_ms: 840,
    phones_live: {
      count: 1,
      streaming: 1,
      publishing_video: 1,
      phones: [
        {
          device_id: "7f3a5e1c-2b9d-4c6e-8f10-3a4b5c6d7e8f",
          device_name: "Maya's iPhone",
          user_id: MAYA.id,
          email: MAYA.email,
          name: MAYA.name,
          last_seen_at: iso(-20_000),
          streaming: true,
          camera_on: true,
          battery_level: 0.62,
        },
      ],
    },
  };
}

function usage(): Json {
  const row = (provider: string, purpose: string, t: number, w: number, m: number, calls: number) => ({
    provider,
    purpose,
    today_usd: t,
    week_usd: w,
    month_usd: m,
    calls_today: Math.round(calls / 7),
    calls_week: calls,
    calls_month: calls * 2,
    failed_week: purpose === "answer" ? 1 : 0,
  });
  return {
    generated_at: new Date().toISOString(),
    month_start: new Date(new Date().setUTCDate(1)).toISOString(),
    totals: { today_usd: 0.1854, week_usd: 1.2731, month_usd: 2.4102 },
    by_provider: [
      { provider: "anthropic", today_usd: 0.1854, week_usd: 1.2731, month_usd: 2.4102 },
      { provider: "elevenlabs", today_usd: 0, week_usd: 0, month_usd: 0 },
    ],
    by_purpose: [
      row("anthropic", "answer", 0.12, 0.9, 1.7, 31),
      row("anthropic", "verify", 0.06, 0.35, 0.68, 410),
      row("anthropic", "understand", 0.0054, 0.0231, 0.0302, 12),
      row("elevenlabs", "tts", 0, 0, 0, 64),
    ],
    daily: days((i) => ({ anthropic: i > 9 ? 0.1 + i / 100 : 0, elevenlabs: 0, gemini: 0 })),
    per_question: {
      questions_week: 36,
      answers_week: 31,
      claude_usd_per_answer: 0.029,
      all_usd_per_question: 0.0354,
    },
    claude_tokens_month: { input: 812_400, output: 22_100 },
    elevenlabs: {
      characters_month: 8_600,
      monthly_limit: 10_000,
      share: 0.86,
      warning: true,
      over: false,
      plan: "free",
      note: "counted by our server",
    },
    latency: [
      { provider: "anthropic", purpose: "answer", p50_ms: 1104, p90_ms: 1770, calls: 30 },
      { provider: "elevenlabs", purpose: "tts", p50_ms: 310, p90_ms: 520, calls: 64 },
    ],
    prices: {
      "claude-sonnet-5-5": { input: 2, output: 10, cache_read: 0.1, cache_write: 2.5 },
      "claude-opus-5-5": { input: 4, output: 20, cache_read: 0.2, cache_write: 5 },
      "claude-haiku-5-5": { input: 0.1, output: 0.5, cache_read: 0.01, cache_write: 0.125 },
    },
  };
}

function health(): Json {
  const beat = (name: string, ageS: number) => ({
    name,
    last_seen_at: iso(-ageS * 1000),
    age_seconds: ageS,
    up: ageS < 90,
    info: {},
  });
  return {
    generated_at: new Date().toISOString(),
    api: { status: "ok", checks: { db: true, qdrant: true, storage: true, bus: true } },
    embedder: true,
    services: [beat("cleanup", 12), beat("ingest", 2), beat("verify", 3), beat("worker-ocr", 400)],
    disk: { total_bytes: 494e9, used_bytes: 430e9, free_bytes: 64e9, free_share: 0.13 },
    load: [2.31, 2.05, 1.88],
    cpus: 10,
    db_size_bytes: 48_234_496,
    frames_stored: 42,
    oldest_frame_at: iso(-540_000),
    retention_seconds: 600,
  };
}

function features(): Json {
  const everyone: Record<string, Json> = {};
  for (const f of state.flags.filter((x) => x.user_id === null)) everyone[f.key] = flagJson(f);
  return {
    features: FEATURES,
    everyone,
    accounts: state.flags.filter((x) => x.user_id !== null).map(flagJson),
    history: state.audit.filter((a) => a.action.startsWith("feature.")).slice(0, 30),
  };
}

/** Handles /api/admin/* (and GET /__test/admin). Returns false for any other path. */
export async function handleAdmin(req: IncomingMessage, res: ServerResponse, url: URL): Promise<boolean> {
  const path = url.pathname;
  const method = req.method ?? "GET";
  if (path === "/__test/admin" && method === "GET") {
    send(res, 200, { flags: state.flags, audit: state.audit, users: state.users.map((u) => u.id) });
    return true;
  }
  if (!path.startsWith("/api/admin/")) return false;
  if (!authed(req)) {
    send(res, 401, { detail: "login required" });
    return true;
  }

  if (path === "/api/admin/overview" && method === "GET") return (send(res, 200, overview()), true);
  if (path === "/api/admin/usage" && method === "GET") return (send(res, 200, usage()), true);
  if (path === "/api/admin/health" && method === "GET") return (send(res, 200, health()), true);
  if (path === "/api/admin/features" && method === "GET") return (send(res, 200, features()), true);

  if (path === "/api/admin/users" && method === "GET") {
    const q = (url.searchParams.get("q") ?? "").toLowerCase();
    const role = url.searchParams.get("role");
    const items = state.users
      .filter((u) => !q || `${u.email ?? ""} ${u.name}`.toLowerCase().includes(q))
      .filter((u) => !role || u.role === role)
      .map(rowJson);
    send(res, 200, { total: items.length, items });
    return true;
  }

  const userMatch = path.match(/^\/api\/admin\/users\/([^/]+)(\/plan|\/password|\/signout)?$/);
  if (userMatch) {
    const user = state.users.find((u) => u.id === userMatch[1]);
    if (!user) return (send(res, 404, { detail: "no such account" }), true);
    const sub = userMatch[2];
    if (!sub && method === "GET") return (send(res, 200, detail(user)), true);
    if (!sub && method === "PATCH") {
      const body = await readJson(req);
      user.disabled = body.disabled === true;
      let out = 0;
      if (user.disabled)
        for (const d of state.devices.get(user.id) ?? [])
          if (!d.revoked_at) {
            d.revoked_at = new Date().toISOString();
            out++;
          }
      log(user.disabled ? "account.disable" : "account.enable", user, { phones_signed_out: out });
      return (send(res, 200, detail(user)), true);
    }
    if (!sub && method === "DELETE") {
      const confirm = (url.searchParams.get("confirm") ?? "").trim().toLowerCase();
      if (confirm !== (user.email ?? "delete").toLowerCase())
        return (send(res, 422, { detail: "type the account's email to confirm" }), true);
      state.users = state.users.filter((u) => u.id !== user.id);
      state.subs.delete(user.id);
      state.flags = state.flags.filter((f) => f.user_id !== user.id);
      log(
        "account.delete",
        null,
        { user_id: user.id, role: user.role, frames: 42, phones_signed_out: 1 },
        user.email,
      );
      return (send(res, 204), true);
    }
    if (sub === "/password" && method === "POST") {
      if (!user.email) return (send(res, 409, { detail: "this account has no email to sign in with" }), true);
      user.password = "abcd-efgh-jkmn";
      let out = 0;
      for (const d of state.devices.get(user.id) ?? [])
        if (!d.revoked_at) {
          d.revoked_at = new Date().toISOString();
          out++;
        }
      log("account.password_reset", user, { phones_signed_out: out });
      return (send(res, 200, { password: user.password, phones_signed_out: out }), true);
    }
    if (sub === "/signout" && method === "POST") {
      let out = 0;
      for (const d of state.devices.get(user.id) ?? [])
        if (!d.revoked_at) {
          d.revoked_at = new Date().toISOString();
          out++;
        }
      log("account.signout_all", user, { phones_signed_out: out });
      return (send(res, 200, { phones_signed_out: out }), true);
    }
    if (sub === "/plan" && method === "POST") {
      if (user.role !== "person")
        return (send(res, 409, { detail: "plans belong to the person, not the family account" }), true);
      const body = await readJson(req);
      const now = Date.now();
      let s = state.subs.get(user.id);
      const before = s ? { ...s } : null;
      if (body.action === "extend_trial") {
        const days = body.days === 30 ? 30 : 7;
        const current = s?.status === "trialing" && s.trial_ends_at ? new Date(s.trial_ends_at).getTime() : 0;
        const start = Math.max(now, current);
        const end = new Date(start + days * DAY).toISOString();
        s = {
          ...(s ?? { created_at: new Date().toISOString() }),
          status: "trialing",
          trial_ends_at: end,
          current_period_end: end,
          canceled_at: null,
        };
      } else if (!s) {
        return (send(res, 409, { detail: "this person has no plan yet" }), true);
      } else if (body.action === "end_trial") {
        if (s.status !== "trialing") return (send(res, 409, { detail: "the plan is not a trial" }), true);
        s = { ...s, trial_ends_at: new Date().toISOString(), current_period_end: new Date().toISOString() };
      } else if (body.action === "cancel") {
        s = {
          ...s,
          status: "canceled",
          canceled_at: new Date().toISOString(),
          current_period_end: new Date().toISOString(),
        };
      } else {
        s = {
          ...s,
          status: "active",
          canceled_at: null,
          current_period_end: new Date(now + 30 * DAY).toISOString(),
        };
      }
      state.subs.set(user.id, s);
      log(`plan.${String(body.action)}`, user, { days: body.days ?? null, from: before, to: s });
      return (send(res, 200, detail(user)), true);
    }
  }

  const featureMatch = path.match(/^\/api\/admin\/features\/([^/]+)$/);
  if (featureMatch && method === "POST") {
    const key = featureMatch[1];
    if (!FEATURES.some((f) => f.key === key)) return (send(res, 404, { detail: "no such feature" }), true);
    const body = await readJson(req);
    const userId = (body.user_id as string | null) ?? null;
    const target = userId ? state.users.find((u) => u.id === userId) : null;
    if (userId && !target) return (send(res, 404, { detail: "no such account" }), true);
    const old = state.flags.find((f) => f.key === key && f.user_id === userId);
    const before = old ? (old.enabled ? "allowed" : "off") : "default";
    state.flags = state.flags.filter((f) => f !== old);
    if (body.state !== "default") {
      state.flags.unshift({
        key,
        user_id: userId,
        enabled: body.state === "allowed",
        note: (body.note as string | null) ?? null,
        updated_by: "admin",
        updated_at: new Date().toISOString(),
      });
    }
    if (before !== body.state)
      log("feature.set", target ?? null, {
        key,
        scope: userId ? "account" : "everyone",
        from: before,
        to: body.state,
      });
    send(res, 200, features());
    return true;
  }

  if (path === "/api/admin/audit" && method === "GET") {
    const action = url.searchParams.get("action");
    const user = (url.searchParams.get("user") ?? "").toLowerCase();
    const before = Number(url.searchParams.get("before_id") ?? 0);
    const limit = Number(url.searchParams.get("limit") ?? 50);
    const rows = state.audit
      .filter((a) => !action || (action.endsWith(".") ? a.action.startsWith(action) : a.action === action))
      .filter(
        (a) => !user || a.target_user_id === user || (a.target_email ?? "").toLowerCase().includes(user),
      )
      .filter((a) => !before || a.id < before);
    const items = rows.slice(0, limit);
    send(res, 200, {
      items,
      actions: [...new Set(state.audit.map((a) => a.action))].sort(),
      next_before_id: items.length === limit ? items[items.length - 1].id : null,
    });
    return true;
  }

  send(res, 404, { detail: `No mock admin route for ${method} ${path}` });
  return true;
}
