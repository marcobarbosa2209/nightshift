"""Spontaneous-application targets from companies.yaml (email_targets, form_targets). Opt-in via --sources spontaneous."""
from common import load_companies
from sources import make_job


def fetch_all(**_):
    d = load_companies()
    jobs = []
    for t in d.get("email_targets", []):
        j = make_job("spontaneous", t["company"], "Candidatura espontânea - Developer", t.get("city", "Portugal"),
                     "mailto:" + t["email"], f"Spontaneous application. Stack: {t.get('stack', '')}", "email")
        j["email"] = t["email"]
        jobs.append(j)
    for t in d.get("form_targets", []):
        jobs.append(make_job("spontaneous", t["company"], "Candidatura espontânea - Developer", t.get("city", "Portugal"),
                             t["url"], f"Spontaneous application. Stack: {t.get('stack', '')}", "generic"))
    return jobs
