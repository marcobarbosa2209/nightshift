"""Step 1 of discovery: build a list of software/IT employers in the Porto/Braga region.
Sources (each best-effort, a failure only logs): our own target lists, itjobs.pt internship listings
(estágio profissional / Estágio +Talento), net-empregos, sapo emprego, teamlyzer, IEFP offers.
IEFP internship sources are put first. Output: discover/out/companies-<date>.json
TODO: free-form web search (no search API configured); add one here if you get a key."""
import csv
import json
import re
import time

import requests

from common import PIPE, ROOT, TODAY, load_companies, log, norm
from sources import itjobs

UA = {"User-Agent": "Mozilla/5.0 (nightshift; personal use)"}
OUT = PIPE / "discover" / "out"


def _get(url, params=None):
    time.sleep(2)
    r = requests.get(url, params=params, headers=UA, timeout=30)
    r.raise_for_status()
    return r.text


def from_itjobs_internships():
    out = []
    for contract in (3, 5):      # 3 = estágio profissional, 5 = estágio académico
        for facet in itjobs.LISTS.values():
            try:
                html = _get(itjobs.BASE + "/emprego", {"location": facet, "contract": contract})
            except Exception as e:
                log.warning("discover itjobs: %s", str(e)[:80]); continue
            for m in re.finditer(r'<div class="list-name"><a title="([^"]+)" href="(/empresa/[^"]+)"', html):
                out.append({"name": m.group(1), "city": "Porto/Braga", "source": "iefp-internship (itjobs)", "priority": 0,
                            "hint": itjobs.BASE + m.group(2)})
    try:    # "Estágio +Talento" free-text search
        html = _get(itjobs.BASE + "/emprego", {"q": "Estágio +Talento"})
        for m in re.finditer(r'<div class="list-name"><a title="([^"]+)"', html):
            out.append({"name": m.group(1), "city": "PT", "source": "estagio+talento (itjobs)", "priority": 0})
    except Exception as e:
        log.debug("estagio+talento: %s", e)
    return out


def from_net_empregos():
    out = []
    try:
        html = _get("https://www.net-empregos.com/pesquisa-empregos.asp", {"chaves": "estagio informatica", "cidade": "Porto"})
        for m in re.finditer(r'class="company"[^>]*>\s*(?:<[^>]+>)*\s*([^<]{3,60})<', html):
            out.append({"name": m.group(1).strip(), "city": "Porto", "source": "net-empregos", "priority": 1})
    except Exception as e:
        log.info("discover net-empregos unavailable: %s", str(e)[:80])
    return out


def from_sapo():
    out = []
    try:
        html = _get("https://emprego.sapo.pt/pesquisa", {"q": "programador estágio", "l": "Porto"})
        for m in re.finditer(r'class="[^"]*company[^"]*"[^>]*>\s*(?:<[^>]+>)*\s*([^<]{3,60})<', html):
            out.append({"name": m.group(1).strip(), "city": "Porto", "source": "sapo-emprego", "priority": 1})
    except Exception as e:
        log.info("discover sapo unavailable: %s", str(e)[:80])
    return out


def from_teamlyzer():
    out = []
    for city in ("porto", "braga"):
        try:
            html = _get(f"https://pt.teamlyzer.com/companies", {"location": city})
            for m in re.finditer(r'href="/companies/([\w-]+)"[^>]*>\s*([^<]{2,60})<', html):
                out.append({"name": m.group(2).strip(), "city": city.title(), "source": "teamlyzer", "priority": 2,
                            "hint": f"https://pt.teamlyzer.com/companies/{m.group(1)}"})
        except Exception as e:
            log.info("discover teamlyzer %s unavailable: %s", city, str(e)[:80])
    return out


def from_iefp():
    out = []
    try:
        html = _get("https://iefponline.iefp.pt/IEFP/pesquisas/search_ofertas.do", {"descricao": "estágio informática"})
        for m in re.finditer(r'(?:Entidade|Empregador)[^<]*</[^>]+>\s*<[^>]+>\s*([^<]{3,80})<', html):
            out.append({"name": m.group(1).strip(), "city": "PT", "source": "iefp-internship", "priority": 0})
    except Exception as e:
        log.info("discover iefp unavailable (site is form/JS driven): %s", str(e)[:80])
    return out


def from_local_lists():
    out = []
    for c in load_companies().get("companies", []):
        out.append({"name": c["name"], "source": "ats-list", "priority": 3})
    for f in ("spontaneous-targets.tsv", "porto-braga-targets.tsv"):
        try:
            for r in csv.DictReader(open(ROOT / f), delimiter="\t"):
                out.append({"name": r["company"], "city": r.get("city", ""), "website": r.get("website") or r.get("careers_url", ""),
                            "source": f, "priority": 2})
        except Exception:
            pass
    return out


def build():
    allc = {}
    for fn in (from_iefp, from_itjobs_internships, from_net_empregos, from_sapo, from_teamlyzer, from_local_lists):
        got = fn()
        log.info("discover companies: %-28s %d", fn.__name__, len(got))
        for c in got:
            k = norm(c["name"])
            if k and (k not in allc or c["priority"] < allc[k]["priority"]):
                prev = allc.get(k, {})
                allc[k] = {**prev, **c, "website": c.get("website") or prev.get("website", "")}
    lst = sorted(allc.values(), key=lambda c: c["priority"])
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / f"companies-{TODAY}.json").write_text(json.dumps(lst, indent=1, ensure_ascii=False))
    return lst
