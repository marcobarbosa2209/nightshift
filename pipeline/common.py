"""Shared helpers: paths, config, logging, tracker access, dedupe state. Never logs secrets."""
import datetime as dt
import json
import logging
import os
import re
import subprocess
import sys
from pathlib import Path

import yaml
from dotenv import load_dotenv

PIPE = Path(__file__).resolve().parent
ROOT = PIPE.parent                                  # job-search folder
load_dotenv(PIPE / ".env")

PROFILE_PATH = ROOT / "profile.json"
MASTER_TEX = ROOT / "resume" / "main.tex"
TRACKER = ROOT / "tracker.xlsx"
JOBS_TXT = ROOT / "jobs.txt"
INVENTORY = ROOT / "skills-inventory.md"
APPS_DIR = ROOT / "Applications"
SKILL = Path.home() / ".claude/skills/internship-application"
SCRIPTS = SKILL / "scripts"
STATE = PIPE / "state"
SEEN_PATH = STATE / "seen.json"

OLLAMA_HOST = os.environ.get("OLLAMA_HOST", "http://127.0.0.1:11434").rstrip("/")
SCREEN_MODEL = os.environ.get("SCREEN_MODEL", "qwen2.5:7b")
WRITE_MODEL = os.environ.get("WRITE_MODEL", "gpt-oss:20b")
TODAY = dt.date.today().isoformat()

log = logging.getLogger("pipeline")

SOURCE_DETAIL = []          # filled by the sources during a run; run_night copies it into runs.sources_detail


def add_source_detail(source, board, found, after_prefilter, **extra):
    SOURCE_DETAIL.append({"source": source, "board": board, "found": found, "after_prefilter": after_prefilter, **extra})
    hook = globals().get("_source_hook")
    if hook:
        try:
            hook(SOURCE_DETAIL)
        except Exception:
            pass


def setup_logging(verbose=False):
    (PIPE / "logs").mkdir(exist_ok=True)
    fmt = logging.Formatter("%(asctime)s %(levelname)s %(message)s")
    root = logging.getLogger()
    root.setLevel(logging.DEBUG if verbose else logging.INFO)
    for h in (logging.FileHandler(PIPE / "logs" / f"{TODAY}.log"), logging.StreamHandler(sys.stdout)):
        h.setFormatter(fmt)
        root.addHandler(h)
    logging.getLogger("urllib3").setLevel(logging.WARNING)


def load_profile():
    return json.loads(PROFILE_PATH.read_text())


def _load_yaml(name):
    """Load <name>.yaml; fall back to the shipped <name>.example.yaml when your own copy does not exist yet."""
    p = PIPE / f"{name}.yaml"
    if not p.exists():
        p = PIPE / f"{name}.example.yaml"
    return yaml.safe_load(p.read_text())


def load_rules():
    return _load_yaml("rules")


def load_companies():
    return _load_yaml("companies")


def safe_name(s, n=60):
    s = re.sub(r'[\\/:*?"<>|\n\r\t]+', " ", s or "").strip(" .")
    return re.sub(r"\s+", " ", s)[:n].strip()


def job_folder(job, base=None):
    base = Path(base or APPS_DIR)
    p = base / f"{TODAY} {safe_name(job['company'], 40)} - {safe_name(job['title'], 60)}"
    p.mkdir(parents=True, exist_ok=True)
    return p


def norm(s):
    return re.sub(r"[^a-z0-9]+", " ", (s or "").lower()).strip()


def norm_url(u):
    u = (u or "").split("#")[0].split("?")[0].rstrip("/").lower()
    return re.sub(r"^https?://(www\.)?", "", u)


# ---------------- dedupe ----------------
class Seen:
    """URLs / company+title keys from tracker.xlsx, jobs.txt and state/seen.json."""

    def __init__(self):
        self.keys = set()
        self.data = {}
        if SEEN_PATH.exists():
            try:
                self.data = json.loads(SEEN_PATH.read_text())
            except Exception:
                self.data = {}
        self.keys.update(self.data)
        self._load_tracker()
        self._load_jobs_txt()

    def _load_tracker(self):
        """Dedupe keys from the shared database (applications). Falls back to tracker.xlsx if the DB cannot be read."""
        try:
            import jobsdb
            conn = jobsdb.get()
            for url, company, role in conn.execute("SELECT posting_url, company, role FROM applications"):
                if url:
                    self.keys.add(norm_url(url))
                self.keys.add(self.ckey(company or "", role or ""))
            return
        except Exception as e:
            log.warning("could not read jobs.db for dedupe (%s); trying tracker.xlsx", e)
        try:
            import openpyxl
            wb = openpyxl.load_workbook(TRACKER, read_only=True, data_only=True)
            ws = wb.active
            rows = list(ws.iter_rows(values_only=True))
            hdr = [str(h or "").lower() for h in rows[0]]
            col = lambda *names: next((i for i, h in enumerate(hdr) if h in names), None)
            ci, ri, ui = col("company"), col("role"), col("posting")
            for r in rows[1:]:
                if ui is not None and r[ui]:
                    self.keys.add(norm_url(str(r[ui])))
                if ci is not None and ri is not None and r[ci]:
                    self.keys.add(self.ckey(str(r[ci]), str(r[ri] or "")))
        except Exception as e:
            log.warning("could not read tracker for dedupe: %s", e)

    def _load_jobs_txt(self):
        try:
            for line in JOBS_TXT.read_text().splitlines():
                m = re.match(r"\s*(https?://\S+)", line)
                if m:
                    self.keys.add(norm_url(m.group(1)))
        except Exception:
            pass

    @staticmethod
    def ckey(company, title):
        return "ct:" + norm(company) + "|" + norm(title)

    def has(self, job):
        return norm_url(job["url"]) in self.keys or self.ckey(job["company"], job["title"]) in self.keys

    def add(self, job, outcome):
        for k in (norm_url(job["url"]), self.ckey(job["company"], job["title"])):
            self.keys.add(k)
            self.data[k] = {"date": TODAY, "outcome": outcome}

    def save(self):
        STATE.mkdir(exist_ok=True)
        SEEN_PATH.write_text(json.dumps(self.data, indent=1, ensure_ascii=False))


def company_applications(company, days, only_submitted=True):
    """Applications for this company created within the last `days` days that really reached it (submitted or a later stage).
    Queued / needs-you / skipped rows never reached the company and do not count against its limits."""
    try:
        import jobsdb
        return jobsdb.company_applications(jobsdb.get(), company, days, only_submitted)
    except Exception as e:
        log.warning("could not count prior applications for %s: %s", company, e)
        return 0


def company_limit_default():
    r = load_rules().get("company_limit", {}) or {}
    return int(r.get("count", 2)), int(r.get("days", 30))


_NUMW = {"one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "a": 1, "an": 1, "1": 1}
LIMIT_RX = re.compile(r"(\b(?:one|two|three|four|five|\d+)\b)\s+(?:job\s+)?applications?\s+(?:within|in|per|over|during|every|across)\s+"
                      r"(?:a\s+|any\s+|the\s+(?:last|past)\s+|each\s+)?(\d+)?[- ]?(day|week|month|year)s?", re.I)


def parse_company_limit(text):
    """'limited to two applications within 90 days' -> (2, 90). Returns None when no limit is stated."""
    best = None
    for m in LIMIT_RX.finditer(text or ""):
        n = _NUMW.get(m.group(1).lower()) or (int(m.group(1)) if m.group(1).isdigit() else None)
        if not n:
            continue
        unit = {"day": 1, "week": 7, "month": 30, "year": 365}[m.group(3).lower()]
        days = int(m.group(2) or 1) * unit
        if best is None or days > best[1]:
            best = (n, days)
    return best


def limit_block(company, text=""):
    """Reason string if applying to `company` would break the default limit or a limit stated in `text`
    (posting / form page); None when there is room. Only Submitted tracker rows count."""
    checks = [("default", *company_limit_default())]
    st = parse_company_limit(text)
    if st:
        checks.append(("stated on the posting", *st))
    for src, cnt, days in checks:
        done = company_applications(company, days)
        if done >= cnt:
            return f"company limit reached ({src}: max {cnt} per {days} days, {done} already submitted)"
    return None


# ---------------- tracker (existing script) ----------------
def tracker_add(job, status, folder=None, resume="", notes=""):
    """status: 'Submitted' | 'Needs you: <why>' | 'Skipped: <why>' | 'Ready to submit'."""
    args = [sys.executable, str(SCRIPTS / "tracker.py"), "add", str(TRACKER),
            "--set", f"company={job['company']}", "--set", f"role={job['title']}",
            "--set", f"status={status}", "--set", f"location={job.get('location', '')}",
            "--set", f"posting_url={job['url']}", "--set", f"notes={notes}"]
    if folder:
        try:
            rel = Path(folder).relative_to(ROOT)
        except ValueError:
            rel = Path(folder)
        args += ["--set", f"folder={rel}"]
    if resume:
        args += ["--set", f"resume={resume}"]
    r = subprocess.run(args, capture_output=True, text=True)
    if r.returncode != 0:
        log.warning("tracker add failed (%s): %s", r.returncode, (r.stdout or r.stderr)[:200])
        return None
    try:
        return json.loads(r.stdout)
    except Exception:
        return None


def record_result(path, entry):
    """Append one outcome line for the morning report."""
    STATE.mkdir(exist_ok=True)
    with open(path, "a") as f:
        f.write(json.dumps(entry, ensure_ascii=False) + "\n")


def skills_inventory(limit=3500):
    """Confirmed skills/projects from skills-inventory.md (usable in screening, letters and form answers)."""
    try:
        return INVENTORY.read_text()[:limit]
    except Exception:
        return ""
