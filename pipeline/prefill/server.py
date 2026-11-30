#!/usr/bin/env python3
"""Tiny local server for the Chrome extension: today's fill plans + the PDFs they attach. 127.0.0.1 only.
  GET /plans          -> JSON list of plans (live + dry-run for today)
  GET /file?i=N&j=M   -> bytes of file M of plan N (only files listed in a plan)
  GET /               -> HTML index with links to each plan URL
Run:  .venv/bin/python prefill/server.py   (the morning report starts it for you)"""
import json
import mimetypes
import socket
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from html import escape
from prefill import plans as P
import jobsdb

HOST, PORT = "127.0.0.1", 8765


def db_plans(touch=False):
    """Plans from the shared DB (prefill_plans joined to applications); None if the DB is unavailable."""
    try:
        conn = jobsdb.connect()
        rows = conn.execute("SELECT p.application_id, p.url, p.plan, a.company, a.role, a.todo_reason, a.folder FROM prefill_plans p "
                            "JOIN applications a ON a.id = p.application_id ORDER BY p.application_id").fetchall()
        out = []
        prof = profile_entries()
        for r in rows:
            pl = jobsdb.jload(r["plan"], {})
            out.append({"url": r["url"], "job": f"{r['company']} - {r['role']}", "reason": r["todo_reason"] or "", "application_id": r["application_id"],
                        "folder": str(jobsdb.ROOT / r["folder"]) if r["folder"] else "", "fields": pl.get("fields", []), "files": pl.get("files", []),
                        "checkboxes": pl.get("checkboxes", []), "notes": pl.get("notes", []), "profile": prof})
        try:
            from prefill.generic import generic_plans
            for g in generic_plans(conn):
                g["profile"] = prof
                out.append(g)
        except Exception:
            pass
        if touch and out:
            conn.execute("UPDATE prefill_plans SET last_served_at=?", (jobsdb.now(),))
        conn.close()
        return out
    except Exception:
        return None


def profile_entries():
    """Work and education from profile.json, for the extension's Experience/Education sections."""
    try:
        p = json.loads((jobsdb.ROOT / "profile.json").read_text())
        return {"work": p.get("work", []), "education": p.get("education", [])}
    except Exception:
        return {}


def ping():
    try:
        conn = jobsdb.connect()
        jobsdb.set_kv(conn, "extension", {"last_ping_at": jobsdb.now()})
        conn.close()
    except Exception:
        pass


def all_plans(touch=False):
    got = db_plans(touch)
    if got:
        return got
    return P.load(False) + P.load(True)      # fallback: legacy json files


class H(BaseHTTPRequestHandler):
    def _send(self, code, body, ctype="application/json"):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        # step log from the extension (content.js -> background.js); one JSON line per step
        if urlparse(self.path).path != "/log":
            return self._send(404, b"{}")
        try:
            n = min(int(self.headers.get("Content-Length") or 0), 200_000)
            entry = json.loads(self.rfile.read(n) or b"{}")
            with open(jobsdb.ROOT / "pipeline" / "state" / "extension.log", "a") as f:
                f.write(json.dumps(entry, ensure_ascii=False) + "\n")
        except Exception:
            return self._send(400, b"{}")
        self._send(200, b"{}")

    def do_GET(self):
        u = urlparse(self.path)
        plans = all_plans(touch=u.path == "/plans")
        if u.path in ("/plans", "/file"):
            ping()                                   # the Chrome extension is calling us
        if u.path == "/plans":
            return self._send(200, json.dumps(plans).encode())
        if u.path == "/file":
            q = parse_qs(u.query)
            try:
                path = Path(plans[int(q["i"][0])]["files"][int(q["j"][0])]["path"])
                return self._send(200, path.read_bytes(), mimetypes.guess_type(path.name)[0] or "application/octet-stream")
            except Exception:
                return self._send(404, b"{}")
        rows = "".join(f'<li><a href="{escape(p["url"])}">{escape(p["job"])}</a> - {escape(p["reason"])}</li>' for p in plans)
        self._send(200, f"<h2>Prefill plans</h2><ol>{rows}</ol>".encode(), "text/html; charset=utf-8")

    def log_message(self, *a):
        pass


def running():
    with socket.socket() as s:
        s.settimeout(0.5)
        return s.connect_ex((HOST, PORT)) == 0


if __name__ == "__main__":
    if running():
        print("already running")
    else:
        try:
            import os
            c = jobsdb.connect()
            jobsdb.migrate(c)
            jobsdb.set_kv(c, "prefill_server", {"running": True, "port": PORT, "pid": os.getpid()})
            c.close()
        except Exception:
            pass
        ThreadingHTTPServer((HOST, PORT), H).serve_forever()
