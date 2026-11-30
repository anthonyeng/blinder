#!/usr/bin/env python3
"""Update the dashboard's "Agent work" tab (dashboard/public/agent-work.json).

  agent_status.py agent <id> --name N --status running|done|blocked|waiting|stopped
                  --summary S [--steps "done:A|active:B|todo:C"] [--result R] [--feed "text"]
  agent_status.py feed "text" [--agent id]
  agent_status.py focus "title" "text"
"""
import argparse, json, pathlib
from datetime import datetime, timezone

PATH = pathlib.Path(__file__).resolve().parent.parent / "dashboard/public/agent-work.json"

def now() -> str:
    return datetime.now(timezone.utc).isoformat()

def load() -> dict:
    if PATH.exists():
        return json.loads(PATH.read_text())
    return {"updatedAt": now(), "agents": [], "feed": []}

def save(data: dict) -> None:
    data["updatedAt"] = now()
    tmp = PATH.with_suffix(".tmp")
    tmp.write_text(json.dumps(data, indent=2, ensure_ascii=False))
    tmp.replace(PATH)

def main() -> None:
    p = argparse.ArgumentParser()
    sub = p.add_subparsers(dest="cmd", required=True)
    a = sub.add_parser("agent"); a.add_argument("id"); a.add_argument("--name"); a.add_argument("--status")
    a.add_argument("--summary"); a.add_argument("--steps"); a.add_argument("--result"); a.add_argument("--feed")
    f = sub.add_parser("feed"); f.add_argument("text"); f.add_argument("--agent")
    c = sub.add_parser("focus"); c.add_argument("title"); c.add_argument("text")
    args = p.parse_args()
    data = load()
    if args.cmd == "agent":
        agent = next((x for x in data["agents"] if x["id"] == args.id), None)
        if agent is None:
            agent = {"id": args.id, "name": args.name or args.id, "status": "waiting", "summary": ""}
            data["agents"].append(agent)
        for key in ("name", "status", "summary", "result"):
            if getattr(args, key) is not None:
                agent[key] = getattr(args, key)
        if args.steps is not None:
            agent["steps"] = [{"state": s.split(":", 1)[0], "label": s.split(":", 1)[1]} for s in args.steps.split("|") if s]
        agent["updatedAt"] = now()
        if args.feed:
            data["feed"].insert(0, {"at": now(), "text": args.feed, "agent": args.id})
    elif args.cmd == "feed":
        data["feed"].insert(0, {"at": now(), "text": args.text, "agent": args.agent})
    else:
        data["focus"] = {"title": args.title, "text": args.text}
    data["feed"] = data["feed"][:200]
    save(data)

main()
