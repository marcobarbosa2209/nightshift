"""Screening: cheap Python rules first, then the small LLM decides apply / skip with a reason."""
import re
from urllib.parse import urlparse

from common import skills_inventory, SCREEN_MODEL, load_profile, load_rules, log, norm
from llm import chat_json

RULES = load_rules()
PROFILE = load_profile()
SKIP_COMPANIES = [norm(x) for x in re.split(r"[,;\n]", PROFILE.get("skipCompanies", "")) if x.strip()]


def _has(text, kw):
    kw = kw.lower().strip()
    pat = r"(?<![a-z0-9])" + re.escape(kw) + (r"(?![a-z0-9])" if len(kw) <= 3 else "")
    return re.search(pat, text.lower()) is not None


def is_remote(text):
    return any(_has(text, w) for w in RULES["remote_words"])


def prefilter(job):
    """True = keep for LLM screening. Pure Python, no network."""
    return reject_reason(job) is None


def reject_reason(job):
    host = urlparse(job["url"]).netloc.lower()
    if "linkedin" in host or job.get("source") == "linkedin" or "linkedin" in job.get("ats", ""):
        return "LinkedIn is never used"
    if any(norm(job["company"]) == c or (c and c in norm(job["company"])) for c in SKIP_COMPANIES):
        return "company in skipCompanies"
    title = job["title"]
    if job.get("source") == "spontaneous":
        return None
    for kw in RULES["title_exclude"]:
        if _has(title, kw):
            return f"title excluded ({kw.strip()})"
    if not any(_has(title, kw) for kw in RULES["role_keywords"]):
        return "title not a software/data/QA/AI role"
    loc = job.get("location", "")
    if loc and not any(_has(loc, kw) for kw in RULES["location_ok"]) and not is_remote(loc):
        return f"location not Portugal/remote ({loc[:40]})"
    low = loc.lower()
    if low and is_remote(low) and any(_has(low, b) for b in RULES.get("remote_blocked_regions", [])) \
            and not any(_has(low, g) for g in RULES.get("remote_ok_regions", [])):
        return f"remote role restricted to another region ({loc[:40]})"
    return None


SYSTEM = """You screen job postings for one candidate. Reply with JSON only:
{"apply": true|false, "reason": "<=15 words", "route_hint": "ats|email|other"}"""


def screen(job):
    """Returns (apply: bool, reason: str)."""
    r = reject_reason(job)
    if r:
        return False, r
    if job.get("source") == "spontaneous":
        return True, "spontaneous target"
    user = (f"CANDIDATE:\n{RULES['candidate']['summary']}\n{skills_inventory(2500)}\n\nRULES:\n{RULES['llm_rules']}\n\n"
            f"POSTING\nTitle: {job['title']}\nCompany: {job['company']}\nLocation: {job['location']}\n"
            f"Description:\n{job['description'][:6000] or '(no description available)'}")
    res = chat_json(SCREEN_MODEL, SYSTEM, user, timeout=180, retries=1)
    if not isinstance(res, dict) or "apply" not in res:
        return False, "screening model gave no answer"
    ok = res["apply"] is True or str(res["apply"]).lower() == "true"
    return ok, str(res.get("reason", ""))[:160]
