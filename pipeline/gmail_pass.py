#!/usr/bin/env python3
"""Gmail pass (Composio Gmail, account alias from rules.yaml email.sender_account): label job-application emails with the
existing label "Job Applications" and collect interview invites / rejections / assessments for the morning report.
Writes state/gmail-<date>.json. Read-only except for adding the label."""
import argparse
import json
import re

import common
import composio_client as cc
from common import STATE, TODAY, log, setup_logging

QUERY = ('newer_than:{days}d -label:"Job Applications" '
         '(candidatura OR application OR "your application" OR "thank you for applying" OR recruiter OR recrutamento '
         'OR entrevista OR interview OR assessment OR "coding challenge" OR "teste técnico" OR "next steps" '
         'OR "unfortunately" OR "infelizmente" OR "processo de seleção" OR "talent acquisition" '
         'OR from:greenhouse.io OR from:lever.co OR from:ashbyhq.com OR from:workablemail.com OR from:smartrecruiters.com '
         'OR from:teamtailor OR from:personio OR from:recruitee)')
INTERVIEW = r"interview|entrevista|schedule a (call|chat)|marcar (uma )?(chamada|conversa)|invite you to (a |an )?(call|chat|meet)|convidar-te para"
ASSESS = r"assessment|coding (challenge|test)|take-home|teste técnico|desafio técnico|hackerrank|codility|case study|prova"
REJECT = r"unfortunately|regret to inform|not (be )?moving forward|other candidates|infelizmente|não (foi )?selecionad|não avançar|decidimos (não )?prosseguir|will not be proceeding|position has been filled"


NOISE_SENDERS = ("match.indeed.com", "jobalerts", "alertas de vaga", "jobs-listings", "linkedin.com")
ACK = r"thanks? (you )?for applying|thank you for (your )?(applying|application|interest)|received your application|candidatura recebida|obrigad[oa] (pela|por se)|recebemos a tua candidatura"


def classify(subject, text):
    t = f"{subject} {text}".lower()
    if re.search(ACK, f"{subject}".lower()):
        return "received"
    if re.search(REJECT, t):
        return "rejection"
    if re.search(ASSESS, t):
        return "assessment"
    if re.search(INTERVIEW, t):
        return "interview"
    return "other"


def label_id(account, name):
    d = cc.execute("GMAIL_LIST_LABELS", {}, account=account)
    for l in d.get("labels", []):
        if l.get("name", "").lower() == name.lower():
            return l["id"]
    return None


ALLOWED = {"interview": ("submitted", "assessment"), "assessment": ("submitted",), "rejection": ("submitted", "interview", "assessment")}
TO_STATUS = {"interview": "interview", "assessment": "assessment", "rejection": "rejected"}


def record(found, dry, run_id=None):
    """Replies -> DB (linked to the application by company); a clear interview/test/rejection also moves the application's status."""
    import jobsdb
    conn = jobsdb.get()
    changed = []
    for f in found:
        cat = f["kind"] if f["kind"] in ("interview", "assessment", "rejection", "received", "other") else "other"
        aid = jobsdb.find_app_by_company(conn, f"{f['from']} {f['subject']}")
        comp = (conn.execute("SELECT company FROM applications WHERE id=?", (aid,)).fetchone() or [None])[0] if aid else None
        received = f["date"] if re.match(r"\d{4}-\d{2}-\d{2}T", f.get("date") or "") else jobsdb.now()
        new = not conn.execute("SELECT 1 FROM replies WHERE gmail_id=?", (f["id"],)).fetchone()
        jobsdb.upsert_reply(conn, f["id"], received, cat, aid, thread_id=f.get("thread"), company=comp, from_addr=f["from"],
                            subject=f["subject"], snippet=f.get("snippet"), gmail_url=f["link"])
        if new and aid:
            jobsdb.add_event(conn, "reply", f"Reply · {cat}", f["subject"][:200], aid, run_id, {"gmail_id": f["id"]})
            if cat in TO_STATUS and not dry:
                cur = conn.execute("SELECT status FROM applications WHERE id=?", (aid,)).fetchone()[0]
                if cur in ALLOWED[cat] and jobsdb.set_status(conn, aid, TO_STATUS[cat], detail=f"Reply: {f['subject'][:120]}", run_id=run_id):
                    changed.append((aid, TO_STATUS[cat]))
    return changed


def run(days=3, max_results=50, dry=False, run_id=None):
    cfg = common.load_rules().get("email", {})
    acct, name = cfg.get("sender_account", "personal"), cfg.get("gmail_label", "Job Applications")
    lid = label_id(acct, name)
    if not lid:
        log.warning("gmail label %r not found; skipping labeling", name)
    d = cc.execute("GMAIL_FETCH_EMAILS", {"query": QUERY.format(days=days), "max_results": max_results, "verbose": False,
                                          "include_payload": False}, account=acct)
    own = (common.load_profile().get("email") or "").lower()
    msgs = [m for m in d.get("messages", []) if not (own and own in m.get("sender", "").lower())
            and not any(n in m.get("sender", "").lower() for n in NOISE_SENDERS)
            and not {"SENT", "DRAFT", "SPAM", "TRASH"} & set(m.get("labelIds", []))]
    found = []
    for m in msgs:
        prev = (m.get("preview") or {})
        kind = classify(m.get("subject", ""), prev.get("body", "") + " " + (m.get("messageText") or "")[:1500])
        found.append({"id": m["messageId"], "from": m.get("sender", ""), "subject": m.get("subject", ""),
                      "date": m.get("messageTimestamp", ""), "kind": kind, "link": m.get("display_url", ""),
                      "snippet": re.sub(r"\s+", " ", (prev.get("body") or m.get("messageText") or ""))[:200], "thread": m.get("threadId", "")})
    if lid and found and not dry:
        ids = [f["id"] for f in found]
        cc.execute("GMAIL_BATCH_MODIFY_MESSAGES", {"messageIds": ids, "addLabelIds": [lid]}, account=acct)
    try:
        record(found, dry, run_id)
    except Exception as e:
        log.warning("gmail pass: could not record replies in the DB: %s", e)
    out = {"date": TODAY, "labeled": 0 if dry or not lid else len(found), "messages": found}
    STATE.mkdir(exist_ok=True)
    (STATE / f"gmail-{TODAY}.json").write_text(json.dumps(out, indent=1, ensure_ascii=False))
    log.info("gmail pass: %d job emails (%s)", len(found), ", ".join(f"{k}={sum(f['kind'] == k for f in found)}" for k in ("interview", "assessment", "rejection", "received", "other")))
    return out


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--days", type=int, default=3)
    ap.add_argument("--dry-run", action="store_true", help="do not add the label")
    a = ap.parse_args()
    setup_logging()
    res = run(a.days, dry=a.dry_run)
    for f in res["messages"]:
        print(f["kind"], "|", f["from"][:40], "|", f["subject"][:70])
