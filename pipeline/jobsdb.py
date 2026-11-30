#!/usr/bin/env python3
"""The ONE database shared by the pipeline (Python) and the Mac app (SwiftUI): state/jobs.db (SQLite, WAL).

Contract: ../mac-app/schema.sql (applied idempotently by migrate()). tracker.xlsx is only an EXPORT of `applications`.

CLI (run with the pipeline venv):
  jobsdb.py init                      create/upgrade the database
  jobsdb.py import-legacy [--dry]     one-time, idempotent: tracker.xlsx, results-*.jsonl, plans, gmail, discovery, emailed, quota
  jobsdb.py export-xlsx               regenerate ../tracker.xlsx from `applications` (old file backed up to ../_old/)
  jobsdb.py apply-standard-answers    questions flagged save_as_standard -> profile.json savedAnswers, flag cleared
  jobsdb.py summary                   counts per table

No import of `common` at module level (common imports this module lazily)."""
import argparse
import contextlib
import datetime as dt
import glob
import hashlib
import html
import json
import os
import re
import shutil
import signal
import sqlite3
import sys
from pathlib import Path
from urllib.parse import urlparse

PIPE = Path(__file__).resolve().parent
ROOT = PIPE.parent
STATE = PIPE / "state"
DB_PATH = Path(os.environ.get("JOBS_DB") or STATE / "jobs.db")
SCHEMA = ROOT / "mac-app" / "schema.sql"
TRACKER = ROOT / "tracker.xlsx"
OLD = ROOT / "_old"
PROFILE = ROOT / "profile.json"

# ------------------------------------------------------------------ basics
def now():
    return dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def jdump(v):
    return None if v is None else (v if isinstance(v, str) else json.dumps(v, ensure_ascii=False, default=str))


def jload(s, default=None):
    try:
        return json.loads(s) if s else default
    except Exception:
        return default


def connect(path=None):
    path = Path(path or DB_PATH)
    path.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(str(path), timeout=5, isolation_level=None)      # autocommit: every write is visible at once
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA journal_mode=WAL")
    conn.execute("PRAGMA busy_timeout=5000")
    conn.execute("PRAGMA foreign_keys=ON")
    return conn


_shared = {}


def get():
    """Process-wide shared connection (migrated once)."""
    if "c" not in _shared:
        c = connect()
        migrate(c)
        _shared["c"] = c
    return _shared["c"]


@contextlib.contextmanager
def tx(conn):
    conn.execute("BEGIN IMMEDIATE")
    try:
        yield conn
    except BaseException:
        conn.execute("ROLLBACK")
        raise
    else:
        conn.execute("COMMIT")


def migrate(conn):
    """Apply mac-app/schema.sql (all CREATE ... IF NOT EXISTS). Never lowers user_version."""
    script = SCHEMA.read_text()
    have = conn.execute("PRAGMA user_version").fetchone()[0]
    want = max([int(m) for m in re.findall(r"PRAGMA\s+user_version\s*=\s*(\d+)", script)] or [0])
    conn.executescript(script)
    conn.execute(f"PRAGMA user_version = {max(have, want)}")


# ------------------------------------------------------------------ kv / events / runs
def set_kv(conn, key, value):
    conn.execute("INSERT INTO kv(key,value,updated_at) VALUES(?,?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value, updated_at=excluded.updated_at",
                 (key, json.dumps(value, ensure_ascii=False, default=str), now()))


def get_kv(conn, key, default=None):
    r = conn.execute("SELECT value FROM kv WHERE key=?", (key,)).fetchone()
    return jload(r[0], default) if r else default


def add_event(conn, kind, title, detail=None, application_id=None, run_id=None, data=None, actor="pipeline", at=None):
    cur = conn.execute("INSERT INTO events(at,application_id,run_id,kind,title,detail,data,actor) VALUES(?,?,?,?,?,?,?,?)",
                       (at or now(), application_id, run_id, kind, title, detail, jdump(data), actor))
    return cur.lastrowid


def start_run(conn, mode, trigger="manual", sources="", limit_n=None, discover_min=0, only_url=None, log_path=None):
    base = "R" + dt.datetime.now().strftime("%Y%m%d-%H%M%S")
    rid, n = base, 1
    while conn.execute("SELECT 1 FROM runs WHERE id=?", (rid,)).fetchone():
        n += 1
        rid = f"{base}-{n}"
    conn.execute("INSERT INTO runs(id,started_at,mode,trigger,sources,limit_n,discover_min,only_url,status,pid,progress,log_path) "
                 "VALUES(?,?,?,?,?,?,?,?,?,?,?,?)",
                 (rid, now(), mode, trigger, sources, limit_n, int(discover_min or 0), only_url, "running", os.getpid(),
                  jdump({"step": "find", "label": "Starting", "done": 0, "total": 0, "current": ""}), log_path))
    return rid


def update_run(conn, run_id, **cols):
    if not cols:
        return
    conn.execute("UPDATE runs SET " + ",".join(f"{k}=?" for k in cols) + " WHERE id=?", [jdump(v) for v in cols.values()] + [run_id])


def update_progress(conn, run_id, step, label="", done=None, total=None, current=""):
    update_run(conn, run_id, progress={"step": step, "label": label, "done": done, "total": total, "current": current})


def finish_run(conn, run_id, status="succeeded", counts=None, error=None, report_path=None):
    cols = {"ended_at": now(), "status": status}
    if counts is not None:
        cols["counts"] = counts
    if error:
        cols["error"] = str(error)[:2000]
    if report_path:
        cols["report_path"] = str(report_path)
    update_run(conn, run_id, **cols)
    set_kv(conn, "last_run", {"id": run_id, "status": status, "ended_at": cols["ended_at"]})


# ------------------------------------------------------------------ vocab / classifiers
BOARDS = {"greenhouse": "Greenhouse", "lever": "Lever", "ashby": "Ashby", "smartrecruiters": "SmartRecruiters",
          "workable": "Workable", "indeed_only": "Indeed", "itjobs": "itjobs.pt", "email": "Email"}
HOSTS = [("greenhouse.io", "Greenhouse"), ("lever.co", "Lever"), ("ashbyhq.com", "Ashby"), ("smartrecruiters.com", "SmartRecruiters"),
         ("workable.com", "Workable"), ("indeed.", "Indeed"), ("itjobs.pt", "itjobs.pt"), ("teamtailor", "Teamtailor"),
         ("personio", "Personio"), ("recruitee", "Recruitee"), ("linkedin.com", "LinkedIn")]
CITIES = [("porto", "Porto"), ("braga", "Braga"), ("lisbon", "Lisbon"), ("lisboa", "Lisbon"), ("ermesinde", "Ermesinde"), ("maia", "Maia"),
          ("matosinhos", "Matosinhos"), ("guimar", "Guimarães"), ("gaia", "Vila Nova de Gaia"), ("barcelos", "Barcelos"),
          ("vila do conde", "Vila do Conde"), ("coimbra", "Coimbra"), ("aveiro", "Aveiro")]
ATS_NAMES = {"Greenhouse": "greenhouse", "Lever": "lever", "Ashby": "ashby", "SmartRecruiters": "smartrecruiters", "Workable": "workable"}

DB_TO_WORD = {"needs_you": "Needs you", "ready": "Ready to submit", "submitted": "Submitted", "skipped": "Skipped", "error": "Error",
              "interview": "Interview", "assessment": "Assessment", "rejected": "Rejected", "offer": "Offer", "withdrawn": "Withdrawn"}
WORD_TO_DB = {v.lower(): k for k, v in DB_TO_WORD.items()}
WORD_TO_DB.update({"online assessment": "assessment", "interviewing": "interview", "applied": "submitted", "sent": "submitted"})


def status_from_word(w):
    v = re.sub(r"[^a-z ]+", " ", str(w or "").lower()).strip()
    if v in WORD_TO_DB:
        return WORD_TO_DB[v]
    for k, d in WORD_TO_DB.items():                  # "needs you: login" -> needs_you
        if v.startswith(k):
            return d
    return "ready"


def board_from_url(url):
    h = urlparse(url or "").netloc.lower() if (url or "").startswith("http") else ""
    for frag, name in HOSTS:
        if frag in h:
            return name
    if (url or "").startswith("mailto:"):
        return "Email"
    return "Company site" if h else None


def city_of(loc):
    low = (loc or "").lower()
    for k, v in CITIES:
        if k in low:
            return v
    return None


def work_mode_of(loc, text=""):
    low = f"{loc or ''} {text or ''}".lower()
    if re.search(r"hybrid|híbrido|hibrido", low):
        return "hybrid"
    if re.search(r"remote|remoto|teletrabalho|work from home", low):
        return "remote"
    if re.search(r"on-?site|presencial", low):
        return "onsite"
    return None


def type_of(role, term="", notes="", source=""):
    t = f"{role} {term}".lower()
    if source == "spontaneous" or t.startswith("spontaneous") or "candidatura espont" in t:
        return "spontaneous"
    if "iefp" in f"{t} {notes}".lower():
        return "iefp_internship"
    if re.search(r"intern|estágio|estagio|trainee", t):
        return "internship"
    return "job"


def classify_todo(reason, ats="", has_form=True):
    """Queue reason (plain text) -> todo_kind."""
    r = (reason or "").lower()
    if "email to send" in r:
        return "email_approve"
    if ats == "indeed_only" or ("never automated" in r) or "indeed" in r and "apply" in r:
        return "apply_by_hand"
    if re.search(r"unanswered|required fields|were empty|answer the|question", r):
        return "question"
    if re.search(r"captcha|turnstile|hcaptcha|datadome|bot protection|human check|verify you are human|cloudflare|not a robot|human verification", r):
        return "human_check"
    if re.search(r"went through|no confirmation|check (it|whether)", r):
        return "check_went_through"
    if re.search(r"sign.?in|log.?in|account|register", r):
        return "sign_in"
    return "apply_by_hand"


def todo_reason_for(kind, reason, has_plan=True):
    r = (reason or "").strip()
    if kind == "human_check":
        r = r[:1].upper() + r[1:]
        if not has_plan:
            r += " (form not pre-filled)"
    return r


# ------------------------------------------------------------------ companies / applications
def ensure_company(conn, name, **cols):
    name = (name or "").strip()
    if not name:
        return None
    conn.execute("INSERT OR IGNORE INTO companies(name) VALUES(?)", (name,))
    sets = {k: v for k, v in cols.items() if v not in (None, "")}
    if sets:
        conn.execute("UPDATE companies SET " + ",".join(f"{k}=COALESCE({k},?)" for k in sets) + " WHERE name=?", list(sets.values()) + [name])
    return name


def next_app_id(conn):
    best = 0
    for (i,) in conn.execute("SELECT id FROM applications"):
        m = re.fullmatch(r"A(\d+)", i or "")
        if m:
            best = max(best, int(m.group(1)))
    return f"A{best + 1:04d}"


APP_COLS = ["created_at", "updated_at", "status_updated_at", "company", "role", "type", "term", "location", "city", "work_mode", "source", "board",
            "status", "todo_kind", "todo_reason", "snoozed_until", "next_step", "interview_at", "deadline", "posting_url", "apply_url", "folder",
            "resume_file", "letter_file", "gaps", "notes", "screen_decision", "screen_reason", "run_id", "description"]


def find_application(conn, app_id=None, posting_url=None, company=None, role=None):
    if app_id:
        r = conn.execute("SELECT * FROM applications WHERE id=?", (app_id,)).fetchone()
        if r:
            return r
    if posting_url:
        r = conn.execute("SELECT * FROM applications WHERE posting_url=?", (posting_url,)).fetchone()
        if r:
            return r
    if company and role and not posting_url:
        return conn.execute("SELECT * FROM applications WHERE lower(company)=lower(?) AND lower(role)=lower(?)", (company, role)).fetchone()
    return None


def upsert_application(conn, app_id=None, **f):
    """Insert or update by id / posting_url (/ company+role when no URL). Only given (non-None) fields change an existing row.
    Pass todo_kind=False / todo_reason=False to clear them. Returns the application id."""
    cur = find_application(conn, app_id, f.get("posting_url"), f.get("company"), f.get("role"))
    t = now()
    f = {k: v for k, v in f.items() if k in APP_COLS and v is not None}
    for k in ("todo_kind", "todo_reason"):
        if f.get(k) is False:
            f[k] = None
    if f.get("company"):
        ensure_company(conn, f["company"], city=f.get("city"))
    if cur is None:
        row = {"created_at": t, "status": "ready", "type": "job", **f}
        row["updated_at"] = t
        row["status_updated_at"] = row.get("status_updated_at") or t
        row.setdefault("company", "?")
        row.setdefault("role", "?")
        row["id"] = app_id or next_app_id(conn)
        cols = list(row)
        conn.execute(f"INSERT INTO applications({','.join(cols)}) VALUES({','.join('?' * len(cols))})", [row[c] for c in cols])
        return row["id"]
    f["updated_at"] = t
    if "status" in f and f["status"] != cur["status"]:
        f.setdefault("status_updated_at", t)
    f.pop("created_at", None)
    conn.execute("UPDATE applications SET " + ",".join(f"{k}=?" for k in f) + " WHERE id=?", list(f.values()) + [cur["id"]])
    return cur["id"]


def set_status(conn, app_id, status, actor="pipeline", title=None, detail=None, run_id=None, **extra):
    cur = conn.execute("SELECT status FROM applications WHERE id=?", (app_id,)).fetchone()
    if not cur or cur["status"] == status:
        return False
    upsert_application(conn, app_id, status=status, **extra)
    add_event(conn, "status_change", title or f"Status · {DB_TO_WORD.get(status, status)}", detail or f"{DB_TO_WORD.get(cur['status'])} -> {DB_TO_WORD.get(status)}",
              app_id, run_id, actor=actor)
    return True


def add_questions(conn, app_id, items):
    """items: [{label, kind, options, required}] - replaces the still-unanswered questions of this application."""
    conn.execute("DELETE FROM questions WHERE application_id=? AND answer IS NULL", (app_id,))
    seen = set()
    for q in items:
        lab = (q.get("label") or "").strip()
        if not lab or lab.lower() in seen:
            continue
        seen.add(lab.lower())
        kind = q.get("kind") if q.get("kind") in ("text", "textarea", "single", "multi", "yesno", "number", "date") else "text"
        opts = q.get("options") or None
        conn.execute("INSERT INTO questions(application_id,label,kind,options,required) VALUES(?,?,?,?,?)",
                     (app_id, lab[:400], kind, jdump(opts), 1 if q.get("required", True) else 0))


def save_plan(conn, app_id, url, plan):
    conn.execute("INSERT INTO prefill_plans(application_id,url,plan,updated_at) VALUES(?,?,?,?) "
                 "ON CONFLICT(application_id) DO UPDATE SET url=excluded.url, plan=excluded.plan, updated_at=excluded.updated_at",
                 (app_id, url, jdump(plan), now()))


def add_email(conn, to_addr, subject, body, status="sent", application_id=None, company=None, language=None, attachment=None,
              error=None, sent_at=None, gmail_id=None):
    cur = conn.execute("INSERT INTO emails(application_id,company,to_addr,subject,language,body,attachment,status,error,sent_at,gmail_id) "
                       "VALUES(?,?,?,?,?,?,?,?,?,?,?)",
                       (application_id, company, to_addr, subject, language, body, attachment, status, error,
                        sent_at or (now() if status == "sent" else None), gmail_id))
    return cur.lastrowid


def upsert_reply(conn, gmail_id, received_at, category, application_id=None, **f):
    conn.execute("INSERT INTO replies(gmail_id,thread_id,application_id,company,from_addr,subject,snippet,received_at,category,gmail_url) "
                 "VALUES(?,?,?,?,?,?,?,?,?,?) ON CONFLICT(gmail_id) DO UPDATE SET category=excluded.category, "
                 "application_id=COALESCE(replies.application_id, excluded.application_id)",
                 (gmail_id, f.get("thread_id"), application_id, f.get("company"), f.get("from_addr"), f.get("subject"), f.get("snippet"),
                  received_at, category, f.get("gmail_url")))


def upsert_discovery(conn, company, **f):
    cols = {k: v for k, v in f.items() if k in ("city", "website", "summary", "iefp", "route_type", "route_target", "postings", "source", "run_id") and v is not None}
    if "postings" in cols:
        cols["postings"] = jdump(cols["postings"])
    if conn.execute("SELECT 1 FROM discovery WHERE company=?", (company,)).fetchone():
        if cols:
            conn.execute("UPDATE discovery SET " + ",".join(f"{k}=?" for k in cols) + " WHERE company=?", list(cols.values()) + [company])
        return False
    cols.update({"company": company, "found_at": f.get("found_at") or now()})
    conn.execute(f"INSERT INTO discovery({','.join(cols)}) VALUES({','.join('?' * len(cols))})", list(cols.values()))
    return True


def find_app_by_company(conn, text):
    """Application whose company name appears in `text` (longest name wins; prefers recent, submitted ones)."""
    low = (text or "").lower()
    best = None
    for r in conn.execute("SELECT id, company, status FROM applications WHERE status IN ('submitted','interview','assessment','needs_you','ready') "
                          "ORDER BY status_updated_at DESC"):
        c = re.sub(r"\s*\(.*?\)", "", r["company"]).strip().lower()
        if len(c) >= 3 and c in low and (best is None or len(c) > best[0]):
            best = (len(c), r["id"])
    return best[1] if best else None


def company_applications(conn, company, days, only_submitted=True):
    """Applications for `company` created within `days` that really reached the company (submitted or later stages)."""
    cutoff = (dt.date.today() - dt.timedelta(days=days)).isoformat()
    st = ("submitted", "interview", "assessment", "rejected", "offer") if only_submitted else \
         ("submitted", "interview", "assessment", "rejected", "offer", "needs_you", "ready", "error", "withdrawn")
    q = ",".join("?" * len(st))
    return conn.execute(f"SELECT COUNT(*) FROM applications WHERE lower(company)=lower(?) AND substr(created_at,1,10)>=? AND status IN ({q})",
                        (company, cutoff, *st)).fetchone()[0]


# ------------------------------------------------------------------ recorder used by run_night
class Stopped(KeyboardInterrupt):
    """SIGTERM / SIGINT during a run."""


class Recorder:
    """Run bookkeeping. Every method swallows DB errors (the pipeline must never die because of bookkeeping)."""

    def __init__(self, mode, trigger, sources, limit_n, discover_min, only_url, log_path=None):
        self.mode = mode
        self.sources_detail = []
        self.counts = {"fetched": 0, "new": 0, "dropped": {}, "screened": 0, "accepted": 0, "submitted": 0, "queued": 0,
                       "skipped": 0, "errors": 0, "emailed": 0}
        self.run_id = None
        self.conn = None
        self.buf = {}
        try:
            self.conn = get()
            self.run_id = start_run(self.conn, mode, trigger, sources, limit_n, discover_min, only_url, log_path)
            set_kv(self.conn, "last_run", {"id": self.run_id, "status": "running", "started_at": now()})
        except Exception as e:
            print("jobsdb: could not start run:", e, file=sys.stderr)

    def _do(self, fn, *a, **k):
        if not self.conn:
            return None
        try:
            return fn(self.conn, *a, **k)
        except Exception as e:
            print("jobsdb:", fn.__name__, "failed:", e, file=sys.stderr)
            return None

    def progress(self, step, label="", done=None, total=None, current=""):
        self._do(update_progress, self.run_id, step, label, done, total, current)

    def bump(self, key, n=1):
        self.counts[key] = self.counts.get(key, 0) + n
        self._do(update_run, self.run_id, counts=self.counts)

    def set_counts(self, **kw):
        self.counts.update(kw)
        self._do(update_run, self.run_id, counts=self.counts)

    def set_sources(self, detail):
        self.sources_detail = list(detail)
        self._do(update_run, self.run_id, sources_detail=self.sources_detail)

    def event(self, kind, title, detail=None, app_id=None, data=None):
        return self._do(add_event, kind, title, detail, app_id, self.run_id, data)

    # events about a posting are buffered until its application row exists (live) or written run-level (dry)
    def job_event(self, job, kind, title, detail=None, data=None):
        key = job["url"]
        if self.mode == "dry":
            self.event(kind, f"{title} · {job['company']} · {job['title']}"[:200], detail, None, {"url": job["url"], **(data or {})})
        else:
            self.buf.setdefault(key, []).append((now(), kind, title, detail, data))

    def flush_job(self, job, app_id):
        for at, kind, title, detail, data in self.buf.pop(job["url"], []):
            self._do(add_event, kind, title, detail, app_id, self.run_id, data, "pipeline", at)

    def app(self, **f):
        f.setdefault("run_id", self.run_id)
        return self._do(upsert_application, **f)

    def finish(self, status="succeeded", error=None, report_path=None):
        self._do(finish_run, self.run_id, status, self.counts, error, report_path)
        self._do(update_run, self.run_id, sources_detail=self.sources_detail,
                 composio_calls=_composio_calls())


def _composio_calls():
    try:
        import composio_client
        return getattr(composio_client, "CALLS", 0)
    except Exception:
        return 0


def job_fields(j, status, **extra):
    """Pipeline job dict -> applications columns."""
    ats = j.get("ats", "")
    board = BOARDS.get(ats) or board_from_url(j.get("apply_url") or j["url"])
    if j.get("source") == "composio" and ats != "indeed_only" and not BOARDS.get(ats):
        board = board_from_url(j.get("apply_url") or j["url"]) or (j.get("board") or "").title() or board
    f = {"company": j["company"], "role": j["title"], "location": j.get("location"), "city": city_of(j.get("location")),
         "work_mode": work_mode_of(j.get("location")), "source": j.get("source") or "manual", "board": board, "status": status,
         "type": type_of(j["title"], source=j.get("source", "")), "posting_url": j["url"], "apply_url": j.get("apply_url") or j["url"],
         "description": (j.get("description") or "")[:20000] or None}
    if j.get("source") == "spontaneous":
        f["term"] = None
    f.update(extra)
    return f


def questions_from_plan(plan):
    """Result.plan -> question dicts for the unanswered required fields (kind/options from plan['qinfo'])."""
    info = plan.get("qinfo") or {}
    out = []
    for lab in plan.get("unanswered") or []:
        kind, opts = info.get(lab, ("text", None))
        out.append({"label": lab, "kind": kind, "options": opts})
    return out


# ------------------------------------------------------------------ export-xlsx
COLUMNS = [("id", "ID", 8), ("date_added", "Date added", 12), ("company", "Company", 22), ("role", "Role", 34), ("term", "Term", 13),
           ("location", "Location", 20), ("deadline", "Deadline", 12), ("status", "Status", 17), ("status_updated", "Status updated", 14),
           ("next_step", "Next step", 28), ("interview_date", "Interview date", 15), ("posting_url", "Posting", 12), ("folder", "Folder", 12),
           ("resume", "Resume file", 30), ("gaps", "Gaps", 30), ("notes", "Notes", 40)]
STATUS_WORDS = ["Ready to submit", "Submitted", "Online assessment", "Interviewing", "Offer", "Rejected", "Withdrawn", "Needs you", "Skipped",
                "Interview", "Assessment", "Error"]
COLORS = {"Ready to submit": "FFF4CC", "Submitted": "DCE9FB", "Online assessment": "E8DDF7", "Interviewing": "D5F0E1", "Offer": "B9E6C9",
          "Rejected": "EDEDED", "Withdrawn": "EDEDED", "Needs you": "FBE0CF", "Skipped": "F3F3F3", "Interview": "D5F0E1",
          "Assessment": "E8DDF7", "Error": "F8D0CC"}


def _backup(path, tag):
    OLD.mkdir(exist_ok=True)
    dest = OLD / f"{path.stem}-{dt.datetime.now().strftime('%Y%m%d-%H%M%S')}{tag}{path.suffix}"
    shutil.copy2(path, dest)
    return dest


def _sha(path):
    return hashlib.sha1(Path(path).read_bytes()).hexdigest()


def export_xlsx(conn, path=None):
    from openpyxl import Workbook
    from openpyxl.formatting.rule import FormulaRule
    from openpyxl.styles import Alignment, Font, PatternFill
    from openpyxl.worksheet.datavalidation import DataValidation
    path = Path(path or TRACKER)
    backup = None
    if path.exists():
        last = get_kv(conn, "xlsx.last_export_sha1")
        if last != _sha(path):                       # file differs from what we last wrote (never exported / hand-edited): keep a copy
            backup = _backup(path, "")
    wb = Workbook()
    ws = wb.active
    ws.title = "Applications"
    for i, (_, header, width) in enumerate(COLUMNS, start=1):
        c = ws.cell(row=1, column=i, value=header)
        c.font = Font(bold=True, color="FFFFFF")
        c.fill = PatternFill("solid", fgColor="17213A")
        c.alignment = Alignment(vertical="center")
        ws.column_dimensions[c.column_letter].width = width
    ws.freeze_panes = "C2"
    last_col = ws.cell(row=1, column=len(COLUMNS)).column_letter
    ws.auto_filter.ref = f"A1:{last_col}1"
    col = ws.cell(row=1, column=[c[0] for c in COLUMNS].index("status") + 1).column_letter
    dv = DataValidation(type="list", formula1='"' + ",".join(STATUS_WORDS) + '"', allow_blank=True)
    dv.error = "Pick a status from the list."
    ws.add_data_validation(dv)
    dv.add(f"{col}2:{col}2000")
    for word, color in COLORS.items():
        ws.conditional_formatting.add(f"A2:{last_col}2000", FormulaRule(formula=[f'${col}2="{word}"'], fill=PatternFill("solid", fgColor=color)))
    n = 0
    for r, a in enumerate(conn.execute("SELECT * FROM applications ORDER BY id"), start=2):
        n += 1
        step = a["next_step"] or (a["todo_reason"] if a["status"] in ("needs_you", "ready") else None) or None
        vals = {"id": a["id"], "date_added": (a["created_at"] or "")[:10], "company": a["company"], "role": a["role"], "term": a["term"],
                "location": a["location"], "deadline": a["deadline"], "status": DB_TO_WORD.get(a["status"], a["status"]),
                "status_updated": (a["status_updated_at"] or "")[:10], "next_step": step, "interview_date": a["interview_at"],
                "posting_url": a["posting_url"], "folder": a["folder"], "resume": a["resume_file"], "gaps": a["gaps"], "notes": a["notes"]}
        for i, (k, _, _) in enumerate(COLUMNS, start=1):
            v = vals[k]
            c = ws.cell(row=r, column=i, value=v if v not in ("", None) else None)
            c.alignment = Alignment(vertical="top", wrap_text=k in ("gaps", "notes", "next_step", "role"))
            if k == "posting_url" and v and str(v).startswith(("http", "mailto")):
                c.hyperlink = str(v)
                c.value = "Open posting"
                c.style = "Hyperlink"
            elif k == "posting_url" and v:
                c.value = None
            elif k == "folder" and v:
                c.hyperlink = str(v).replace("\\", "/")
                c.value = "Open folder"
                c.style = "Hyperlink"
    tmp = path.with_name(path.name + ".tmp")
    wb.save(tmp)
    os.replace(tmp, path)
    set_kv(conn, "xlsx.last_export_sha1", _sha(path))
    return n, backup


# ------------------------------------------------------------------ apply-standard-answers
def apply_standard_answers(conn, profile_path=None):
    profile_path = Path(profile_path or PROFILE)
    rows = conn.execute("SELECT id, label, answer FROM questions WHERE save_as_standard=1").fetchall()
    if not rows:
        return 0
    todo = [r for r in rows if (r["answer"] or "").strip()]
    if todo:
        prof = json.loads(profile_path.read_text())
        saved = prof.setdefault("savedAnswers", [])
        OLD.mkdir(exist_ok=True)
        shutil.copy2(profile_path, OLD / f"profile-{dt.datetime.now().strftime('%Y%m%d-%H%M%S')}.json")
        for r in todo:
            match = re.sub(r"\s+", " ", r["label"]).strip().lower().rstrip("*: ").strip()[:200]
            hit = next((s for s in saved if s["match"].lower() == match), None)
            if hit:
                hit["answer"] = r["answer"].strip()
            else:
                saved.append({"match": match, "answer": r["answer"].strip()})
        tmp = profile_path.with_name(profile_path.name + ".tmp")
        tmp.write_text(json.dumps(prof, indent=2, ensure_ascii=False) + "\n")
        os.replace(tmp, profile_path)
        for r in todo:
            add_event(conn, "answer_saved", "Saved as standard answer", r["label"][:120], r["id"] and conn.execute(
                "SELECT application_id FROM questions WHERE id=?", (r["id"],)).fetchone()[0], None, actor="pipeline")
    conn.execute("UPDATE questions SET save_as_standard=0 WHERE save_as_standard=1")      # flag cleared (answered or not)
    return len(todo)


# ------------------------------------------------------------------ import-legacy
def _clean(s):
    return html.unescape(str(s)).strip() if s not in (None, "") else None


def _read_tracker(path):
    import openpyxl
    wb = openpyxl.load_workbook(path)
    ws = wb["Applications"] if "Applications" in wb.sheetnames else wb.active
    hdr = [str(c.value or "").strip().lower() for c in ws[1]]
    out = []
    for row in ws.iter_rows(min_row=2):
        d = {}
        for h, c in zip(hdr, row):
            d[h] = c.value
            if c.hyperlink is not None and c.hyperlink.target:
                d[h + "#link"] = c.hyperlink.target
        if d.get("id") or d.get("company"):
            out.append(d)
    return out


def _date(v):
    if v is None or v == "":
        return None
    if hasattr(v, "date"):
        return v.date().isoformat()
    m = re.match(r"\d{4}-\d{2}-\d{2}", str(v))
    return m.group(0) if m else None


def _find_letter(folder):
    for pat in ("*Cover_Letter*.pdf", "*cover*letter*.pdf", "cover-letter.txt"):
        g = sorted(folder.glob(pat))
        if g:
            return g[0].name
    return None


def _import_applications(conn, rows, stats, dry):
    for d in rows:
        aid = _clean(d.get("id"))
        if not aid or conn.execute("SELECT 1 FROM applications WHERE id=?", (aid,)).fetchone():
            stats["applications_skipped_existing"] += 1
            continue
        company, role = _clean(d.get("company")), _clean(d.get("role"))
        if not company or not role:
            continue
        status = status_from_word(d.get("status"))
        created = _date(d.get("date added")) or dt.date.today().isoformat()
        upd = _date(d.get("status updated")) or created
        url = d.get("posting#link") or (str(d.get("posting")) if str(d.get("posting") or "").startswith("http") else None)
        dup_note = None
        if url and conn.execute("SELECT id FROM applications WHERE posting_url=?", (url,)).fetchone():
            dup_note = f"Same posting URL as {conn.execute('SELECT id FROM applications WHERE posting_url=?', (url,)).fetchone()[0]}: {url}"
            url = None
        folder = _clean(d.get("folder#link") or d.get("folder"))
        if folder and folder.lower() == "open folder":
            folder = None
        fp = ROOT / folder if folder else None
        has_folder = bool(fp and fp.is_dir())
        term, loc = _clean(d.get("term")), _clean(d.get("location"))
        notes = "\n".join(x for x in (_clean(d.get("notes")), dup_note) if x) or None
        typ = type_of(role, term or "", notes or "")
        step = _clean(d.get("next step"))
        board = board_from_url(url) or ("Email" if typ == "spontaneous" and has_folder and (fp / "email-draft.txt").exists() else None)
        source = "spontaneous" if typ == "spontaneous" else ("ats" if board in ATS_NAMES else "itjobs" if board == "itjobs.pt" else "manual")
        desc = None
        if has_folder and (fp / "job-posting.md").exists():
            desc = (fp / "job-posting.md").read_text(errors="replace")[:20000]
        todo_kind = todo_reason = None
        if status == "needs_you":
            todo_kind = classify_todo(" ".join(x for x in (step, notes) if x))
            todo_reason = step
        elif status == "ready" and typ == "spontaneous" and has_folder and (fp / "email-draft.txt").exists():
            todo_kind, todo_reason = "email_approve", "Email drafted; review and send"
        dl = _date(d.get("deadline"))
        resume = _clean(d.get("resume file"))
        row = dict(id=aid, created_at=created + "T00:00:00Z", updated_at=upd + "T00:00:00Z", status_updated_at=upd + "T00:00:00Z", company=company,
                   role=role, type=typ, term=term, location=loc, city=city_of(loc), work_mode=work_mode_of(loc), source=source, board=board,
                   status=status, todo_kind=todo_kind, todo_reason=todo_reason, next_step=step, interview_at=_clean(d.get("interview date")),
                   deadline=dl, posting_url=url, apply_url=None, folder=folder if has_folder or folder else None, resume_file=resume,
                   letter_file=_find_letter(fp) if has_folder else None, gaps=_clean(d.get("gaps")), notes=notes,
                   screen_decision="skip" if status == "skipped" else ("accept" if desc else None),
                   screen_reason=step if status == "skipped" else None, description=desc)
        if dry:
            stats["applications"] += 1
            continue
        ensure_company(conn, company, city=row["city"])
        cols = [k for k, v in row.items() if v is not None]
        conn.execute(f"INSERT INTO applications({','.join(cols)}) VALUES({','.join('?' * len(cols))})", [row[k] for k in cols])
        add_event(conn, "note", "Imported from tracker.xlsx", f"Status in tracker: {d.get('status')}", aid, None, actor="pipeline", at=created + "T00:00:00Z")
        stats["applications"] += 1


def _import_companies(conn, stats):
    try:
        import yaml
        def _y(n):
            f = PIPE / f"{n}.yaml"
            return yaml.safe_load((f if f.exists() else PIPE / f"{n}.example.yaml").read_text()) or {}
        cfg, rules = _y("companies"), _y("rules")
    except Exception:
        return
    lim = (rules.get("company_limit") or {})
    for c in cfg.get("companies", []):
        ensure_company(conn, c["name"], ats=c.get("ats"), board_slug=c.get("slug"))
    for name, in conn.execute("SELECT name FROM companies").fetchall():
        conn.execute("UPDATE companies SET limit_count=COALESCE(limit_count,?), limit_days=COALESCE(limit_days,?), "
                     "limit_source=COALESCE(limit_source,'default') WHERE name=?", (lim.get("count", 2), lim.get("days", 30), name))
    for name in re.split(r"[,;\n]", (json.loads(PROFILE.read_text()).get("skipCompanies") or "")):
        if name.strip():
            ensure_company(conn, name.strip())
            conn.execute("UPDATE companies SET skip=1 WHERE lower(name)=lower(?)", (name.strip(),))
    stats["companies"] = conn.execute("SELECT COUNT(*) FROM companies").fetchone()[0]


def _log_runs(date):
    """[(mode, start_ts, end_ts|None, limit, sources)] from logs/<date>.log markers."""
    p = PIPE / "logs" / f"{date}.log"
    if not p.exists():
        return []
    runs = []
    for line in p.read_text(errors="replace").splitlines():
        m = re.match(r"(\d{4}-\d{2}-\d{2}) (\d{2}:\d{2}:\d{2}),\d+ \w+ === run start: (LIVE|DRY RUN), limit=(\S+), sources=(.*)", line)
        if m:
            runs.append({"mode": "live" if m.group(3) == "LIVE" else "dry", "start": f"{m.group(1)}T{m.group(2)}", "end": None,
                         "limit": int(m.group(4).rstrip(",")) if m.group(4).rstrip(",").isdigit() else None, "sources": m.group(5).strip()})
            continue
        m = re.match(r"(\d{4}-\d{2}-\d{2}) (\d{2}:\d{2}:\d{2}),\d+ \w+ === run end", line)
        if m and runs and runs[-1]["end"] is None:
            runs[-1]["end"] = f"{m.group(1)}T{m.group(2)}"
    return runs


def _local_to_utc(s):
    try:
        return dt.datetime.fromisoformat(s).astimezone(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    except Exception:
        return s + "Z"


def _import_results(conn, stats, dry):
    for f in sorted(glob.glob(str(STATE / "results-*.jsonl"))):
        name = Path(f).name
        m = re.match(r"results-(\d{4}-\d{2}-\d{2})(-dryrun)?\.jsonl", name)
        if not m:
            continue
        date, mode = m.group(1), ("dry" if m.group(2) else "live")
        rows = [jload(l) for l in Path(f).read_text().splitlines() if l.strip()]
        rows = [r for r in rows if isinstance(r, dict)]
        groups, cur = [], None
        for r in rows:
            if r.get("kind") == "counts" or cur is None:
                cur = {"counts": r if r.get("kind") == "counts" else {}, "items": []}
                groups.append(cur)
                if r.get("kind") == "counts":
                    continue
            cur["items"].append(r)
        logs = [x for x in _log_runs(date) if x["mode"] == mode]
        if mode == "dry":
            groups, logs = groups[-1:], logs[-1:]            # a dry run overwrote the file: only the last run is in it
        aligned = len(logs) >= len(groups) and bool(groups)
        logs = logs[-len(groups):] if aligned else []
        for i, g in enumerate(groups):
            rid = f"R{date.replace('-', '')}-L{mode[0]}{i + 1:02d}"
            if conn.execute("SELECT 1 FROM runs WHERE id=?", (rid,)).fetchone():
                stats["runs_skipped_existing"] += 1
                continue
            lg = logs[i] if aligned else None
            started = _local_to_utc(lg["start"]) if lg else f"{date}T00:00:00Z"
            ended = _local_to_utc(lg["end"]) if lg and lg["end"] else None
            items = g["items"]
            c = g["counts"]
            counts = {"fetched": c.get("fetched", 0), "new": c.get("new", 0), "dropped": c.get("dropped", {}),
                      "screened": sum(1 for r in items if r["kind"] != "counts"), "accepted": sum(1 for r in items if r["kind"] in ("submitted", "queued", "filled")),
                      "submitted": sum(r["kind"] == "submitted" for r in items), "queued": sum(r["kind"] == "queued" for r in items),
                      "skipped": sum(r["kind"] == "skipped" for r in items), "errors": sum("error" in (r.get("reason") or "").lower() for r in items), "emailed": 0}
            stats["runs"] += 1
            if dry:
                stats["events"] += len(items)
                continue
            conn.execute("INSERT INTO runs(id,started_at,ended_at,mode,trigger,sources,limit_n,status,counts,log_path,report_path,error) VALUES(?,?,?,?,?,?,?,?,?,?,?,?)",
                         (rid, started, ended, mode, "manual", (lg or {}).get("sources") or "ats,itjobs", (lg or {}).get("limit"),
                          "succeeded" if (ended or not lg) else "stopped", jdump(counts), f"pipeline/logs/{date}.log",
                          f"pipeline/reports/{date}{'-dryrun' if mode == 'dry' else ''}.md", None if ended or not lg else "no end marker in the log (imported)"))
            for j, r in enumerate(items):
                if r["kind"] not in ("skipped", "queued", "submitted", "filled", "error"):
                    continue
                app = conn.execute("SELECT id FROM applications WHERE posting_url=?", (r.get("url"),)).fetchone() if r.get("url") else None
                if not app and r.get("company") and r.get("role") and mode == "live":
                    app = conn.execute("SELECT id FROM applications WHERE lower(company)=lower(?) AND lower(role)=lower(?)", (r["company"], r["role"])).fetchone()
                aid = app[0] if app else None
                kind = r["kind"] if r["kind"] != "error" else "error"
                title = {"skipped": "Skipped", "queued": "Queued for you", "submitted": "Submitted", "filled": "Filled (dry run)"}.get(kind, "Error")
                if aid is None:
                    title += f" · {r.get('company')} · {r.get('role')}"
                at = (_local_to_utc(lg["start"]) if lg else f"{date}T00:00:00Z")
                add_event(conn, kind, title[:200], (r.get("reason") or r.get("confirmation") or "")[:300], aid, rid,
                          {"url": r.get("url"), "folder": r.get("folder"), "imported": True}, at=at)
                stats["events"] += 1
            if mode == "live":
                for r in items:
                    if r["kind"] != "skipped" and r.get("url"):
                        conn.execute("UPDATE applications SET run_id=COALESCE(run_id,?) WHERE posting_url=?", (rid, r["url"]))


def _import_plans(conn, stats, dry):
    for f in sorted(glob.glob(str(PIPE / "prefill" / "plans" / "*.json"))):
        plans = jload(Path(f).read_text(), [])
        for p in plans:
            try:
                rel = str(Path(p.get("folder", "")).relative_to(ROOT))
            except ValueError:
                rel = p.get("folder", "")
            app = conn.execute("SELECT id FROM applications WHERE folder=?", (rel,)).fetchone()
            if not app:
                stats["plans_unmatched"] += 1
                continue
            if conn.execute("SELECT 1 FROM prefill_plans WHERE application_id=?", (app[0],)).fetchone():
                stats["plans_skipped_existing"] += 1
                continue
            plan = {k: p.get(k, []) for k in ("fields", "files", "checkboxes", "notes")}
            stats["plans"] += 1
            if not dry:
                save_plan(conn, app[0], p["url"], plan)
                conn.execute("UPDATE applications SET apply_url=COALESCE(apply_url,?) WHERE id=?", (p["url"], app[0]))


def _import_gmail(conn, stats, dry):
    for f in sorted(glob.glob(str(STATE / "gmail-*.json"))):
        d = jload(Path(f).read_text(), {})
        for m in d.get("messages", []):
            cat = {"rejection": "rejection"}.get(m.get("kind"), m.get("kind"))
            if cat not in ("interview", "assessment", "rejection", "received", "other"):
                cat = "other"
            if conn.execute("SELECT 1 FROM replies WHERE gmail_id=?", (m["id"],)).fetchone():
                continue
            stats["replies"] += 1
            if dry:
                continue
            aid = find_app_by_company(conn, f"{m.get('from', '')} {m.get('subject', '')}")
            upsert_reply(conn, m["id"], m.get("date") or d.get("date", "") + "T00:00:00Z", cat, aid, from_addr=m.get("from"),
                         subject=m.get("subject"), gmail_url=m.get("link"), company=(conn.execute("SELECT company FROM applications WHERE id=?", (aid,)).fetchone() or [None])[0])


def _import_discovery(conn, stats, dry):
    for f in sorted(glob.glob(str(PIPE / "discover" / "out" / "*.jsonl"))):
        date = Path(f).stem
        for line in Path(f).read_text().splitlines():
            r = jload(line)
            if not isinstance(r, dict) or not r.get("company"):
                continue
            sp = r.get("spontaneous") or {}
            rt = sp.get("type") if sp.get("type") in ("email", "form") else ("posting" if r.get("postings") else "none")
            stats["discovery"] += 1
            if not dry:
                upsert_discovery(conn, r["company"], website=r.get("website"), iefp=1 if "iefp" in (r.get("source") or "").lower() or r.get("internship") else 0,
                                 route_type=rt, route_target=sp.get("target") or (r["postings"][0]["url"] if r.get("postings") else None),
                                 postings=r.get("postings") or [], source=r.get("source"), found_at=f"{date}T00:00:00Z")


def _import_emailed(conn, stats, dry):
    p = STATE / "emailed.json"
    if not p.exists():
        return
    for addr, v in (jload(p.read_text(), {}) or {}).items():
        if conn.execute("SELECT 1 FROM emails WHERE lower(to_addr)=lower(?)", (addr,)).fetchone():
            continue
        stats["emails"] += 1
        if dry:
            continue
        subj = v.get("subject") or ""
        aid = None
        r = conn.execute("SELECT id FROM applications WHERE lower(company)=lower(?) AND type='spontaneous' ORDER BY id DESC", (v.get("company") or "",)).fetchone()
        if r:
            aid = r[0]
        add_email(conn, addr, subj, "(body not stored by the old pipeline)", "sent", aid, v.get("company"),
                  "pt" if "Candidatura" in subj else "en", None, None, f"{v.get('date', dt.date.today().isoformat())}T00:00:00Z")
        if v.get("company"):
            conn.execute("UPDATE discovery SET status='emailed' WHERE lower(company)=lower(?) AND status='new'", (v["company"],))


QUOTA_LIMITS = {"JOB_SEARCH_JOBS_SEARCH_API_SEARCH_JOBS": 100, "JOB_SEARCH_JOBS_API_INDEED_SEARCH_JOBS": 50}


def quota_snapshot():
    """state/composio_quota.json -> {tool: {remaining, limit, resets_at, date}}"""
    p = STATE / "composio_quota.json"
    q = jload(p.read_text(), {}) if p.exists() else {}
    today = dt.date.today()
    nxt = (today.replace(day=1) + dt.timedelta(days=32)).replace(day=1).isoformat()
    out = {}
    for tool, v in q.items():
        v = dict(v)
        v["limit"] = v.get("limit") or QUOTA_LIMITS.get(tool)
        v["resets_at"] = nxt
        out[tool] = v
    return out


def import_legacy(conn, dry=False):
    stats = dict.fromkeys(["applications", "applications_skipped_existing", "companies", "runs", "runs_skipped_existing", "events", "plans",
                           "plans_skipped_existing", "plans_unmatched", "replies", "discovery", "emails"], 0)
    backup = None
    if TRACKER.exists() and not dry:
        backup = _backup(TRACKER, "-pre-import")
    rows = _read_tracker(TRACKER) if TRACKER.exists() else []
    ctx = tx(conn) if not dry else contextlib.nullcontext()
    with ctx:
        _import_applications(conn, rows, stats, dry)
        if not dry:
            _import_companies(conn, stats)
        _import_results(conn, stats, dry)
        _import_plans(conn, stats, dry)
        _import_gmail(conn, stats, dry)
        _import_discovery(conn, stats, dry)
        _import_emailed(conn, stats, dry)
        if not dry and (STATE / "composio_quota.json").exists():
            set_kv(conn, "composio.quota", quota_snapshot())
    stats["tracker_backup"] = str(backup) if backup else None
    return stats


# ------------------------------------------------------------------ CLI
def summary(conn):
    out = {}
    for t in ("runs", "companies", "applications", "events", "questions", "prefill_plans", "emails", "replies", "discovery", "kv"):
        out[t] = conn.execute(f"SELECT COUNT(*) FROM {t}").fetchone()[0]
    out["applications_by_status"] = {r[0]: r[1] for r in conn.execute("SELECT status, COUNT(*) FROM applications GROUP BY status")}
    return out


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("cmd", choices=["init", "import-legacy", "export-xlsx", "apply-standard-answers", "summary"])
    ap.add_argument("--dry", action="store_true", help="import-legacy: count only, write nothing")
    ap.add_argument("--db", help="override database path")
    a = ap.parse_args(argv)
    conn = connect(a.db)
    migrate(conn)
    if a.cmd == "init":
        print(f"ok: {a.db or DB_PATH} (user_version={conn.execute('PRAGMA user_version').fetchone()[0]})")
    elif a.cmd == "import-legacy":
        print(json.dumps(import_legacy(conn, a.dry), indent=1))
    elif a.cmd == "export-xlsx":
        n, b = export_xlsx(conn)
        print(f"exported {n} applications to {TRACKER}" + (f"; previous file backed up to {b}" if b else ""))
    elif a.cmd == "apply-standard-answers":
        print(f"copied {apply_standard_answers(conn)} answer(s) into profile.json savedAnswers")
    elif a.cmd == "summary":
        print(json.dumps(summary(conn), indent=1))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
