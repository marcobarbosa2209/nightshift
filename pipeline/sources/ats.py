"""Public job-board JSON APIs: Greenhouse, Lever, Ashby, SmartRecruiters, Workable.
Companies come from companies.yaml. Location/title are pre-filtered by the caller to keep detail fetches small."""
import time

import requests

from common import add_source_detail, load_companies, log
from sources import make_job, strip_html

UA = {"User-Agent": "Mozilla/5.0 (nightshift; personal use)"}


def _get(url, **kw):
    r = requests.get(url, headers=UA, timeout=30, **kw)
    r.raise_for_status()
    return r.json()


def greenhouse(c):
    d = _get(f"https://boards-api.greenhouse.io/v1/boards/{c['slug']}/jobs", params={"content": "true"})
    for j in d.get("jobs", []):
        yield make_job("ats", c["name"], j["title"], (j.get("location") or {}).get("name", ""), j["absolute_url"],
                       strip_html(j.get("content")), "greenhouse", posted=(j.get("updated_at") or "")[:10])


def lever(c):
    for j in _get(f"https://api.lever.co/v0/postings/{c['slug']}", params={"mode": "json"}):
        cat = j.get("categories") or {}
        loc = cat.get("location", "") + (" / remote" if j.get("workplaceType") == "remote" else "")
        yield make_job("ats", c["name"], j["text"], loc, j["hostedUrl"], j.get("descriptionPlain", ""), "lever",
                       apply_url=j.get("applyUrl"))


def ashby(c):
    d = _get(f"https://api.ashbyhq.com/posting-api/job-board/{c['slug']}")
    for j in d.get("jobs", []):
        loc = (j.get("location") or "") + (" / remote" if j.get("isRemote") else "")
        yield make_job("ats", c["name"], j["title"], loc, j["jobUrl"], j.get("descriptionPlain", ""), "ashby",
                       apply_url=j.get("applyUrl"), posted=(j.get("publishedAt") or "")[:10])


def smartrecruiters(c):
    # Only Portuguese postings; description fetched per posting (kept to a cap)
    d = _get(f"https://api.smartrecruiters.com/v1/companies/{c['slug']}/postings", params={"country": "pt", "limit": 100})
    for j in d.get("content", []):
        loc = j.get("location") or {}
        locs = ", ".join(x for x in (loc.get("city"), loc.get("country", "").upper()) if x)
        if loc.get("remote"):
            locs += " / remote"
        url = f"https://jobs.smartrecruiters.com/{c['slug']}/{j['id']}"
        yield make_job("ats", c["name"], j["name"], locs, url, "", "smartrecruiters", posted=(j.get("releasedDate") or "")[:10])


def smartrecruiters_detail(job):
    pid = job["url"].rsplit("/", 1)[-1]
    slug = job["url"].split("/")[3]
    try:
        d = _get(f"https://api.smartrecruiters.com/v1/companies/{slug}/postings/{pid}")
        secs = (d.get("jobAd") or {}).get("sections") or {}
        job["description"] = strip_html("\n".join(s.get("text", "") for s in secs.values() if isinstance(s, dict)))
    except Exception as e:
        log.debug("smartrecruiters detail failed: %s", e)
    return job


def workable(c):
    d = _get(f"https://apply.workable.com/api/v1/widget/accounts/{c['slug']}", params={"details": "true"})
    for j in d.get("jobs", []):
        loc = ", ".join(x for x in (j.get("city"), j.get("country")) if x)
        if j.get("telecommuting"):
            loc += " / remote"
        yield make_job("ats", c["name"], j["title"], loc, j["url"], strip_html(j.get("description")), "workable",
                       posted=(j.get("published_on") or "")[:10])


FETCHERS = {"greenhouse": greenhouse, "lever": lever, "ashby": ashby, "smartrecruiters": smartrecruiters,
            "workable": workable}


def fetch_details(job):
    if job["ats"] == "smartrecruiters" and not job["description"]:
        return smartrecruiters_detail(job)
    return job


def fetch_all(prefilter=None, **_):
    jobs = []
    for c in load_companies().get("companies", []):
        fn = FETCHERS.get(c["ats"])
        if not fn:
            continue
        try:
            got = list(fn(c))
        except Exception as e:
            log.warning("ats %s/%s failed: %s", c["ats"], c["slug"], str(e)[:100])
            add_source_detail("ats", f"{c['ats'].title()}/{c['name']}", 0, 0, error=str(e)[:100])
            continue
        kept = [j for j in got if not prefilter or prefilter(j)]
        log.info("ats %-16s %-18s %3d postings, %3d after prefilter", c["ats"], c["name"], len(got), len(kept))
        add_source_detail("ats", f"{c['ats'].title()}/{c['name']}", len(got), len(kept))
        jobs += kept
        time.sleep(0.5)
    return jobs
