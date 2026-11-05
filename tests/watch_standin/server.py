#!/usr/bin/env python3
"""A stand-in Blinder server for the Apple Watch end-to-end test (ios-app/scripts/watch-e2e.sh).

Implements just enough of docs/API.md for the iPhone app: sign-in, /api/account, /api/config
(lite mode: HTTP frames, phone voice), /api/ask (NDJSON with a fixed answer), /api/stt,
/api/alerts, /api/frames, /api/vocabulary, client timing. Python standard library only.

It also gives the watch UI test (which runs on the watch simulator and cannot drive the phone)
a few control routes under /_test/ that act on the paired iPhone simulator with `xcrun simctl`:

  POST /_test/phone/launch   {"args": [...]}   relaunch the phone app with these arguments
  POST /_test/phone/door                       fire the phone's DEBUG door-alert hook
  GET  /_test/log                              what the phone asked (questions, STT, alerts)
  POST /_test/log/clear

Usage: server.py --port 8765 --phone <UDID> [--bundle edu.blinder.app]
"""

import argparse
import json
import subprocess
import sys
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ANSWER = "The sign says Pharmacie, open 8 to 20."
STT_TEXT = "What does the sign say?"
TOKEN = "blt_standin_watch_e2e"
DOOR_NOTIFICATION = "edu.blinder.uitest.doorAlert"

ACCOUNT = {
    "id": "00000000-0000-4000-8000-00000000e2e0",
    "email": "watch-e2e@blinder.test",
    "name": "Watch E2E",
    "sign_in": ["password"],
    "plan": "free",
    "created_at": "2026-11-05T00:00:00.000Z",
}

CONFIG = {
    "mode": "lite",
    "stream": "http",
    "livekit_url": None,
    "room": "blinder",
    "languages": ["en", "fr", "ar"],
    "retention_seconds": 600,
    "max_kept_fps": 1.0,
    "tts": "device",
    "door_alerts": True,
    "confidence_threshold": 0.45,
}

LOG_LOCK = threading.Lock()
LOG = {"questions": [], "stt": 0, "stt_bytes": [], "alerts": 0, "frames": 0, "signins": 0, "requests": []}


def record(key, value=None):
    with LOG_LOCK:
        if value is None:
            LOG[key] += 1
        else:
            LOG[key].append(value)


def audio_part_size(body):
    """Bytes in the multipart `audio` file part (0 when there is none)."""
    marker = body.find(b'name="audio"')
    if marker < 0:
        return 0
    start = body.find(b"\r\n\r\n", marker)
    end = body.find(b"\r\n--", start)
    return max(0, end - start - 4) if start >= 0 and end >= 0 else 0


def simctl(*args):
    result = subprocess.run(["xcrun", "simctl", *args], capture_output=True, text=True, timeout=60)
    return result.returncode, (result.stdout + result.stderr).strip()


class Handler(BaseHTTPRequestHandler):
    server_version = "BlinderStandIn/1"
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        sys.stderr.write("[standin] %s %s\n" % (self.command, self.path))

    # -- helpers ---------------------------------------------------------------------------

    def body(self):
        length = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(length) if length else b""

    def json_body(self):
        raw = self.body()
        try:
            return json.loads(raw or b"{}")
        except ValueError:
            return {}

    def send_json(self, status, payload):
        data = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def no_content(self):
        self.send_response(204)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def authorized(self):
        if self.headers.get("Authorization") == f"Bearer {TOKEN}":
            return True
        self.send_json(401, {"detail": "invalid token"})
        return False

    # -- routes ----------------------------------------------------------------------------

    def do_GET(self):
        with LOG_LOCK:
            LOG["requests"].append(f"GET {self.path}")
        path = self.path.split("?")[0]
        if path == "/health":
            self.send_json(200, {"ok": True})
        elif path == "/_test/log":
            with LOG_LOCK:
                self.send_json(200, LOG)
        elif path == "/api/config":
            if self.authorized():
                self.send_json(200, CONFIG)
        elif path == "/api/account":
            if self.authorized():
                self.send_json(200, ACCOUNT)
        elif path == "/api/vocabulary":
            if self.authorized():
                self.send_json(200, {"focus": [], "updated_at": None})
        else:
            self.send_json(404, {"detail": "not in the stand-in"})

    def do_DELETE(self):
        self.body()
        self.send_json(404, {"detail": "not in the stand-in"})

    def do_POST(self):
        with LOG_LOCK:
            LOG["requests"].append(f"POST {self.path}")
        path = self.path.split("?")[0]

        if path in ("/api/account/signin", "/api/account/signup"):
            body = self.json_body()
            if not body.get("email") or len(body.get("password") or "") < 8:
                self.send_json(401, {"detail": "wrong email or password"})
                return
            record("signins")
            account = dict(ACCOUNT, email=body["email"])
            self.send_json(201 if path.endswith("signup") else 200, {"token": TOKEN, "account": account})
        elif path == "/api/account/signout":
            self.body()
            self.no_content()
        elif path == "/api/ask":
            body = self.json_body()
            if not self.authorized():
                return
            record("questions", body.get("question", ""))
            self.stream_answer(body)
        elif path == "/api/stt":
            audio = self.body()
            if self.authorized():
                record("stt")
                record("stt_bytes", audio_part_size(audio))
                self.send_json(200, {"text": STT_TEXT, "language": "en"})
        elif path == "/api/alerts":
            self.body()
            if self.authorized():
                record("alerts")
                self.send_json(202, {"id": str(uuid.uuid4())})
        elif path == "/api/frames":
            self.body()
            if self.authorized():
                record("frames")
                self.send_json(200, {"accepted": True, "kept": False, "frame_id": None})
        elif path.startswith("/api/questions/") and path.endswith("/client-timing"):
            self.body()
            self.no_content()
        elif path == "/api/livekit/token":
            self.body()
            self.send_json(503, {"detail": "no LiveKit in the stand-in"})
        elif path == "/_test/phone/launch":
            self.control_launch(self.json_body())
        elif path == "/_test/phone/door":
            self.body()
            code, out = simctl("spawn", self.server.phone, "notifyutil", "-p", DOOR_NOTIFICATION)
            self.send_json(200 if code == 0 else 500, {"code": code, "output": out})
        elif path == "/_test/log/clear":
            self.body()
            with LOG_LOCK:
                LOG.update({"questions": [], "stt": 0, "stt_bytes": [], "alerts": 0, "frames": 0, "signins": 0, "requests": []})
            self.send_json(200, {"ok": True})
        else:
            self.body()
            self.send_json(404, {"detail": "not in the stand-in"})

    def stream_answer(self, body):
        """NDJSON, one line at a time, like the real server (meta, text, done)."""
        lines = [
            {"type": "meta", "question_id": str(uuid.uuid4()), "language": body.get("language") or "en",
             "intent": "read", "confidence": 0.9, "said_not_sure": False, "frame_ids": [],
             "model": "stand-in", "tts": False},
            {"type": "text", "text": ANSWER},
            {"type": "done", "answer": ANSWER, "latency_ms": {"total": 5}, "safety_hits": 0},
        ]
        self.send_response(200)
        self.send_header("Content-Type", "application/x-ndjson")
        self.send_header("Transfer-Encoding", "chunked")
        self.end_headers()
        for line in lines:
            chunk = (json.dumps(line) + "\n").encode()
            self.wfile.write(b"%x\r\n%s\r\n" % (len(chunk), chunk))
            self.wfile.flush()
            time.sleep(0.05)
        self.wfile.write(b"0\r\n\r\n")
        self.wfile.flush()

    def control_launch(self, body):
        args = [str(a) for a in body.get("args", [])]
        phone, bundle = self.server.phone, self.server.bundle
        # One step: with terminate-then-launch, the watch's messages can wake the app in the
        # background in between, and `launch` then only brings that process (without our
        # arguments) to the front.
        code, out = simctl("launch", "--terminate-running-process", phone, bundle, *args)
        self.send_json(200 if code == 0 else 500, {"code": code, "output": out})


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--phone", required=True, help="UDID of the iPhone simulator")
    parser.add_argument("--bundle", default="edu.blinder.app")
    options = parser.parse_args()
    server = ThreadingHTTPServer(("127.0.0.1", options.port), Handler)
    server.phone = options.phone
    server.bundle = options.bundle
    print(f"stand-in Blinder server on http://127.0.0.1:{options.port}", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
