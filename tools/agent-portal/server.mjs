// Sighter agent portal: shows the agent team, each agent's live status and report, the three
// orchestrators' merged lists, the final roadmap, and the screenshots the design agents review.
// Zero dependencies (Node 22). Agents write JSON files into runs/<run>/; this server only reads.
//
//   node tools/agent-portal/server.mjs        → http://localhost:4700
import { createServer } from "node:http";
import { existsSync, readFileSync, readdirSync, statSync, writeFileSync, mkdirSync } from "node:fs";
import { extname, join, normalize } from "node:path";
import { fileURLToPath } from "node:url";

const ROOT = fileURLToPath(new URL(".", import.meta.url));
const PORT = Number(process.env.PORT ?? 4700);
const RUNS = join(ROOT, "runs");
const SCREENS = join(ROOT, "screens");
mkdirSync(RUNS, { recursive: true });

const TYPES = { ".html": "text/html; charset=utf-8", ".png": "image/png", ".json": "application/json", ".js": "text/javascript", ".svg": "image/svg+xml" };

function readJson(path, fallback = null) {
  try {
    return JSON.parse(readFileSync(path, "utf8"));
  } catch {
    return fallback;
  }
}

function latestRun() {
  const pointer = join(RUNS, "current.json");
  const cur = readJson(pointer);
  if (cur?.id && existsSync(join(RUNS, cur.id))) return cur.id;
  const dirs = readdirSync(RUNS).filter((d) => statSync(join(RUNS, d)).isDirectory()).sort();
  return dirs.at(-1) ?? null;
}

function readDir(dir) {
  if (!existsSync(dir)) return {};
  const out = {};
  for (const f of readdirSync(dir)) if (f.endsWith(".json")) out[f.slice(0, -5)] = readJson(join(dir, f));
  return out;
}

function screens() {
  if (!existsSync(SCREENS)) return [];
  const list = [];
  for (const set of readdirSync(SCREENS)) {
    const dir = join(SCREENS, set);
    if (!statSync(dir).isDirectory()) continue;
    for (const f of readdirSync(dir).sort()) if (f.endsWith(".png")) list.push(`${set}/${f}`);
  }
  return list;
}

function state() {
  const id = latestRun();
  const runDir = id ? join(RUNS, id) : null;
  return {
    roster: readJson(join(ROOT, "roster.json"), { groups: [], agents: [], leads: [] }),
    run: runDir ? { id, ...readJson(join(runDir, "run.json"), {}) } : null,
    agents: runDir ? readDir(join(runDir, "agents")) : {},
    leads: runDir ? readDir(join(runDir, "leads")) : {},
    approvals: runDir ? readJson(join(runDir, "approvals.json"), {}) : {},
    screens: screens(),
  };
}

function send(res, code, body, type = "application/json") {
  res.writeHead(code, { "content-type": type, "cache-control": "no-store" });
  res.end(typeof body === "string" || Buffer.isBuffer(body) ? body : JSON.stringify(body));
}

createServer((req, res) => {
  const url = new URL(req.url, "http://x");
  if (url.pathname === "/" || url.pathname === "/index.html") {
    return send(res, 200, readFileSync(join(ROOT, "index.html")), TYPES[".html"]);
  }
  if (url.pathname === "/api/state") return send(res, 200, state());
  if (url.pathname === "/api/approve" && req.method === "POST") {
    let body = "";
    req.on("data", (c) => (body += c));
    req.on("end", () => {
      const id = latestRun();
      if (!id) return send(res, 409, { error: "no run" });
      const { key, approved } = readJsonSafe(body);
      const path = join(RUNS, id, "approvals.json");
      const cur = readJson(path, {});
      if (approved) cur[key] = true;
      else delete cur[key];
      writeFileSync(path, JSON.stringify(cur, null, 1));
      send(res, 200, cur);
    });
    return;
  }
  if (url.pathname.startsWith("/screens/")) {
    const rel = normalize(decodeURIComponent(url.pathname.slice("/screens/".length)));
    if (rel.startsWith("..")) return send(res, 400, { error: "bad path" });
    const file = join(SCREENS, rel);
    if (!existsSync(file)) return send(res, 404, { error: "not found" });
    return send(res, 200, readFileSync(file), TYPES[extname(file)] ?? "application/octet-stream");
  }
  send(res, 404, { error: "not found" });
}).listen(PORT, () => console.log(`Sighter agent portal on http://localhost:${PORT}`));

function readJsonSafe(s) {
  try {
    return JSON.parse(s);
  } catch {
    return {};
  }
}
