/**
 * The family panel's routes for the mock API (docs/API.md "Family panel"), kept out of
 * mock-api.ts: the phone's status, the location trail, places, messages, the day's summary and the
 * calm notifications, for Maya only (404 for anyone else), behind the family cookie.
 *
 * Test-only control routes (no auth):
 *   POST /__test/family-panel/reset {phone?: "online" | "none", location?: boolean}
 *   POST /__test/family-panel/notice {kind, place_name?, details?}   a new notification, now
 *   POST /__test/family-panel/reply {text}                           Maya answers by voice
 *   GET  /__test/family-panel/state                                  what the tests assert on
 * A message sent from the website is "delivered" after 1 s and "spoken" after 2 s.
 */
import { randomUUID } from "node:crypto";
import type { IncomingMessage, ServerResponse } from "node:http";
import { MAYA } from "./fixtures";

type Json = Record<string, unknown>;

const FAMILY_COOKIE = "blinder_family=mock-family-session";
const HOME = { lat: 33.8938, lng: 35.5018 };

interface Panel {
  phone: "online" | "none";
  location: boolean;
  places: Json[];
  messages: Json[];
  summaries: Json[];
  notices: Json[];
  summaryPosts: number;
  reads: number;
}

function ago(ms: number): string {
  return new Date(Date.now() - ms).toISOString();
}

function localDay(msAgo = 0): string {
  const d = new Date(Date.now() - msAgo);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
}

function seed(phone: "online" | "none" = "online", location = true): Panel {
  return {
    phone,
    location,
    places: [
      {
        id: randomUUID(),
        name: "Home",
        kind: "home",
        latitude: HOME.lat + 0.0004,
        longitude: HOME.lng - 0.0003,
        radius_m: 150,
        notify_leave: true,
        notify_arrive: true,
        is_inside: true,
        state_changed_at: ago(20 * 60_000),
        created_at: ago(86_400_000),
      },
    ],
    messages: [
      {
        id: randomUUID(),
        direction: "to_person",
        text: "Dinner is at eight tonight.",
        language: "en",
        created_at: ago(50 * 60_000),
        delivered_at: ago(50 * 60_000 - 3000),
        spoken_at: ago(50 * 60_000 - 6000),
        read_at: null,
        sender_name: "Nadia Haddad",
        mine: true,
      },
      {
        id: randomUUID(),
        direction: "from_person",
        text: "Perfect, I will be there.",
        language: "en",
        created_at: ago(48 * 60_000),
        delivered_at: null,
        spoken_at: null,
        read_at: null,
        sender_name: "Maya",
        mine: false,
      },
    ],
    summaries: [
      {
        day: localDay(86_400_000),
        summary:
          "Maya used Sighter for about 35 minutes and asked 4 questions, mostly about signs. She left Home at 9:50 and came back at 12:15.",
        stats: { questions: 4, minutes_active: 35, places_visited: ["Home"], messages: 0, danger_alerts: 0 },
        language: "en",
        model: "claude-sonnet-5-5",
        generated_at: ago(86_400_000 - 3600_000),
      },
    ],
    notices: [
      {
        id: randomUUID(),
        person: { id: MAYA.id, name: "Maya Haddad" },
        kind: "arrived_place",
        place_name: "Home",
        details: {},
        created_at: ago(20 * 60_000),
      },
      {
        id: randomUUID(),
        person: { id: MAYA.id, name: "Maya Haddad" },
        kind: "low_battery",
        place_name: null,
        details: { battery_level: 0.14 },
        created_at: ago(26 * 3600_000),
      },
    ],
    summaryPosts: 0,
    reads: 0,
  };
}

let panel = seed();

function send(res: ServerResponse, status: number, body?: unknown): true {
  if (body === undefined) {
    res.writeHead(status);
    res.end();
  } else {
    res.writeHead(status, { "Content-Type": "application/json" });
    res.end(JSON.stringify(body));
  }
  return true;
}

async function readJson(req: IncomingMessage): Promise<Json> {
  const chunks: Buffer[] = [];
  for await (const c of req) chunks.push(c as Buffer);
  const raw = Buffer.concat(chunks).toString("utf8");
  return raw ? (JSON.parse(raw) as Json) : {};
}

function status(): Json {
  if (panel.phone === "none") return { devices: [] };
  return {
    devices: [
      {
        device_id: "d0d0d0d0-0000-4000-8000-00000000d001",
        device_name: "Maya's iPhone",
        battery_level: 0.62,
        battery_state: "unplugged",
        camera_on: true,
        streaming: true,
        thermal: "nominal",
        network: "wifi",
        app_version: "1.4 (27)",
        reported_at: ago(40_000),
        online: true,
      },
    ],
  };
}

function locations(): Json {
  if (!panel.location) return { latest: null, points: [] };
  const points = Array.from({ length: 12 }, (_, i) => ({
    latitude: HOME.lat - 0.004 + i * 0.00035,
    longitude: HOME.lng + 0.003 - i * 0.00026,
    accuracy_m: 12,
    recorded_at: ago((12 - i) * 5 * 60_000),
  }));
  return { latest: points.at(-1), points };
}

function placeFrom(body: Json, base?: Json): Json | string {
  const merged = { ...(base ?? {}), ...body };
  const name = String(merged.name ?? "").trim();
  if (!name || name.length > 80) return "name must be 1 to 80 characters";
  const radius = Number(merged.radius_m ?? 150);
  if (!(radius >= 30 && radius <= 2000)) return "radius_m must be between 30 and 2000";
  return {
    id: base?.id ?? randomUUID(),
    name,
    kind: merged.kind ?? "other",
    latitude: Number(merged.latitude),
    longitude: Number(merged.longitude),
    radius_m: radius,
    notify_leave: merged.notify_leave !== false,
    notify_arrive: merged.notify_arrive !== false,
    is_inside: base ? base.is_inside : null,
    state_changed_at: base ? base.state_changed_at : null,
    created_at: base?.created_at ?? new Date().toISOString(),
  };
}

/** Answers the family panel routes; false when the request is not one of them. */
export async function familyPanelRoute(
  req: IncomingMessage,
  res: ServerResponse,
  path: string,
  method: string,
): Promise<boolean> {
  // ---- test control
  if (path.startsWith("/__test/family-panel/")) {
    const what = path.slice("/__test/family-panel/".length);
    if (what === "reset" && method === "POST") {
      const body = await readJson(req);
      panel = seed(body.phone === "none" ? "none" : "online", body.location !== false);
      return send(res, 200, { ok: true });
    }
    if (what === "notice" && method === "POST") {
      const body = await readJson(req);
      const notice = {
        id: randomUUID(),
        person: { id: MAYA.id, name: "Maya Haddad" },
        kind: body.kind ?? "left_place",
        place_name: body.place_name ?? null,
        details: body.details ?? {},
        created_at: new Date().toISOString(),
      };
      panel.notices.unshift(notice);
      return send(res, 200, notice);
    }
    if (what === "reply" && method === "POST") {
      const body = await readJson(req);
      const reply = {
        id: randomUUID(),
        direction: "from_person",
        text: String(body.text ?? "OK"),
        language: "en",
        created_at: new Date().toISOString(),
        delivered_at: null,
        spoken_at: null,
        read_at: null,
        sender_name: "Maya",
        mine: false,
      };
      panel.messages.push(reply);
      return send(res, 200, reply);
    }
    if (what === "state" && method === "GET") {
      return send(res, 200, {
        places: panel.places,
        messages: panel.messages,
        summaryPosts: panel.summaryPosts,
        reads: panel.reads,
      });
    }
    return send(res, 404, { detail: `No mock route for ${method} ${path}` });
  }

  const isNotices = path === "/api/family/notifications";
  const m =
    /^\/api\/family\/people\/([\w-]+)\/(status|locations|places|messages|summaries)(?:\/([\w-]+))?$/.exec(
      path,
    );
  if (!isNotices && !m) return false;
  if (!(req.headers.cookie ?? "").split(/;\s*/).includes(FAMILY_COOKIE)) {
    return send(res, 401, { detail: "sign in required" });
  }
  if (isNotices && method === "GET") return send(res, 200, panel.notices.slice(0, 30));
  if (!m) return false;
  const [, pid, what, sub] = m;
  if (pid !== MAYA.id) return send(res, 404, { detail: "no such person" });

  if (what === "status" && method === "GET" && !sub) return send(res, 200, status());
  if (what === "locations" && method === "GET" && !sub) return send(res, 200, locations());

  if (what === "places") {
    if (!sub && method === "GET") return send(res, 200, { places: panel.places });
    if (!sub && method === "POST") {
      if (panel.places.length >= 30) return send(res, 409, { detail: "30 places at most" });
      const place = placeFrom(await readJson(req));
      if (typeof place === "string") return send(res, 422, { detail: place });
      panel.places.push(place);
      return send(res, 201, place);
    }
    const index = panel.places.findIndex((p) => p.id === sub);
    if (sub && index < 0) return send(res, 404, { detail: "no such place" });
    if (sub && method === "PATCH") {
      const place = placeFrom(await readJson(req), panel.places[index]);
      if (typeof place === "string") return send(res, 422, { detail: place });
      panel.places[index] = place;
      return send(res, 200, place);
    }
    if (sub && method === "DELETE") {
      panel.places.splice(index, 1);
      return send(res, 204);
    }
  }

  if (what === "messages") {
    if (!sub && method === "GET") return send(res, 200, { messages: panel.messages.slice(-50) });
    if (sub === "read" && method === "POST") {
      const at = new Date().toISOString();
      let marked = 0;
      for (const msg of panel.messages) {
        if (msg.direction === "from_person" && !msg.read_at) {
          msg.read_at = at;
          marked += 1;
        }
      }
      panel.reads += 1;
      return send(res, 200, { marked });
    }
    if (!sub && method === "POST") {
      const body = await readJson(req);
      const text = String(body.text ?? "").trim();
      if (!text || text.length > 500) return send(res, 422, { detail: "text must be 1 to 500 characters" });
      const msg: Json = {
        id: randomUUID(),
        direction: "to_person",
        text,
        language: body.language ?? "en",
        created_at: new Date().toISOString(),
        delivered_at: null,
        spoken_at: null,
        read_at: null,
        sender_name: "Nadia Haddad",
        mine: true,
      };
      panel.messages.push(msg);
      setTimeout(() => (msg.delivered_at = new Date().toISOString()), 1000);
      setTimeout(() => (msg.spoken_at = new Date().toISOString()), 2000);
      return send(res, 201, msg);
    }
  }

  if (what === "summaries" && !sub) {
    if (method === "GET") {
      return send(res, 200, { today: localDay(), timezone: "Asia/Beirut", summaries: panel.summaries });
    }
    if (method === "POST") {
      const body = await readJson(req);
      panel.summaryPosts += 1;
      await new Promise((r) => setTimeout(r, 400));
      const summary = {
        day: localDay(),
        summary:
          "Maya used Sighter for about 48 minutes today and asked 6 questions, mostly about signs and doors. She arrived Home at " +
          new Date(Date.now() - 20 * 60_000).toLocaleTimeString("en-GB", {
            hour: "2-digit",
            minute: "2-digit",
          }) +
          ". You exchanged 2 messages.",
        stats: { questions: 6, minutes_active: 48, places_visited: ["Home"], messages: 2, danger_alerts: 0 },
        language: typeof body.language === "string" ? body.language : "en",
        model: "claude-sonnet-5-5",
        generated_at: new Date().toISOString(),
      };
      panel.summaries = [summary, ...panel.summaries.filter((s) => s.day !== summary.day)];
      return send(res, 200, summary);
    }
  }

  return send(res, 404, { detail: `No mock route for ${method} ${path}` });
}
