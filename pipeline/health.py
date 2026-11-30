#!/usr/bin/env python3
"""Fast health snapshot (no LLM, no Composio calls) written to the kv table for the Mac app and the morning report.
  .venv/bin/python health.py          # refresh kv and print it
Keys: ollama {running, models}, composio.quota, prefill_server {running, port}, schedule {enabled, time}, last_run, gmail {account}."""
import json
import os
import plistlib
import socket
import subprocess
from pathlib import Path

import jobsdb

PIPE = Path(__file__).resolve().parent
LABEL = "com.marco.jobpipeline"


def ollama():
    try:
        import requests
        host = os.environ.get("OLLAMA_HOST", "http://127.0.0.1:11434").rstrip("/")
        r = requests.get(host + "/api/tags", timeout=1.5)
        return {"running": r.ok, "models": [m["name"] for m in r.json().get("models", [])]}
    except Exception:
        return {"running": False, "models": []}


def prefill_server(port=8765):
    with socket.socket() as s:
        s.settimeout(0.4)
        return {"running": s.connect_ex(("127.0.0.1", port)) == 0, "port": port}


def schedule():
    plist = Path.home() / "Library/LaunchAgents" / f"{LABEL}.plist"
    src = plist if plist.exists() else PIPE / f"{LABEL}.plist"
    t = None
    try:
        d = plistlib.loads(src.read_bytes()).get("StartCalendarInterval") or {}
        t = f"{int(d.get('Hour', 1)):02d}:{int(d.get('Minute', 0)):02d}"
    except Exception:
        pass
    try:
        r = subprocess.run(["launchctl", "print", f"gui/{os.getuid()}/{LABEL}"], capture_output=True, timeout=3)
        enabled = r.returncode == 0
    except Exception:
        enabled = False
    return {"enabled": enabled, "time": t}


def gmail():
    addr = ""
    try:
        import common
        acct = common.load_rules().get("email", {}).get("sender_account", "personal")
        addr = common.load_profile().get("email", "")
    except Exception:
        acct = "personal"
    return {"account": acct, "address": addr, "connected": bool(os.environ.get("COMPOSIO_API_KEY", "").strip())}


def collect(conn):
    try:
        from dotenv import load_dotenv
        load_dotenv(PIPE / ".env")
    except Exception:
        pass
    out = {"ollama": ollama(), "prefill_server": prefill_server(), "schedule": schedule(), "gmail": gmail()}
    q = jobsdb.quota_snapshot()
    if q:
        out["composio.quota"] = q
    r = conn.execute("SELECT id, status, ended_at FROM runs ORDER BY started_at DESC LIMIT 1").fetchone()
    if r:
        out["last_run"] = {"id": r["id"], "status": r["status"], "ended_at": r["ended_at"]}
    return out


def write(conn=None):
    conn = conn or jobsdb.get()
    h = collect(conn)
    old = jobsdb.get_kv(conn, "prefill_server", {}) or {}
    for k, v in h.items():
        if k == "prefill_server":
            v = {**old, **v}
        jobsdb.set_kv(conn, k, v)
    return h


if __name__ == "__main__":
    print(json.dumps(write(), indent=1))
