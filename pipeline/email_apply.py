"""Email-only targets: send a spontaneous/email application through Composio Gmail (GMAIL_SEND_EMAIL) with the tailored
resume PDF attached. Sends ONLY in --live runs, max `email.max_per_night` per night, never twice to the same address.
In dry runs (or when a guard blocks) it writes email-draft.txt and queues "email to send" for the morning list."""
import datetime as dt
import json
import re
from pathlib import Path

import common
from apply.base import Result
from common import STATE, TODAY, TRACKER, log, norm



def _contact():
    """Name / email / phone / website for the sign-off, always read from profile.json (never hard-coded)."""
    try:
        p = common.load_profile()
    except Exception:
        p = {}
    name = f"{p.get('firstName', '')} {p.get('lastName', '')}".strip() or "Your Name"
    return {"name": name, "email": p.get("email", ""), "phone": p.get("phone", ""),
            "site": p.get("portfolio") or p.get("website") or ""}


def _signoff(c):
    return "\n".join(x for x in (c["name"], " | ".join(y for y in (c["email"], c["phone"]) if y), c["site"]) if x)


def subject_pt():
    return f"Candidatura espontânea – Developer ({_contact()['name']})"


def subject_en():
    return f"Spontaneous application – Developer ({_contact()['name']})"


EMAILED = STATE / "emailed.json"
PT_WORDS = {"de", "da", "do", "para", "com", "que", "uma", "não", "estou", "tenho", "gostaria", "equipa", "vaga",
            "candidatura", "experiência", "cumprimentos", "boa", "tarde", "exmos", "caros", "senhores", "disponibilidade"}
FALLBACK_BODY = """Boa tarde,

Chamo-me {name}, sou developer e estou a concluir o mestrado em Engenharia Informática.
Tenho experiência em desenvolvimento web e mobile e disponibilidade para começar de imediato.

Envio em anexo o meu CV. Teria muito gosto em conversar sobre oportunidades na {company}.

Com os melhores cumprimentos,
{signoff}
"""


def is_portuguese(text):
    words = re.findall(r"[a-zà-ú]+", text.lower())
    if not words:
        return False
    return sum(w in PT_WORDS for w in words) / len(words) > 0.05


def subject_for(body):
    return subject_pt() if is_portuguese(body) else subject_en()


CLOSE_RE = re.compile(r"^\s*(sincerely|best regards|kind regards|regards|best|yours (sincerely|faithfully)|thank you|thanks|"
                      r"com os melhores cumprimentos|cumprimentos|atenciosamente|melhores cumprimentos|cordialmente|obrigado)\b[^\n]{0,40}$", re.I)
HEAD_RE = re.compile(r"^\s*(\d{1,2}[/.-]\d{1,2}[/.-]\d{2,4}|[A-Z][a-z]+ \d{1,2}, \d{4}|\d{1,2} [A-Za-zç]+ \d{4}|date:.*|.*,\s*\d{1,2} de [a-zç]+ de \d{4})\s*$")


def clean_body(text, pt):
    """Strip date/address header and any sign-off + name/contact block, then add ONE fixed closing."""
    lines = text.strip().splitlines()
    while lines and (not lines[0].strip() or HEAD_RE.match(lines[0])):
        lines.pop(0)
    # cut from the last closing line when it sits in the last ~8 lines
    for i in range(len(lines) - 1, max(-1, len(lines) - 9), -1):
        if CLOSE_RE.match(lines[i]) and not lines[i].strip().lower().startswith(("thank you for", "thanks for")):
            lines = lines[:i]
            break
    else:
        while lines and (not lines[-1].strip() or re.search(re.escape(_contact()["name"].lower()) + r"|@|\+?351|https?://|^\s*[\d \-+]{9,}$", lines[-1], re.I)):
            lines.pop()
    closing = ("Com os melhores cumprimentos," if pt else "Best regards,") + "\n" + _signoff(_contact())
    return "\n".join(lines).rstrip() + "\n\n" + closing


def _load():
    try:
        return json.loads(EMAILED.read_text())
    except Exception:
        return {}


def already_emailed(addr):
    """True if state/emailed.json or any tracker cell (notes etc.) already mentions this address as emailed."""
    addr = addr.strip().lower()
    if addr in _load():
        return True
    try:
        import jobsdb
        if jobsdb.get().execute("SELECT 1 FROM emails WHERE lower(to_addr)=? AND status='sent'", (addr,)).fetchone():
            return True
    except Exception:
        pass
    try:
        import openpyxl
        ws = openpyxl.load_workbook(TRACKER, read_only=True, data_only=True).active
        for row in ws.iter_rows(values_only=True):
            if any(isinstance(c, str) and "emailed to" in c.lower() and addr in c.lower() for c in row):
                return True
    except Exception:
        pass
    return False


def sent_tonight():
    return sum(1 for v in _load().values() if v.get("date") == TODAY and v.get("kind") == "application")


def send_gmail(to, subject, body, attachment_path=None, account=None):
    """Send via GMAIL_SEND_EMAIL on the connected Gmail alias. Returns the Composio payload."""
    import composio_client as cc
    rules = common.load_rules().get("email", {})
    args = {"recipient_email": to, "subject": subject, "body": body, "is_html": False, "include_signature": False}
    if attachment_path:
        args["attachment"] = cc.upload_file(attachment_path)
    return cc.execute("GMAIL_SEND_EMAIL", args, account=account or rules.get("sender_account", "personal"))


def send_gmail_multipart(to, subject, text, html_body, account=None):
    """Send a real multipart/alternative (plain text + HTML) message through the Gmail API via Composio's proxy.
    Falls back to GMAIL_SEND_EMAIL with is_html=True (HTML only) if the proxy path is not available."""
    import base64
    from email.message import EmailMessage
    import composio_client as cc
    msg = EmailMessage()
    msg["To"], msg["Subject"] = to, subject
    msg.set_content(text)
    msg.add_alternative(html_body, subtype="html")
    raw = base64.urlsafe_b64encode(msg.as_bytes()).decode()
    try:
        r = cc.call("COMPOSIO_PROXY_EXECUTE", {"toolkit_slug": "gmail", "endpoint": "/gmail/v1/users/me/messages/send",
                                               "method": "POST", "body": {"raw": raw}})
        status = (r.get("data") or r).get("status") if isinstance(r, dict) else None
        if status is None or 200 <= int(status) < 300:
            return {"mode": "multipart", "response": str(r)[:200]}
        raise RuntimeError(f"proxy status {status}: {str(r)[:200]}")
    except Exception as e:
        log.warning("multipart send failed (%s); falling back to HTML-only", str(e)[:150])
        rules = common.load_rules().get("email", {})
        cc.execute("GMAIL_SEND_EMAIL", {"recipient_email": to, "subject": subject, "body": html_body, "is_html": True,
                                        "include_signature": False}, account=account or rules.get("sender_account", "personal"))
        return {"mode": "html-only"}


def write_draft(job, folder, files, subject, body):
    att = ", ".join(x for x in (files.get("resume"),) if x)
    (Path(folder) / "email-draft.txt").write_text(f"To: {job['email']}\nSubject: {subject}\nAttachments: {att}\n\n{body}")


def prepare_email(job, folder, files, live=False):
    folder = Path(folder)
    cl = folder / "cover-letter.txt"
    body = cl.read_text().strip() if cl.exists() and cl.read_text().strip() else FALLBACK_BODY.format(company=job["company"], name=_contact()["name"], signoff=_signoff(_contact()))
    pt = is_portuguese(body)
    body = clean_body(body, pt)
    subject = subject_pt() if pt else subject_en()
    to = job["email"].strip()
    write_draft(job, folder, files, subject, body)
    meta = {"to": to, "subject": subject, "body": body, "language": "pt" if pt else "en", "attachment": files.get("resume"), "company": job["company"]}
    queued = Result("queued", "email to send", f"Send {folder.name}/email-draft.txt to {to} with the resume PDF attached", extra={**meta, "status": "draft"})
    if not live:
        return queued
    cap = int(common.load_rules().get("email", {}).get("max_per_night", 5))
    if already_emailed(to):
        return Result("queued", "already emailed this address", f"{to} was emailed before; nothing sent")
    if sent_tonight() >= cap:
        return queued                                   # cap reached: stays on the morning list
    try:
        send_gmail(to, subject, body, files.get("resume"))
    except Exception as e:
        log.warning("email send failed for %s: %s", job["company"], str(e)[:200])
        return Result("queued", f"email send failed: {str(e)[:80]}", f"Send {folder.name}/email-draft.txt to {to} by hand",
                      extra={**meta, "status": "failed", "error": str(e)[:300]})
    data = _load()
    data[to.lower()] = {"date": TODAY, "company": job["company"], "subject": subject, "kind": "application"}
    STATE.mkdir(exist_ok=True)
    EMAILED.write_text(json.dumps(data, indent=1, ensure_ascii=False))
    return Result("submitted", "", "", confirmation=f"Emailed to {to}: {subject}", extra={**meta, "status": "sent"})
