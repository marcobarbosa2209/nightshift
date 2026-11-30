#!/usr/bin/env python3
"""Morning report built from the shared database: reports/<date>.md (+ .html). The email is multipart: plain text + HTML styled like the
Mac app (soft grey canvas, white rounded cards, status pills). Inline CSS and tables only (Gmail), max width 640px, dark-mode block.

  .venv/bin/python morning_report.py --dry-run --email --test     # sends ONE "[PIPELINE TEST]" mail to email.report_to"""
import argparse
import collections
import datetime as dt
import subprocess
import sys
from html import escape

import common
import jobsdb
from common import PIPE, TODAY, setup_logging

KIND_ORDER = ["human_check", "sign_in", "question", "email_approve", "apply_by_hand", "check_went_through", None]
KIND_LABEL = {"human_check": "Human checks", "sign_in": "Sign-ins", "question": "Questions to answer", "email_approve": "Emails to approve",
              "apply_by_hand": "Apply by hand", "check_went_through": "Check it went through", None: "Ready to submit"}
KIND_HINT = {"human_check": "Open it, tick the check, press Submit.", "sign_in": "Sign in or create the account, then apply.",
             "question": "Answer the marked questions, then Submit.", "email_approve": "Review the drafted email and send it with the PDFs.",
             "apply_by_hand": "Open the posting and apply yourself.", "check_went_through": "Check whether the application went through."}


# ------------------------------------------------------------------ data
def gmail_section(dry, run_id=None):
    """Run the Gmail pass (labels job emails; in dry runs it only reads, writes replies to the DB). Never fatal."""
    try:
        import gmail_pass
        return gmail_pass.run(days=2, dry=dry, run_id=run_id)
    except Exception as e:
        return {"error": str(e)[:120], "messages": []}


def collect(conn, run_id=None, dry=False):
    run = conn.execute("SELECT * FROM runs WHERE id=?", (run_id,)).fetchone() if run_id else conn.execute("SELECT * FROM runs ORDER BY started_at DESC LIMIT 1").fetchone()
    counts = jobsdb.jload(run["counts"], {}) if run else {}
    todo = []
    for a in conn.execute("SELECT * FROM todo ORDER BY status_updated_at DESC"):
        todo.append(dict(a))
    todo.sort(key=lambda a: KIND_ORDER.index(a["todo_kind"]) if a["todo_kind"] in KIND_ORDER else 5)
    plans = {r[0] for r in conn.execute("SELECT application_id FROM prefill_plans")}
    for a in todo:
        a["has_plan"] = a["id"] in plans
    since = (dt.datetime.now(dt.timezone.utc) - dt.timedelta(days=1)).strftime("%Y-%m-%dT%H:%M:%SZ")
    submitted = [dict(r) for r in conn.execute("SELECT * FROM applications WHERE status='submitted' AND (status_updated_at>=? OR run_id=?) ORDER BY status_updated_at DESC LIMIT 20",
                                               (since, run["id"] if run else ""))]
    rsince = (dt.datetime.now(dt.timezone.utc) - dt.timedelta(days=2)).strftime("%Y-%m-%dT%H:%M:%SZ")
    replies = [dict(r) for r in conn.execute("SELECT * FROM replies WHERE received_at>=? OR seen=0 ORDER BY received_at DESC LIMIT 30", (rsince,))]
    reasons = collections.Counter()
    if run:
        for r in conn.execute("SELECT detail FROM events WHERE run_id=? AND kind='skipped'", (run["id"],)):
            reasons[(r[0] or "no reason")[:90]] += 1
    skipped_total = (counts.get("skipped", 0) or 0) + sum((counts.get("dropped") or {}).values())
    q = (jobsdb.get_kv(conn, "composio.quota", {}) or {})
    quota = None
    for tool, v in q.items():
        if "SEARCH_API" in tool or quota is None:
            quota = v
    health = {k: jobsdb.get_kv(conn, k, {}) for k in ("ollama", "prefill_server", "schedule")}
    return {"date": dt.date.today(), "dry": dry or (run and run["mode"] == "dry"), "run": dict(run) if run else None, "counts": counts, "todo": todo,
            "submitted": submitted, "replies": replies, "skipped_total": skipped_total, "skip_reasons": reasons.most_common(6),
            "dropped": counts.get("dropped") or {}, "quota": quota, "health": health}


def link_of(a):
    return a.get("apply_url") or a.get("posting_url") or ""


def quota_line(d):
    q = d["quota"]
    if not q:
        return "Composio quota: unknown"
    left = f"{q.get('remaining', '?')}" + (f" of {q['limit']}" if q.get("limit") else "")
    return f"Composio quota: {left} left" + (f", resets {q['resets_at']}" if q.get("resets_at") else "")


def health_line(d):
    h = d["health"]
    bits = [quota_line(d), "Ollama " + ("running" if (h.get("ollama") or {}).get("running") else "not running"),
            "Prefill server " + ("running" if (h.get("prefill_server") or {}).get("running") else "stopped")]
    return " · ".join(bits)


# ------------------------------------------------------------------ markdown / text
def to_text(d):
    n = len(d["todo"])
    L = [f"Job pipeline report {d['date'].isoformat()}" + (" (DRY RUN: nothing was submitted)" if d["dry"] else ""),
         f"{n} thing{'s' if n != 1 else ''} need{'' if n != 1 else 's'} you", "",
         f"Submitted: {len(d['submitted'])}  |  To do: {n}  |  Replies: {len(d['replies'])}  |  Skipped: {d['skipped_total']}", ""]
    L.append("TO DO")
    if not d["todo"]:
        L.append("(nothing)")
    i, last = 0, "x"
    for a in d["todo"]:
        if a["todo_kind"] != last:
            last = a["todo_kind"]
            L += ["", f"{KIND_LABEL.get(last, 'Other')}:"]
        i += 1
        L.append(f"{i}. {a['company']} - {a['role']}")
        L.append(f"   Why: {a['todo_reason'] or a['next_step'] or KIND_HINT.get(a['todo_kind'], '')}")
        if link_of(a):
            L.append(f"   Open: {link_of(a)}" + ("  (the Chrome extension pre-fills it)" if a["has_plan"] else ""))
        if a["folder"]:
            L.append(f"   Folder: {a['folder']}")
    L += ["", "SUBMITTED"] + ([f"- {a['company']} - {a['role']}" for a in d["submitted"]] or ["(nothing)"])
    L += ["", "REPLIES"] + ([f"- [{r['category']}] {r.get('company') or r.get('from_addr') or ''}: {r.get('subject') or ''}" for r in d["replies"]] or ["(none)"])
    L += ["", f"SKIPPED: {d['skipped_total']}"] + [f"- {r}: {c}" for r, c in d["skip_reasons"]] + [f"- Pre-filter: {k}: {v}" for k, v in d["dropped"].items()]
    L += ["", health_line(d)]
    return "\n".join(L) + "\n"


# ------------------------------------------------------------------ html
CSS = """
body,.bg{background:#E9EBF0}
.card{background:#FFFFFF}
.fg{color:#1D1D1F}.fg2{color:#636366}
.ln{border-color:#E5E5E8}
.tile{background:#F2F2F4}
@media (prefers-color-scheme: dark){
 body,.bg{background:#121215 !important}
 .card{background:#1F1F23 !important}
 .fg{color:#F5F5F7 !important}.fg2{color:#A1A1A6 !important}
 .ln{border-color:#2E2E33 !important}
 .tile{background:#2A2A2F !important}
 .p-ok{background:#1B3A25 !important;color:#5AD072 !important}.p-warn{background:#44300F !important;color:#FFAA33 !important}
 .p-intv{background:#35244A !important;color:#C88BFF !important}.p-mute{background:#303034 !important;color:#AEAEB2 !important}
 .p-info{background:#0F2D4F !important;color:#409CFF !important}.p-err{background:#4A1D1A !important;color:#FF6B60 !important}
}
"""
PILL = {"ok": ("#DFF3E4", "#1B7030"), "warn": ("#FDEDD9", "#9A4C00"), "intv": ("#F1E6F8", "#7E32B0"), "mute": ("#ECECEE", "#5F5F64"),
        "info": ("#E1EEFC", "#0058B8"), "err": ("#FBE5E3", "#B3241A")}
FONT = "-apple-system,BlinkMacSystemFont,'SF Pro Text','Helvetica Neue',Arial,sans-serif"


def pill(text, tone):
    bg, fg = PILL[tone]
    return (f'<span class="p-{tone}" style="display:inline-block;background:{bg};color:{fg};font-size:12px;font-weight:600;line-height:16px;'
            f'padding:3px 9px;border-radius:10px;">{escape(text)}</span>')


def card(inner, pad="20px 22px"):
    return (f'<tr><td style="padding:0 0 12px 0;"><table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" class="card" '
            f'style="background:#FFFFFF;border-radius:14px;"><tr><td style="padding:{pad};font-family:{FONT};">{inner}</td></tr></table></td></tr>')


def label(text):
    return f'<div class="fg2" style="font-size:11px;font-weight:600;letter-spacing:.06em;text-transform:uppercase;color:#636366;margin:0 0 10px 0;">{escape(text)}</div>'


def button(url, text="Open application"):
    return (f'<table role="presentation" cellpadding="0" cellspacing="0" border="0"><tr><td style="background:#0068D6;border-radius:8px;">'
            f'<a href="{escape(url, quote=True)}" style="display:inline-block;padding:7px 14px;font-family:{FONT};font-size:13px;font-weight:600;'
            f'color:#FFFFFF;text-decoration:none;">{escape(text)}</a></td></tr></table>')


def tile(n, text):
    return (f'<td width="25%" style="padding:0 4px;"><table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" class="tile" '
            f'style="background:#F2F2F4;border-radius:10px;"><tr><td style="padding:10px 12px;font-family:{FONT};"><div class="fg" style="font-size:22px;font-weight:700;color:#1D1D1F;">{n}</div>'
            f'<div class="fg2" style="font-size:12px;color:#636366;">{escape(text)}</div></td></tr></table></td>')


def to_html(d):
    n = len(d["todo"])
    date = d["date"].strftime("%A, %-d %B")
    out = []
    banner = (" " + pill("Dry run / test", "info")) if d["dry"] else ""
    out.append(card(f'<div class="fg2" style="font-size:13px;color:#636366;">{escape(date)}{banner}</div>'
                    f'<div class="fg" style="font-size:26px;font-weight:700;color:#1D1D1F;margin-top:4px;">{n} thing{"s" if n != 1 else ""} need{"" if n != 1 else "s"} you</div>'
                    f'<div class="fg2" style="font-size:14px;color:#636366;margin-top:4px;">Job pipeline report</div>'))
    strip = "".join([tile(len(d["submitted"]), "Submitted"), tile(n, "To do"), tile(len(d["replies"]), "Replies"), tile(d["skipped_total"], "Skipped")])
    out.append(f'<tr><td style="padding:0 0 12px 0;"><table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="margin:0 -4px;width:calc(100% + 8px);"><tr>{strip}</tr></table></td></tr>')
    # to-do
    if d["todo"]:
        body, i, last = [], 0, "x"
        for a in d["todo"]:
            if a["todo_kind"] != last:
                last = a["todo_kind"]
                cnt = sum(1 for x in d["todo"] if x["todo_kind"] == last)
                tone = "info" if last is None else "warn"
                body.append(f'<div style="margin:{"0" if i == 0 else "18px"} 0 8px 0;">{pill(KIND_LABEL.get(last, "Other"), tone)} <span class="fg2" style="font-size:12px;color:#636366;">{cnt}</span></div>')
            i += 1
            why = a["todo_reason"] or a["next_step"] or KIND_HINT.get(a["todo_kind"], "")
            extra = '<div class="fg2" style="font-size:12px;color:#636366;margin-top:2px;">Pre-filled: the Chrome extension fills this page for you.</div>' if a["has_plan"] else ""
            folder = f'<div class="fg2" style="font-size:12px;color:#636366;margin-top:2px;">Folder: {escape(a["folder"])}</div>' if a["folder"] else ""
            btn = f'<div style="margin-top:8px;">{button(link_of(a))}</div>' if link_of(a) else ""
            body.append(f'<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" class="ln" style="border-top:1px solid #E5E5E8;"><tr>'
                        f'<td width="30" valign="top" style="padding:12px 0;font-family:{FONT};font-size:13px;font-weight:700;color:#636366;" class="fg2">{i}</td>'
                        f'<td valign="top" style="padding:12px 0;font-family:{FONT};"><div class="fg" style="font-size:15px;font-weight:600;color:#1D1D1F;">{escape(a["company"])} '
                        f'<span class="fg2" style="font-weight:400;color:#636366;">· {escape(a["role"])}</span></div>'
                        f'<div class="fg" style="font-size:13px;color:#1D1D1F;margin-top:3px;">{escape(why)}</div>{extra}{folder}{btn}</td></tr></table>')
        out.append(card(label(f"To do · {n}") + "".join(body)))
    else:
        out.append(card(label("To do") + '<div class="fg" style="font-size:14px;color:#1D1D1F;">Nothing is waiting for you.</div>'))
    # submitted
    rows = "".join(f'<tr><td class="ln" style="padding:8px 0;border-top:1px solid #E5E5E8;font-family:{FONT};font-size:14px;"><span class="fg" style="color:#1D1D1F;font-weight:600;">{escape(a["company"])}</span>'
                   f' <span class="fg2" style="color:#636366;">· {escape(a["role"])}</span></td><td align="right" class="ln" style="padding:8px 0;border-top:1px solid #E5E5E8;">{pill("Submitted", "ok")}</td></tr>'
                   for a in d["submitted"]) or f'<tr><td class="fg2" style="font-family:{FONT};font-size:14px;color:#636366;">Nothing submitted.</td></tr>'
    out.append(card(label(f"Submitted · {len(d['submitted'])}") + f'<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0">{rows}</table>'))
    # replies
    tone = {"interview": ("Interview", "intv"), "assessment": ("Coding test", "intv"), "rejection": ("Rejection", "mute"), "received": ("Received", "ok"), "other": ("Other", "mute")}
    if d["replies"]:
        rows = ""
        for r in sorted(d["replies"], key=lambda r: ["interview", "assessment", "rejection", "received", "other"].index(r["category"])):
            t, tn = tone[r["category"]]
            who = r.get("company") or (r.get("from_addr") or "")[:40]
            subj = escape((r.get("subject") or "")[:90])
            if r.get("gmail_url"):
                subj = f'<a href="{escape(r["gmail_url"], quote=True)}" style="color:#0068D6;text-decoration:none;">{subj}</a>'
            rows += (f'<tr><td valign="top" width="96" class="ln" style="padding:9px 0;border-top:1px solid #E5E5E8;">{pill(t, tn)}</td>'
                     f'<td class="ln" style="padding:9px 0;border-top:1px solid #E5E5E8;font-family:{FONT};font-size:14px;"><span class="fg" style="color:#1D1D1F;font-weight:600;">{escape(who)}</span>'
                     f'<div class="fg2" style="font-size:13px;color:#636366;">{subj}</div></td></tr>')
        out.append(card(label(f"Replies · {len(d['replies'])}") + f'<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0">{rows}</table>'))
    else:
        out.append(card(label("Replies") + f'<div class="fg2" style="font-size:14px;color:#636366;">No new replies in the last 2 days.</div>'))
    # skipped
    sk = "".join(f'<div class="fg2" style="font-size:13px;color:#636366;margin-top:3px;">{escape(r)}: {c}</div>' for r, c in d["skip_reasons"])
    sk += "".join(f'<div class="fg2" style="font-size:13px;color:#636366;margin-top:3px;">Pre-filter · {escape(k)}: {v}</div>' for k, v in d["dropped"].items())
    out.append(card(label("Skipped") + f'<div class="fg" style="font-size:14px;color:#1D1D1F;">{d["skipped_total"]} postings were skipped.</div>{sk}'))
    # health
    q = d["quota"]
    qtone = "warn" if q and isinstance(q.get("remaining"), int) and q["remaining"] < 20 else "ok"
    out.append(f'<tr><td class="fg2" style="padding:4px 4px 0 4px;font-family:{FONT};font-size:12px;color:#636366;text-align:center;">{pill(quota_line(d), qtone)}'
               f'<div style="margin-top:8px;">{escape(health_line(d))}</div></td></tr>')
    return (f'<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">'
            f'<meta name="color-scheme" content="light dark"><meta name="supported-color-schemes" content="light dark"><style>{CSS}</style></head>'
            f'<body class="bg" style="margin:0;padding:0;background:#E9EBF0;"><table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" class="bg" style="background:#E9EBF0;">'
            f'<tr><td align="center" style="padding:20px 12px;"><table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="max-width:640px;width:100%;">'
            f'{"".join(out)}</table></td></tr></table></body></html>')


# ------------------------------------------------------------------ build / send
def send_report(path, subject_prefix="", rec=None):
    """Email the report (plain text + HTML alternative) to email.report_to."""
    import common
    import email_apply
    cfg = common.load_rules().get("email", {})
    text = path.read_text()
    html_body = path.with_suffix(".html").read_text()
    n = text.splitlines()[1] if len(text.splitlines()) > 1 else ""
    subject = f"{subject_prefix}Job pipeline report {TODAY}" + (f" - {n}" if n else "")
    email_apply.send_gmail_multipart(cfg.get("report_to") or common.load_profile().get("email", ""), subject, text, html_body)
    return subject


def build(dry=False, rec=None, gmail=True, server=True):
    conn = rec.conn if rec and rec.conn else jobsdb.get()
    run_id = rec.run_id if rec else None
    if gmail:
        gmail_section(dry, run_id)
    d = collect(conn, run_id, dry)
    (PIPE / "reports").mkdir(exist_ok=True)
    out = PIPE / "reports" / f"{TODAY}{'-dryrun' if dry else ''}.md"
    out.write_text(to_text(d))
    out.with_suffix(".html").write_text(to_html(d))
    if server:
        from prefill import server as srv
        if not srv.running():
            subprocess.Popen([sys.executable, str(PIPE / "prefill" / "server.py")], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    return out


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--email", action="store_true", help="also email the report to email.report_to")
    ap.add_argument("--test", action="store_true", help="prefix the subject with [PIPELINE TEST]")
    ap.add_argument("--no-gmail", action="store_true", help="skip the Gmail pass")
    ap.add_argument("--no-server", action="store_true", help="do not start the prefill server")
    a = ap.parse_args()
    setup_logging()
    out = build(dry=a.dry_run, gmail=not a.no_gmail, server=not a.no_server)
    print(out, out.with_suffix(".html"))
    if a.email:
        print("emailed:", send_report(out, "[PIPELINE TEST] " if a.test else ""))
