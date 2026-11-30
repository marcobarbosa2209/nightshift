"""Discovery worker: a local-LLM agent (WRITE_MODEL) driving its own Playwright context over a chunk of companies.
For each company: find the website, then the careers / IEFP internship / spontaneous-application page, and extract
postings or the spontaneous route (form URL or CV email). Hard deadline; never LinkedIn; never touches CAPTCHAs.

Usage (spawned by discover/run.py): python -m discover.worker CHUNK.json OUT.jsonl DEADLINE_EPOCH WORKER_ID"""
import json
import re
import sys
import time
from pathlib import Path
from urllib.parse import quote_plus, urljoin, urlparse

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from common import PIPE, WRITE_MODEL, log, setup_logging
from llm import chat_json

MAX_STEPS = 5
CAREER_RX = re.compile(r"career|carreira|jobs|vagas|recrutamento|trabalh|join|emprego|estágio|estagio|internship|candidatura|spontaneous|espontânea|talent", re.I)
SKIP_HOSTS = ("linkedin.com", "facebook.com", "instagram.com", "indeed.com", "glassdoor.")
EMAIL_RX = re.compile(r"[\w.+-]+@[\w-]+\.[\w.]+")
SYSTEM = """You are browsing a company website to find how a junior software developer can apply there.
Given the current page and its links, reply JSON only:
{"action":"goto","url":"<one of the links>"}  to open the most promising careers / internship (estágio) / spontaneous-application page, or
{"action":"done","postings":[{"title":"","url":"","location":""}],"spontaneous":{"type":"form|email|none","target":"<url or email>"},"internship":true|false}
Only list software/IT/data/QA/AI postings. Never choose LinkedIn. Finish ('done') as soon as you have the answer."""


def snapshot(page):
    try:
        text = re.sub(r"\s+", " ", page.inner_text("body"))[:2500]
        links = page.evaluate("() => [...document.querySelectorAll('a[href]')].map(a => [a.innerText.trim().slice(0,60), a.href]).filter(x => x[0])")
    except Exception:
        return "", [], []
    seen, rel = set(), []
    for t, h in links:
        if h in seen or any(b in h for b in SKIP_HOSTS) or h.startswith(("javascript", "tel:")):
            continue
        seen.add(h)
        rel.append((t, h))
    rel.sort(key=lambda x: 0 if CAREER_RX.search(x[0] + x[1]) else 1)
    return text, rel[:45], EMAIL_RX.findall(page.content())[:5]


def find_website(page, name):
    try:
        page.goto("https://html.duckduckgo.com/html/?q=" + quote_plus(name + " Portugal site oficial"), timeout=20000)
        for a in page.query_selector_all("a.result__a"):
            href = a.get_attribute("href") or ""
            m = re.search(r"uddg=([^&]+)", href)
            if m:
                from urllib.parse import unquote
                u = unquote(m.group(1))
                if not any(b in u for b in SKIP_HOSTS + ("wikipedia", "teamlyzer", "itjobs", "net-empregos", "sapo")):
                    return u
    except Exception as e:
        log.debug("website search failed %s: %s", name, e)
    return ""


def research(page, company, deadline):
    url = company.get("website") or company.get("hint") or find_website(page, company["name"])
    if not url or any(b in url for b in SKIP_HOSTS):
        return {"company": company["name"], "error": "no website"}
    out = {"company": company["name"], "website": url, "postings": [], "spontaneous": {"type": "none"}, "internship": False,
           "source": company.get("source", "")}
    emails = []
    for step in range(MAX_STEPS):
        if time.time() > deadline:
            out["error"] = "deadline"; break
        try:
            page.goto(url, wait_until="domcontentloaded", timeout=25000)
            page.wait_for_timeout(1200)
        except Exception as e:
            out["error"] = f"load failed: {str(e)[:60]}"; break
        text, links, found = snapshot(page)
        emails += found
        user = (f"Company: {company['name']}\nPage: {page.url}\nStep {step + 1}/{MAX_STEPS}\nTEXT: {text}\n"
                "LINKS:\n" + "\n".join(f"- {t} -> {h}" for t, h in links))
        res = chat_json(WRITE_MODEL, SYSTEM, user, timeout=240, retries=0, num_ctx=6144, temperature=0.1)
        if not res:                                  # model down: heuristic = first careers-looking link
            res = {"action": "goto", "url": links[0][1]} if links and CAREER_RX.search(links[0][0] + links[0][1]) and step < 2 else {"action": "done"}
        if res.get("action") == "goto" and res.get("url") and urlparse(res["url"]).scheme in ("http", "https") \
                and not any(b in res["url"] for b in SKIP_HOSTS) and res["url"] != page.url:
            url = res["url"]
            continue
        for p in res.get("postings") or []:
            if isinstance(p, dict) and p.get("title") and p.get("url"):
                out["postings"].append({"title": p["title"], "url": urljoin(page.url, p["url"]), "location": p.get("location", "")})
        sp = res.get("spontaneous") or {}
        if isinstance(sp, dict) and sp.get("type") in ("form", "email") and sp.get("target"):
            out["spontaneous"] = {"type": sp["type"], "target": sp["target"]}
        out["internship"] = bool(res.get("internship"))
        break
    if out["spontaneous"]["type"] == "none" and emails:
        good = [e for e in emails if re.match(r"(rh|hr|jobs|careers|recrut|talent|geral|info)", e.split("@")[0], re.I)]
        if good:
            out["spontaneous"] = {"type": "email", "target": good[0]}
    return out


def main():
    chunk_file, out_file, deadline, wid = sys.argv[1], sys.argv[2], float(sys.argv[3]), sys.argv[4]
    setup_logging()
    companies = json.loads(Path(chunk_file).read_text())
    from playwright.sync_api import sync_playwright
    prof = PIPE / "browser-profile" / f"discover-{wid}"
    prof.mkdir(parents=True, exist_ok=True)
    with sync_playwright() as p:
        ctx = p.chromium.launch_persistent_context(str(prof), headless=True)
        page = ctx.new_page()
        for c in companies:
            if time.time() > deadline:
                break
            r = research(page, c, deadline)
            with open(out_file, "a") as f:
                f.write(json.dumps(r, ensure_ascii=False) + "\n")
            log.info("discover[%s] %s -> %d postings, spontaneous=%s %s", wid, c["name"], len(r.get("postings", [])),
                     r.get("spontaneous", {}).get("type"), r.get("error", ""))
        ctx.close()


if __name__ == "__main__":
    main()
