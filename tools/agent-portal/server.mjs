// Sighter Ops — the operations room for the agent review team.
// Shows every agent live: what it is doing right now (from its workflow transcript), tool calls,
// tokens, time, its report; the three orchestrators; the Chief's roadmap; the screenshots.
// Zero dependencies (Node 22). Agents write JSON reports into runs/<run>/; transcripts are read
// incrementally from the workflow's transcript folder named in runs/<run>/run.json.
//
//   node tools/agent-portal/server.mjs        → http://localhost:4700
import { createServer } from "node:http";
import { closeSync, existsSync, mkdirSync, openSync, readFileSync, readSync, readdirSync, statSync, writeFileSync } from "node:fs";
import { basename, extname, join, normalize } from "node:path";
import { fileURLToPath } from "node:url";

const ROOT = fileURLToPath(new URL(".", import.meta.url));
const PORT = Number(process.env.PORT ?? 4700);
const RUNS = join(ROOT, "runs");
const SCREENS = join(ROOT, "screens");
const REPO = "/Users/mckinsey/blinder/";
mkdirSync(RUNS, { recursive: true });

const TYPES = { ".html": "text/html; charset=utf-8", ".png": "image/png", ".json": "application/json" };

const readJson = (path, fallback = null) => {
  try {
    return JSON.parse(readFileSync(path, "utf8"));
  } catch {
    return fallback;
  }
};

function latestRun() {
  const cur = readJson(join(RUNS, "current.json"));
  if (cur?.id && existsSync(join(RUNS, cur.id))) return cur.id;
  return readdirSync(RUNS).filter((d) => statSync(join(RUNS, d)).isDirectory()).sort().at(-1) ?? null;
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

// ------------------------------------------------------------------ live transcripts

const short = (p) => String(p ?? "").replace(REPO, "").replace(/^\/Users\/mckinsey\//, "~/");

/** One plain-language line for a tool call. */
function describe(name, input = {}) {
  switch (name) {
    case "Read": {
      const p = short(input.file_path);
      if (p.endsWith(".png")) return { verb: "Looking at", what: basename(p).replace(/^_/, "").replace(".png", "") };
      return { verb: "Reading", what: p };
    }
    case "Grep":
      return { verb: "Searching", what: `“${String(input.pattern ?? "").slice(0, 48)}”${input.path ? ` in ${short(input.path)}` : ""}` };
    case "Glob":
      return { verb: "Listing", what: `${input.pattern ?? ""}${input.path ? ` in ${short(input.path)}` : ""}` };
    case "Bash":
      return { verb: "Running", what: String(input.description || input.command || "").slice(0, 90) };
    case "Write":
      return { verb: short(input.file_path).includes("agent-portal/runs") ? "Filing report" : "Writing", what: basename(short(input.file_path)) };
    case "StructuredOutput":
      return { verb: "Submitting", what: "final report" };
    case "ToolSearch":
      return { verb: "Loading", what: "tools" };
    default:
      return { verb: name, what: "" };
  }
}

/** Per transcript file: byte offset already parsed, and what we know so far. */
const cache = new Map();

function parseTranscript(file) {
  let st;
  try {
    st = statSync(file);
  } catch {
    return null;
  }
  let rec = cache.get(file);
  if (!rec) {
    const meta = readJson(file.replace(/\.jsonl$/, ".meta.json"), {});
    rec = { offset: 0, rest: "", label: meta.description ?? basename(file), phase: meta.workflowPhase ?? "", start: null, last: null, tools: 0, out: 0, context: 0, events: [], current: null };
    cache.set(file, rec);
  }
  if (st.size > rec.offset) {
    const fd = openSync(file, "r");
    const buf = Buffer.alloc(st.size - rec.offset);
    readSync(fd, buf, 0, buf.length, rec.offset);
    closeSync(fd);
    rec.offset = st.size;
    const lines = (rec.rest + buf.toString("utf8")).split("\n");
    rec.rest = lines.pop() ?? "";
    for (const line of lines) {
      if (!line.trim()) continue;
      let d;
      try {
        d = JSON.parse(line);
      } catch {
        continue;
      }
      const ts = d.timestamp ? Date.parse(d.timestamp) : null;
      if (ts) {
        rec.start ??= ts;
        rec.last = ts;
      }
      if (d.type !== "assistant") continue;
      const u = d.message?.usage;
      if (u) {
        rec.out += u.output_tokens ?? 0;
        rec.context = (u.input_tokens ?? 0) + (u.cache_read_input_tokens ?? 0) + (u.cache_creation_input_tokens ?? 0);
      }
      for (const c of d.message?.content ?? []) {
        if (c.type !== "tool_use") continue;
        rec.tools++;
        const ev = { t: ts, tool: c.name, ...describe(c.name, c.input) };
        rec.current = ev;
        rec.events.push(ev);
        if (rec.events.length > 60) rec.events.shift();
      }
    }
  }
  return rec;
}

function liveAgents(dirs) {
  const out = {};
  for (const dir of [dirs].flat()) {
  if (!dir || !existsSync(dir)) continue;
  for (const f of readdirSync(dir)) {
    if (!f.startsWith("agent-") || !f.endsWith(".jsonl")) continue;
    const rec = parseTranscript(join(dir, f));
    if (!rec) continue;
    const prev = out[rec.label];
    if (!prev || (rec.start ?? 0) > (prev.start ?? 0)) out[rec.label] = rec;
  }
  }
  return out;
}

// ------------------------------------------------------------------ state

function state() {
  const id = latestRun();
  const runDir = id ? join(RUNS, id) : null;
  const run = runDir ? { id, ...readJson(join(runDir, "run.json"), {}) } : null;
  const roster = readJson(join(ROOT, "roster.json"), { groups: [], agents: [], leads: [] });
  const live = liveAgents(run?.transcripts);
  const now = Date.now();
  const feed = [];
  const liveOut = {};
  for (const [label, rec] of Object.entries(live)) {
    const member = [...roster.agents, ...roster.leads].find((a) => a.name === label);
    const key = member?.id ?? label;
    liveOut[key] = {
      start: rec.start,
      last: rec.last,
      tools: rec.tools,
      out: rec.out,
      context: rec.context,
      current: rec.current,
      idle: rec.last ? Math.round((now - rec.last) / 1000) : null,
    };
    for (const ev of rec.events.slice(-25)) feed.push({ ...ev, agent: key });
  }
  feed.sort((a, b) => (b.t ?? 0) - (a.t ?? 0));
  return {
    now,
    roster,
    run,
    agents: runDir ? readDir(join(runDir, "agents")) : {},
    leads: runDir ? readDir(join(runDir, "leads")) : {},
    live: liveOut,
    feed: feed.slice(0, 160),
    approvals: runDir ? readJson(join(runDir, "approvals.json"), {}) : {},
    screens: screens(),
  };
}

const send = (res, code, body, type = "application/json") => {
  res.writeHead(code, { "content-type": type, "cache-control": "no-store" });
  res.end(typeof body === "string" || Buffer.isBuffer(body) ? body : JSON.stringify(body));
};

createServer((req, res) => {
  const url = new URL(req.url, "http://x");
  if (url.pathname === "/" || url.pathname === "/index.html") return send(res, 200, readFileSync(join(ROOT, "index.html")), TYPES[".html"]);
  if (url.pathname === "/api/state") return send(res, 200, state());
  if (url.pathname === "/api/approve" && req.method === "POST") {
    let body = "";
    req.on("data", (c) => (body += c));
    req.on("end", () => {
      const id = latestRun();
      if (!id) return send(res, 409, { error: "no run" });
      let msg = {};
      try {
        msg = JSON.parse(body);
      } catch {}
      const path = join(RUNS, id, "approvals.json");
      const cur = readJson(path, {});
      if (msg.approved) cur[msg.key] = true;
      else delete cur[msg.key];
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
}).listen(PORT, () => console.log(`Sighter Ops on http://localhost:${PORT}`));
