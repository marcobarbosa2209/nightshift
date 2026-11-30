#!/usr/bin/env python3
"""Overnight orchestrator.  Default is a DRY RUN (fills forms, never submits). Use --live to really apply.

  .venv/bin/python run_night.py --dry-run --limit 3
  .venv/bin/python run_night.py --live
"""
import argparse
import collections
import signal
import time
import traceback
from pathlib import Path

import requests

import common
import jobsdb
from common import APPS_DIR, PIPE, ROOT, STATE, TODAY, Seen, log, record_result, setup_logging
from sources import strip_html

ALL_SOURCES = ["ats", "itjobs", "composio", "discover"]


def store_discovery(rec, results):
    """discover/out results -> discovery table."""
    try:
        conn = jobsdb.get()
        for r in results:
            sp = r.get("spontaneous") or {}
            rt = sp.get("type") if sp.get("type") in ("email", "form") else ("posting" if r.get("postings") else "none")
            jobsdb.upsert_discovery(conn, r["company"], website=r.get("website"), summary=r.get("summary"),
                                    iefp=1 if "iefp" in (r.get("source") or "").lower() or r.get("internship") else 0, route_type=rt,
                                    route_target=sp.get("target") or (r["postings"][0]["url"] if r.get("postings") else None),
                                    postings=r.get("postings") or [], source=r.get("source"), run_id=rec.run_id)
    except Exception as e:
        log.warning("could not store discovery results: %s", e)


def gather(sources, prefilter, discover_minutes, rec):
    jobs = []
    names = [x for x in ("discover", "ats", "itjobs", "composio", "spontaneous") if x in sources]
    for i, name in enumerate(names):
        rec.progress("find", f"Fetching {name}", i, len(names))
        if name == "discover":
            from discover import run as disc
            if discover_minutes > 0:
                try:
                    disc.run(minutes=discover_minutes)
                except Exception as e:
                    log.error("discovery failed: %s", e)
            res = disc.load_results()
            store_discovery(rec, res)
            jobs += disc.as_jobs(res)
        elif name == "ats":
            from sources import ats
            jobs += ats.fetch_all(prefilter=prefilter)
        elif name == "itjobs":
            from sources import itjobs
            jobs += itjobs.fetch_all(prefilter=prefilter)
        elif name == "composio":
            from sources import composio_jobs
            jobs += composio_jobs.fetch_all(prefilter=prefilter)
        elif name == "spontaneous":
            from sources import spontaneous
            jobs += spontaneous.fetch_all()
    rec.progress("find", "Fetched", len(names), len(names))
    return jobs


def hydrate(job):
    """Make sure we have a description to screen against."""
    from sources import ats, composio_jobs
    if job["ats"] == "smartrecruiters":
        ats.fetch_details(job)
    elif job["source"] == "composio":
        composio_jobs.enrich(job)
    elif not job["description"] and job["url"].startswith("http"):
        try:
            r = requests.get(job["url"], headers={"User-Agent": "Mozilla/5.0"}, timeout=25)
            job["description"] = strip_html(r.text)[:8000]
        except Exception:
            pass
    return job


PT_PLACES = ("porto", "braga", "ermesinde", "valongo", "maia", "matosinhos", "gaia", "guimar", "barcelos", "vila do conde",
             "povoa", "póvoa", "santo tirso", "trofa", "portugal")
FIT_WORDS = ("junior", "júnior", "graduate", "intern", "trainee", "estágio", "estagio", "full-stack", "full stack", "fullstack",
             "software", "developer", "frontend", "front-end", "backend", "web", "engineer")


def candidate_rank(j):
    """Lower sorts first: Portugal/Porto-located postings, then remote, then the rest; then better title fit."""
    loc = (j.get("location") or "").lower()
    place = 0 if any(w in loc for w in PT_PLACES) else 1 if any(w in loc for w in ("remote", "remoto", "europe", "emea", "eu")) else 2
    title = (j.get("title") or "").lower()
    fit = -sum(1 for w in FIT_WORDS if w in title)
    return (place, fit)


def write_posting(job, folder):
    p = Path(folder) / "job-posting.md"
    p.write_text(f"# {job['title']} - {job['company']}\n- URL: {job['url']}\n- Location: {job['location']}\n"
                 f"- Source: {job['source']}\n- Posted: {job.get('posted', '')}\n\n## Description\n\n{job['description'][:12000]}\n")
    return p


def _stop(*_):
    raise jobsdb.Stopped()


def record_outcome(rec, j, folder, r, t, files, live, screen_reason, failed=False, tailor_failed=False):
    """Write the result of one accepted posting to the DB: application row (live) + questions/plan/email rows + events."""
    resume_name = Path(files.get("resume", "")).name if files.get("resume") else None
    letter_name = Path(files.get("cover", "")).name if files.get("cover") else None
    has_plan = bool(r.plan.get("fields") or r.plan.get("files"))
    ats = j.get("ats", "")
    if r.status == "submitted":
        status, kind, reason = "submitted", None, None
    elif r.status == "filled":
        status, kind, reason = "ready", None, r.reason
    elif r.status == "skipped":
        status, kind, reason = "skipped", None, r.reason
    else:
        status = "error" if tailor_failed else "needs_you"
        kind = "apply_by_hand" if (failed or tailor_failed) else jobsdb.classify_todo(r.reason, ats)
        reason = jobsdb.todo_reason_for(kind, r.reason, has_plan)
    if r.status == "submitted":
        rec.bump("emailed" if r.extra.get("status") == "sent" else "submitted")
        if r.extra.get("status") == "sent":
            rec.bump("submitted")
    elif status == "skipped":
        rec.bump("skipped")
    else:
        rec.bump("errors" if (failed or tailor_failed) else "queued")
    # events (buffered for live runs until the application row exists)
    if t.get("ok") or t.get("mode"):
        rec.job_event(j, "tailored", "Tailored resume", f"{t.get('mode', '')} · {resume_name or ''}".strip(" ·"))
    if has_plan or r.status == "filled":
        rec.job_event(j, "filled", "Form filled", f"{len(r.plan.get('fields', []))} fields, {len(r.plan.get('files', []))} files"
                      + (" (dry run, not submitted)" if r.status == "filled" else ""))
    if r.extra.get("status") == "sent":
        rec.job_event(j, "emailed", "Email sent", f"to {r.extra['to']}", {"subject": r.extra.get("subject")})
    elif r.extra.get("status") == "draft":
        rec.job_event(j, "queued", "Email drafted, waiting for you", f"to {r.extra['to']}")
    if r.status == "submitted":
        rec.job_event(j, "submitted", "Submitted", (r.confirmation or "")[:200])
    elif failed or tailor_failed:
        rec.job_event(j, "error", "Error", r.reason[:300])
    elif status == "needs_you":
        rec.job_event(j, "queued", f"Needs you · {kind}", r.reason[:300], {"todo_kind": kind})
    if not live:
        return None
    rel = None
    try:
        rel = str(Path(folder).relative_to(ROOT))
    except ValueError:
        rel = str(folder)
    f = jobsdb.job_fields(j, status, todo_kind=kind if kind else False, todo_reason=reason if (kind or status == "ready") else False,
                          next_step=r.todo or None, folder=rel, resume_file=resume_name, letter_file=letter_name,
                          notes=(r.confirmation or "")[:200] or None, screen_decision="accept", screen_reason=screen_reason,
                          apply_url=r.plan.get("url") or j.get("apply_url") or j["url"])
    aid = rec.app(**f)
    if not aid:
        return None
    rec.flush_job(j, aid)
    conn = rec.conn
    try:
        if kind == "question":
            jobsdb.add_questions(conn, aid, jobsdb.questions_from_plan(r.plan))
        if status in ("needs_you", "skipped") and has_plan:
            jobsdb.save_plan(conn, aid, r.plan["url"], {k: r.plan.get(k, []) for k in ("fields", "files", "checkboxes", "notes")})
        x = r.extra
        if x.get("to"):
            jobsdb.add_email(conn, x["to"], x.get("subject", ""), x.get("body", ""), x.get("status", "draft"), aid, x.get("company"),
                             x.get("language"), (lambda a: str(Path(a).relative_to(ROOT)) if a and str(a).startswith(str(ROOT)) else a)(x.get("attachment")),
                             x.get("error"))
    except Exception as e:
        log.warning("could not store questions/plan/email for %s: %s", j["company"], e)
    return aid


def main():
    ap = argparse.ArgumentParser()
    g = ap.add_mutually_exclusive_group()
    g.add_argument("--dry-run", action="store_true", default=True)
    g.add_argument("--live", action="store_true", help="really submit applications and write the tracker")
    ap.add_argument("--limit", type=int, default=25, help="max postings to prepare/apply to this run")
    ap.add_argument("--sources", default=",".join(ALL_SOURCES), help="comma list of: ats,itjobs,composio,discover,spontaneous")
    ap.add_argument("--discover-minutes", type=float, default=None, help="discovery budget (default: env DISCOVER_MINUTES, 0 in dry run)")
    ap.add_argument("--max-screen", type=int, default=200)
    ap.add_argument("--no-browser", action="store_true", help="skip the Playwright step (resume/letter only)")
    ap.add_argument("--only-url", help="process just this posting URL from the fetched sources")
    ap.add_argument("--trigger", choices=["schedule", "manual", "app"], default="manual", help="who started this run (recorded in the DB)")
    a = ap.parse_args()
    live = a.live
    setup_logging()
    log.info("=== run start: %s, limit=%s, sources=%s", "LIVE" if live else "DRY RUN", a.limit, a.sources)
    d_min = a.discover_minutes if a.discover_minutes is not None else (float(__import__("os").environ.get("DISCOVER_MINUTES", 45)) if live else 0)
    rec = jobsdb.Recorder("live" if live else "dry", a.trigger, a.sources, a.limit, d_min, a.only_url, f"pipeline/logs/{TODAY}.log")
    common.SOURCE_DETAIL.clear()
    common._source_hook = rec.set_sources
    signal.signal(signal.SIGTERM, _stop)
    signal.signal(signal.SIGINT, _stop)
    status, err, report = "succeeded", None, None
    try:
        report = execute(a, live, d_min, rec)
        if report == 1:
            status, err, report = "failed", "Ollama is not available", None
    except jobsdb.Stopped:
        status = "stopped"
        log.warning("run stopped by signal")
    except Exception:
        status, err = "failed", traceback.format_exc()[-1500:]
        log.exception("run failed")
    rec.finish(status, err, report)
    try:
        if live and status != "failed":
            n, _ = jobsdb.export_xlsx(rec.conn or jobsdb.get())
            log.info("tracker.xlsx regenerated from the database (%d rows)", n)
        import health
        health.write(rec.conn or jobsdb.get())
    except Exception as e:
        log.warning("post-run export/health failed: %s", e)
    log.info("=== run end (%s)", status)
    return 0 if status != "failed" else 1


def execute(a, live, d_min, rec):
    out_base = APPS_DIR if live else PIPE / "dry-run"
    results_file = STATE / f"results-{TODAY}{'' if live else '-dryrun'}.jsonl"
    results_file.parent.mkdir(exist_ok=True)
    if not live and results_file.exists():
        results_file.unlink()          # a dry run starts a fresh dry-run report
    try:
        import health
        health.write(rec.conn)
        n = jobsdb.apply_standard_answers(rec.conn)
        if n:
            log.info("copied %d standard answer(s) into profile.json", n)
    except Exception as e:
        log.warning("start-of-run health/standard answers failed: %s", e)

    from llm import ensure_ollama
    if not ensure_ollama():
        log.error("Ollama is not available; aborting")
        return 1
    import screen
    import tailor
    import letter
    import email_apply
    import apply as applymod
    from prefill import plans as prefill_plans

    sources = [s.strip() for s in a.sources.split(",") if s.strip()]
    jobs = gather(sources, screen.prefilter, d_min, rec)
    seen = Seen()
    uniq, drops = [], collections.Counter()
    batch = set()
    for j in jobs:
        key = common.norm_url(j["url"])
        r = screen.reject_reason(j)
        if r:
            drops[r.split(" (")[0]] += 1
        elif (seen.has(j) and not a.only_url) or key in batch:   # --only-url names one posting explicitly, so it bypasses "seen"
            drops["already seen/in tracker"] += 1
        elif a.only_url and common.norm_url(a.only_url) != key:
            continue
        else:
            batch.add(key)
            uniq.append(j)
    uniq.sort(key=candidate_rank)
    log.info("candidates: %d fetched, %d new after rules+dedupe; dropped: %s", len(jobs), len(uniq), dict(drops))
    record_result(results_file, {"kind": "counts", "fetched": len(jobs), "new": len(uniq), "dropped": dict(drops)})
    rec.set_counts(fetched=len(jobs), new=len(uniq), dropped=dict(drops))
    rec.event("note", "Candidates found", f"{len(jobs)} fetched, {len(uniq)} new after rules and dedupe", data={"dropped": dict(drops)})

    accepted, screened = [], 0
    screen_reasons = {}
    rules = common.load_rules()
    per_company = collections.Counter()
    total_screen = min(len(uniq), a.max_screen)
    cap = rules.get("max_applications_per_company_per_run", 1)

    def run_level_skip(j, reason):
        rec.event("skipped", f"Skipped · {j['company']} · {j['title']}"[:200], reason, None, {"url": j["url"]})
        record_result(results_file, {"kind": "skipped", "company": j["company"], "role": j["title"], "reason": reason, "url": j["url"]})

    for j in uniq:
        if len(accepted) >= a.limit or screened >= a.max_screen:
            break
        if per_company[common.norm(j["company"])] >= cap:
            run_level_skip(j, "only 1 application per company per run (a better-fitting posting was taken)")
            continue
        screened += 1
        rec.bump("screened")
        rec.progress("screen", "Screening postings", screened, total_screen, f"{j['company']} - {j['title']}")
        hydrate(j)
        ok, reason = screen.screen(j)
        board = jobsdb.BOARDS.get(j.get("ats", "")) or jobsdb.board_from_url(j.get("apply_url") or j["url"]) or j.get("source")
        rec.job_event(j, "found", f"Found · {board}", j.get("location"), {"source": j.get("source"), "board": board, "url": j["url"]})
        if not ok:
            log.info("SKIP %s - %s: %s", j["company"], j["title"], reason)
            record_result(results_file, {"kind": "skipped", "company": j["company"], "role": j["title"], "reason": reason, "url": j["url"]})
            rec.job_event(j, "skipped", "Screened · skipped", reason)
            rec.bump("skipped")
            if live:
                aid = rec.app(**jobsdb.job_fields(j, "skipped", screen_decision="skip", screen_reason=reason, next_step=reason, todo_kind=False))
                if aid:
                    rec.flush_job(j, aid)
                seen.add(j, "skipped")
            continue
        blocked = common.limit_block(j["company"], j.get("description", ""))
        if blocked:
            rec.buf.pop(j["url"], None)
            run_level_skip(j, blocked)
            log.info("SKIP %s - %s: %s", j["company"], j["title"], blocked)
            continue
        if per_company[common.norm(j["company"])] >= cap:
            rec.buf.pop(j["url"], None)
            run_level_skip(j, "only 1 application per company per run (a better-fitting posting was taken)")
            log.info("SKIP %s - %s: already accepted another posting at this company this run", j["company"], j["title"])
            continue
        per_company[common.norm(j["company"])] += 1
        log.info("ACCEPT %s - %s (%s)", j["company"], j["title"], reason)
        rec.job_event(j, "screened", "Screened · accepted", reason)
        rec.bump("accepted")
        screen_reasons[j["url"]] = reason
        accepted.append(j)

    ctx_mgr = None
    ctx = None
    try:
        for n, j in enumerate(accepted):
            cur = f"{j['company']} - {j['title']}"
            rec.progress("tailor", "Tailoring resume and letter", n, len(accepted), cur)
            folder = common.job_folder(j, out_base)
            posting_md = write_posting(j, folder)
            entry = {"company": j["company"], "role": j["title"], "url": j["url"], "folder": str(folder)}
            t, files = {}, {}
            failed = tailor_failed = False
            try:
                t = tailor.tailor(j, folder, posting_md)
                if not t["ok"]:
                    tailor_failed = True
                    raise RuntimeError("resume build failed")
                lt = letter.write_letter(j, folder, t["pdf"], posting_md)
                files = {"resume": t["pdf"], "cover": lt.get("pdf", "")}
                if j["ats"] == "email" or j["url"].startswith("mailto:"):
                    rec.progress("email", "Preparing email", n, len(accepted), cur)
                    r = email_apply.prepare_email(j, folder, files, live=live)
                elif applymod.never_automate(j["apply_url"]):
                    from apply.base import Result
                    r = Result("queued", "Indeed/LinkedIn posting, never automated", f"Open {j['url']} and apply on the company site or by hand")
                elif a.no_browser:
                    from apply.base import Result
                    r = Result("filled", "browser step skipped (--no-browser)")
                else:
                    rec.progress("apply", "Filling the application form", n, len(accepted), cur)
                    if ctx is None:
                        ctx_mgr = applymod.browser_context()
                        ctx = ctx_mgr.__enter__()
                    r = applymod.pick_applier(j).apply(ctx, j, files, live, folder)
            except jobsdb.Stopped:
                raise
            except Exception as e:
                log.exception("failed on %s", j["company"])
                from apply.base import Result
                failed = True
                r = Result("queued", f"pipeline error: {str(e)[:100]}", "Apply by hand")
            entry.update({"status": r.status, "reason": r.reason, "todo": r.todo, "confirmation": r.confirmation, "mode": t.get("mode", "")})
            log.info("RESULT %s - %s: %s %s", j["company"], j["title"], r.status, r.reason)
            if r.status in ("queued", "skipped") and (r.plan.get("fields") or r.plan.get("files")):
                prefill_plans.add_plan(r.plan, j, folder, r.reason, dry=not live)
                entry["plan_url"] = r.plan["url"]
            record_outcome(rec, j, folder, r, t, files, live, screen_reasons.get(j["url"]), failed, tailor_failed)
            if live:
                seen.add(j, r.status)
            record_result(results_file, {"kind": r.status, **entry})
            rec.progress("apply", "Done with posting", n + 1, len(accepted), cur)
    finally:
        if ctx_mgr:
            try:
                ctx_mgr.__exit__(None, None, None)
            except Exception:
                pass
        if live:
            seen.save()
    rp = None
    try:
        import morning_report
        rec.progress("gmail", "Checking Gmail replies")
        rp = morning_report.build(dry=not live, rec=rec)
        rec.progress("report", "Building the morning report")
        if live:
            morning_report.send_report(rp, rec=rec)
    except jobsdb.Stopped:
        raise
    except Exception as e:
        log.error("morning report failed: %s", e)
    rec.progress("report", "Finished", 1, 1)
    return rp


if __name__ == "__main__":
    raise SystemExit(main())
