"""itjobs.pt listing pages for Porto and Braga (polite: >=2s between requests, small page cap)."""
import json
import re
import time

import requests

from common import add_source_detail, log
from sources import make_job, strip_html

UA = {"User-Agent": "Mozilla/5.0 (nightshift; personal use)"}
BASE = "https://www.itjobs.pt"
LISTS = {"Porto": "14,18", "Braga": "14,4"}   # itjobs location facet: Portugal,<district>
DELAY = 2.5


def _get(url, params=None):
    time.sleep(DELAY)
    r = requests.get(url, params=params, headers=UA, timeout=30)
    r.raise_for_status()
    return r.text


def parse_listing(html):
    out = []
    for m in re.finditer(r'<div class="list-title"><a class="title" title="([^"]*)" href="(/oferta/[^"]+)"', html):
        out.append((m.group(1), BASE + m.group(2)))
    return out


def parse_detail(html):
    m = re.search(r'<script type="application/ld\+json">\s*(\{.*?\})\s*</script>', html, re.S)
    if not m:
        return {}
    try:
        d = json.loads(m.group(1))
    except Exception:
        return {}
    loc = d.get("jobLocation")
    loc = loc[0] if isinstance(loc, list) and loc else loc
    city = ((loc or {}).get("address") or {}).get("addressLocality", "") if isinstance(loc, dict) else ""
    company = (d.get("hiringOrganization") or {}).get("name", "")
    remote = d.get("jobLocationType") == "TELECOMMUTE"
    return {"description": strip_html(d.get("description")), "location": city + (" / remote" if remote else ""),
            "company": company, "posted": (d.get("datePosted") or "")[:10]}


def fetch_all(prefilter=None, pages=2, **_):
    jobs, seen = [], set()
    for city, facet in LISTS.items():
        found, start = 0, len(jobs)
        for page in range(1, pages + 1):
            try:
                items = parse_listing(_get(f"{BASE}/emprego", {"location": facet, "page": page}))
            except Exception as e:
                log.warning("itjobs %s page %d failed: %s", city, page, str(e)[:100])
                break
            log.info("itjobs %s page %d: %d listings", city, page, len(items))
            found += len(items)
            for title, url in items:
                if url in seen:
                    continue
                seen.add(url)
                stub = make_job("itjobs", "", title, city, url, ats="itjobs")
                if prefilter and not prefilter(dict(stub, company="x")):   # title-level prefilter only
                    continue
                try:
                    stub.update({k: v for k, v in parse_detail(_get(url)).items() if v})
                except Exception as e:
                    log.debug("itjobs detail failed %s: %s", url, e)
                if stub["company"] and (not prefilter or prefilter(stub)):
                    jobs.append(stub)
        add_source_detail("itjobs", f"itjobs.pt/{city}", found, len(jobs) - start)
    return jobs
