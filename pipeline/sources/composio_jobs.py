"""Composio REST: job search through RapidAPI tools (JOB_SEARCH_JOBS_*). Skips gracefully without a key or connection.
Main source A = JOB_SEARCH_JOBS_SEARCH_API_SEARCH_JOBS (100 req/month), at most composio.max_calls_per_night calls a night.
Fallback B = JOB_SEARCH_JOBS_API_INDEED_SEARCH_JOBS (50 req/month), max 1 call, only when A failed.
LinkedIn-sourced results are always dropped. Postings whose only URL is indeed.com are marked ats="indeed_only"
(morning list, never automated). The company's own page (job_url_direct / applyUrl) is preferred as the apply URL."""
import json
import os
from urllib.parse import urlparse

from common import STATE, TODAY, add_source_detail, load_rules, log
from sources import make_job, strip_html

SEARCH_A = "JOB_SEARCH_JOBS_SEARCH_API_SEARCH_JOBS"
SEARCH_B = "JOB_SEARCH_JOBS_API_INDEED_SEARCH_JOBS"
SEARCH = SEARCH_A
DETAIL = "JOB_SEARCH_JOBS_API_INDEED_GET_JOB"
QUOTA_FILE = STATE / "composio_quota.json"
DEFAULTS = {"max_calls_per_night": 3, "fallback_max_calls": 1, "min_quota_remaining": 5, "results_wanted": 200,
            "hours_old": 48, "site_name": ["indeed", "glassdoor", "google"],
            "searches": [{"search_term": "software developer OR programador OR estágio", "location": "Porto, Portugal", "is_remote": False}]}


def _exec_full(cc, slug, args):
    """MULTI_EXECUTE returns only a truncated 'data_preview' for big results, so run the tool inside the
    remote workbench and ship the full payload back as zlib+base64 between markers."""
    import base64
    import re
    import zlib
    code = ("import json, zlib, base64\n"
            f"res, err = run_composio_tool({slug!r}, json.loads({json.dumps(json.dumps(args))}))\n"
            "if err:\n"
            "    print('ERR<<' + str(err)[:400] + '>>ERR')\n"
            "else:\n"
            "    d = res.get('data', res) if isinstance(res, dict) else res\n"
            "    for j in (((d or {}).get('result') or {}).get('jobs') or []):\n"
            "        if isinstance(j, dict) and isinstance(j.get('description'), str):\n"
            "            j['description'] = j['description'][:6000]\n"
            "    b = base64.b64encode(zlib.compress(json.dumps(d, default=str).encode(), 9)).decode()\n"
            "    print('PAYLOAD<<' + b + '>>PAYLOAD')\n")
    r = cc.workbench(code, "job search")
    out = (r.get("data") or {}).get("stdout") or ""
    m = re.search(r"ERR<<(.*?)>>ERR", out, re.S)
    if m:
        raise cc.ComposioError(m.group(1))
    m = re.search(r"PAYLOAD<<(.*?)>>PAYLOAD", out, re.S)
    if not m:
        raise cc.ComposioError("workbench gave no payload: " + (out or str(r))[-300:])
    return json.loads(zlib.decompress(base64.b64decode(m.group(1))))


def _exec(slug, args):
    """Run a job_search tool through the Composio MCP client (consumer 'ck_' key)."""
    import composio_client as cc
    try:
        return _exec_full(cc, slug, args)
    except PermissionError:
        raise
    except cc.ComposioError as e:
        msg = str(e)
        if "No active connection" in msg or "not connected" in msg.lower():
            raise PermissionError("Composio job_search toolkit is not connected (connect it at connect.composio.dev)")
        raise RuntimeError(msg[:200])


def _find_key(d, key):
    """Depth-first search for a key (the wrapper depth varies)."""
    if isinstance(d, dict):
        if key in d:
            return d[key]
        for v in d.values():
            r = _find_key(v, key)
            if r is not None:
                return r
    return None


def _pick(d, *names, default=""):
    for n in names:
        if d.get(n):
            return d[n]
    return default


def _host(u):
    try:
        return urlparse(u).netloc.lower()
    except Exception:
        return ""


def _bad_host(u, *hosts):
    return any(h in _host(u) for h in hosts)


def _is_linkedin(item):
    if "linkedin" in str(item.get("site", "")).lower():
        return True
    return any("linkedin." in str(item.get(k) or "").lower() for k in ("job_url", "job_url_direct", "applyUrl"))


def _load_quota():
    try:
        return json.loads(QUOTA_FILE.read_text())
    except Exception:
        return {}


def _save_quota(slug, remaining):
    q = _load_quota()
    q[slug] = {"remaining": remaining, "date": TODAY}
    try:
        STATE.mkdir(exist_ok=True)
        QUOTA_FILE.write_text(json.dumps(q))
    except Exception:
        pass
    try:
        import jobsdb
        jobsdb.set_kv(jobsdb.get(), "composio.quota", jobsdb.quota_snapshot())
    except Exception:
        pass


def _quota_low(slug, min_rem):
    e = _load_quota().get(slug) or {}
    rem = e.get("remaining")
    # the stored value is from this month's last call; quotas reset monthly
    return isinstance(rem, int) and rem < min_rem and str(e.get("date", ""))[:7] == TODAY[:7]


def _call(slug, args, min_rem):
    """One billable call. Returns (payload, remaining). Records quota; raises on failure."""
    data = _exec(slug, args)
    try:
        STATE.mkdir(exist_ok=True)
        (STATE / "composio_last_response.json").write_text(json.dumps(data, ensure_ascii=False, default=str)[:400000])
    except Exception:
        pass
    q = _find_key(data, "quota")
    rem = _find_key((q.get("requests") if isinstance(q, dict) else None) or q, "remaining") if q else None
    rem = rem if isinstance(rem, int) else None
    if rem is not None:
        _save_quota(slug, rem)
        log.info("composio: %s quota remaining %s", slug, rem)
        if rem < min_rem:
            log.warning("composio: %s quota remaining %s < %s, no more calls this month", slug, rem, min_rem)
    return data, rem


def _a_job(it, loc):
    direct = str(it.get("job_url_direct") or "")
    board = str(it.get("job_url") or "")
    own = direct if direct.startswith("http") and not _bad_host(direct, "indeed.", "linkedin.") else ""
    url = own or board or direct
    if not (url and it.get("title")):
        return None
    ats = "" if own else ("indeed_only" if (_bad_host(url, "indeed.") or str(it.get("site", "")).lower() == "indeed") else "")
    loc_s = str(it.get("location") or loc)
    if it.get("is_remote") and "remot" not in loc_s.lower():
        loc_s += " (remote)"
    j = make_job("composio", str(it.get("company") or ""), it["title"], loc_s, url,
                 strip_html(str(it.get("description") or "")), ats, posted=str(it.get("date_posted") or "")[:10])
    j["board_url"] = board
    j["board"] = str(it.get("site") or "")
    j["company_url"] = str(it.get("company_url_direct") or it.get("company_url") or "")
    return j


def _b_job(it, loc):
    url = str(it.get("applyUrl") or "")
    title = it.get("title") or it.get("jobTitle") or ""
    if not (url and title):
        return None
    comp = it.get("company")
    comp = comp.get("name", "") if isinstance(comp, dict) else str(comp or "")
    ts = it.get("datePublishedTimestamp")
    posted = ""
    if isinstance(ts, (int, float)) and ts:
        import datetime as dt
        posted = dt.datetime.fromtimestamp(ts / 1000 if ts > 1e11 else ts, dt.timezone.utc).strftime("%Y-%m-%d")
    ats = "indeed_only" if _bad_host(url, "indeed.") else ""
    j = make_job("composio", comp, title, str(it.get("location") or loc), url,
                 strip_html(str(it.get("description") or "")), ats, posted=posted)
    return j


def _collect(items, conv, loc, prefilter):
    out, dropped = [], 0
    for it in items or []:
        if not isinstance(it, dict) or _is_linkedin(it):
            dropped += 1
            continue
        j = conv(it, loc)
        if j and (not prefilter or prefilter(j)):
            out.append(j)
    return out


def fetch_all(prefilter=None, **_):
    if not os.environ.get("COMPOSIO_API_KEY", "").strip():
        log.info("composio: COMPOSIO_API_KEY empty, skipping this source")
        return []
    cfg = {**DEFAULTS, **(load_rules().get("composio") or {})}
    max_a = int(os.environ.get("COMPOSIO_MAX_CALLS") or cfg["max_calls_per_night"])
    min_rem = cfg["min_quota_remaining"]
    jobs, a_calls, a_ok = [], 0, 0
    for s in cfg["searches"]:
        if a_calls >= max_a:
            break
        if _quota_low(SEARCH_A, min_rem):
            log.warning("composio: tool A quota below %s, skipping", min_rem)
            break
        args = {"search_term": s["search_term"], "location": s["location"], "site_name": list(cfg["site_name"]),
                "country_indeed": "Portugal", "results_wanted": cfg["results_wanted"], "hours_old": cfg["hours_old"],
                "is_remote": bool(s.get("is_remote", False))}
        if s.get("job_type"):
            args["job_type"] = s["job_type"]
        args["site_name"] = [x for x in args["site_name"] if x.lower() != "linkedin"]
        a_calls += 1
        try:
            data, rem = _call(SEARCH_A, args, min_rem)
        except PermissionError as e:
            log.warning("composio: %s; skipping source", e)
            return jobs
        except Exception as e:
            log.warning("composio search A %s failed: %s", s["location"], e)
            continue
        a_ok += 1
        raw = _find_key(data, "jobs")
        got = _collect(raw, _a_job, s["location"], prefilter)
        log.info("composio A %s: %d raw results, %d usable postings", s["location"], len(raw or []), len(got))
        add_source_detail("composio", f"Indeed+Glassdoor+Google/{s['location']}", len(raw or []), len(got))
        if not raw:
            log.warning("composio A %s: no jobs list found; top-level keys: %s", s["location"],
                        list(data)[:8] if isinstance(data, dict) else type(data).__name__)
        jobs += got
        if rem is not None and rem < min_rem:
            break
    if a_ok == 0 and cfg["fallback_max_calls"] > 0 and not _quota_low(SEARCH_B, min_rem):
        s = cfg["searches"][0]
        loc = s["location"].split(",")[0]
        log.info("composio: tool A gave nothing, using fallback tool B (1 call)")
        try:
            data, _rem = _call(SEARCH_B, {"query": "software developer", "location": loc, "country_code": "PT", "sort_type": "date"}, min_rem)
            got = _collect(_find_list_of_dicts(data), _b_job, loc, prefilter)
            log.info("composio B %s: %d usable postings", loc, len(got))
            add_source_detail("composio", f"Indeed/{loc}", len(got), len(got))
            jobs += got
        except Exception as e:
            log.warning("composio fallback B failed: %s", e)
    log.info("composio: %d candidate postings (%d indeed_only)", len(jobs), sum(j["ats"] == "indeed_only" for j in jobs))
    return jobs


def _find_list_of_dicts(d):
    if isinstance(d, list):
        return d if d and isinstance(d[0], dict) else []
    if isinstance(d, dict):
        for v in d.values():
            r = _find_list_of_dicts(v)
            if r:
                return r
    return []


def enrich(job):
    """Search results already carry the full description; no extra (quota-costing) call."""
    return job
