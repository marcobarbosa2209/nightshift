"""Label-based fill plans for queued applications that have no saved plan (e.g. the run stopped at a bot check
before it could record one). Fields are matched by label text on the page, all optional, and only filled when
empty, so they never overwrite what another extension or the user typed. Values come from profile.json, the
application folder (tailored resume, cover letter) and the answers in its application-record.md."""
import json
import re
from pathlib import Path

import jobsdb

SKIP_VALUE = re.compile(r"^\(|left empty|^none\b|^—$|^-$|\.pdf$|filled by extension|^not ", re.I)
SKIP_LABEL = re.compile(r"resume|^cv$|cover letter$|privacy|consent|captcha", re.I)


def _profile():
    try:
        return json.loads((jobsdb.ROOT / "profile.json").read_text())
    except Exception:
        return {}


def _record_answers(folder):
    """Rows of the '## Fields' table in application-record.md: [(label, value)]."""
    try:
        text = (folder / "application-record.md").read_text()
    except Exception:
        return []
    m = re.search(r"## Fields\n(.*?)(\n## |\Z)", text, re.S)
    out = []
    for line in (m.group(1).splitlines() if m else []):
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if len(cells) != 2 or set(cells[0]) <= set("-: ") or cells[0].lower().startswith("field"):
            continue
        label, value = cells
        if " / " in label or ", " in label:   # merged rows ("First / Last name") match no single field
            continue
        if value and not SKIP_VALUE.search(value) and not SKIP_LABEL.search(label):
            out.append((label, value))
    # drafted answers: "### question" followed by the answer text
    w = re.search(r"## Written answers\n(.*?)(\n## |\Z)", text, re.S)
    for q, ans in re.findall(r"### (.+?)\n(.*?)(?=\n### |\Z)", w.group(1) if w else "", re.S):
        q = re.sub(r"\s*\(max [^)]*\)", "", q).strip()
        if ans.strip():
            out.append((q, ans.strip()))
    return out


def plan_for(row):
    p = _profile()
    folder = jobsdb.ROOT / row["folder"] if row["folder"] else None
    letter = ""
    if folder and (folder / "cover-letter.txt").exists():
        letter = (folder / "cover-letter.txt").read_text().strip()
    phone = p.get("phone", "")
    std = [
        ("first name", p.get("firstName")), ("last name", p.get("lastName")), ("surname", p.get("lastName")),
        ("full name", f"{p.get('firstName', '')} {p.get('lastName', '')}".strip()),
        ("email", p.get("email")), ("phone", phone), ("mobile", phone), ("telem", phone),
        ("linkedin", p.get("linkedin")), ("github", p.get("github")), ("portfolio", p.get("portfolio")),
        ("website", p.get("portfolio") or p.get("website")),
        ("summary", p.get("summary")), ("cover letter", letter), ("message", letter),
    ]
    fields, seen = [], set()
    # answers recorded for this application first (exact question labels), then the standard set
    for label, value in (_record_answers(folder) if folder else []) + std:
        key = label.lower()
        if not value or key in seen:
            continue
        seen.add(key)
        kind = "choice" if str(value).strip().lower() in ("yes", "no", "sim", "não", "nao") else "text"
        fields.append({"selector": "", "label": label, "value": value, "type": kind, "optional": True, "onlyIfEmpty": True})
    files = []
    if folder and row["resume_file"] and (folder / row["resume_file"]).exists():
        files.append({"selector": "", "label": "Resume", "path": str(folder / row["resume_file"]), "kind": "resume"})
    if folder and row["letter_file"] and (folder / row["letter_file"]).exists():
        files.append({"selector": "", "label": "Cover letter", "path": str(folder / row["letter_file"]), "kind": "letter"})
    url = row["apply_url"] or row["posting_url"]
    return {"url": url, "job": f"{row['company']} - {row['role']}", "reason": row["todo_reason"] or "", "application_id": row["id"],
            "folder": str(folder) if folder else "", "fields": fields, "files": files, "checkboxes": [],
            "notes": ["Generic fill: matched by label, only empty fields"], "generic": True}


def generic_plans(conn):
    rows = conn.execute("SELECT id, company, role, todo_reason, folder, resume_file, letter_file, apply_url, posting_url FROM applications a "
                        "WHERE status IN ('needs_you','ready') AND coalesce(nullif(apply_url,''), posting_url) IS NOT NULL "
                        "AND NOT EXISTS (SELECT 1 FROM prefill_plans p WHERE p.application_id = a.id) ORDER BY id").fetchall()
    return [plan_for(r) for r in rows]
