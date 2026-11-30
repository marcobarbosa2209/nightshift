"""Short cover letter from master + profile facts only. Plain text -> PDF via cover_letter.py."""
import json
import re
import subprocess
import sys
from pathlib import Path

from common import skills_inventory, MASTER_TEX, PROFILE_PATH, SCRIPTS, WRITE_MODEL, load_profile, log
from llm import chat_json

SYSTEM = """You write a short cover letter (150-200 words, English, 3 short paragraphs) for Marco Barbosa.
Use ONLY the facts given in FACTS. Do not invent skills, numbers, years or employers. No placeholders.
Mention the company by name and one concrete thing from the posting. Mention he is a Portuguese citizen who needs no
sponsorship and can start immediately only if relevant to the posting. Start with "Dear <Company> hiring team," and
end with "Sincerely,\\nMarco Barbosa". Reply with JSON: {"letter": "<full text>"}"""


def facts():
    p = load_profile()
    work = "\n".join(f"- {w['title']} at {w['company']} ({w['start']} - {w['end']}): {w['highlights']}" for w in p["work"])
    proj = "\n".join(f"- {x['name']} ({x['tools']}): {x['highlights']}" for x in p["projects"])
    return f"Summary: {p['summary']}\nSkills: {p['skills']}\nWork:\n{work}\nProjects:\n{proj}\nAvailable from: {p['availableFrom']}\n\nCONFIRMED SKILLS AND PROJECTS (may be used in the letter):\n{skills_inventory(3500)}"


def write_letter(job, folder, resume_pdf=None, posting_md=None):
    """Returns {ok, txt, pdf}. Failure is non-fatal: most forms do not need a letter."""
    user = f"FACTS\n{facts()}\n\nPOSTING\n{job['title']} at {job['company']}\n{job['description'][:3500]}"
    res = chat_json(WRITE_MODEL, SYSTEM, user, timeout=600, retries=1, temperature=0.5)
    text = (res or {}).get("letter", "") if isinstance(res, dict) else ""
    if len(text.split()) < 60:
        return {"ok": False, "txt": "", "pdf": ""}
    text = re.sub(r"\[[^\]]*\]", "", text).strip()
    for a, b in {"\u202f": " ", "\u00a0": " ", "\u2019": "'", "\u2018": "'", "\u201c": '"', "\u201d": '"',
                 "\u2013": "-", "\u2014": "-", "\u2011": "-", "\u2026": "..."}.items():
        text = text.replace(a, b)
    folder = Path(folder)
    txt = folder / "cover-letter.txt"
    txt.write_text(text + "\n")
    slug = re.sub(r"[^A-Za-z0-9]+", "", job["company"])[:30] or "Company"
    pdf = folder / f"Marco_Barbosa_Cover_Letter_{slug}.pdf"
    cmd = [sys.executable, str(SCRIPTS / "cover_letter.py"), str(txt), "--profile", str(PROFILE_PATH), "--master", str(MASTER_TEX),
           "--company", job["company"], "--role", job["title"], "--out", str(pdf)]
    if posting_md and Path(posting_md).exists():
        cmd += ["--posting", str(posting_md)]
    r = subprocess.run(cmd, capture_output=True, text=True)
    try:
        d = json.loads(r.stdout)
    except Exception:
        d = {}
    if d.get("fix"):
        log.warning("cover letter checker complaints for %s: %s", job["company"], d["fix"])
        return {"ok": False, "txt": str(txt), "pdf": ""}
    return {"ok": pdf.exists(), "txt": str(txt), "pdf": str(pdf) if pdf.exists() else ""}
