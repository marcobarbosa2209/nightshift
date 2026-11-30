"""Discovery phase: build employer list, split into chunks of 10, run N parallel worker processes under a hard time budget.
Env: DISCOVER_MINUTES (default 45), DISCOVER_WORKERS (default 3). Results: discover/out/<date>.jsonl"""
import json
import os
import subprocess
import sys
import time

from common import PIPE, TODAY, log
from discover import companies

CHUNK = 10


def run(minutes=None, workers=None):
    minutes = float(minutes if minutes is not None else os.environ.get("DISCOVER_MINUTES", 45))
    workers = int(workers or os.environ.get("DISCOVER_WORKERS", 3))
    deadline = time.time() + minutes * 60
    lst = companies.build()
    out_file = PIPE / "discover" / "out" / f"{TODAY}.jsonl"
    chunks = [lst[i:i + CHUNK] for i in range(0, len(lst), CHUNK)]
    tmp = PIPE / "discover" / "out" / "chunks"
    tmp.mkdir(parents=True, exist_ok=True)
    log.info("discover: %d companies, %d chunks, %d workers, %.0f min budget", len(lst), len(chunks), workers, minutes)
    pending, running = list(enumerate(chunks)), []
    while (pending or running) and time.time() < deadline:
        while pending and len(running) < workers:
            i, ch = pending.pop(0)
            cf = tmp / f"{TODAY}-{i}.json"
            cf.write_text(json.dumps(ch, ensure_ascii=False))
            running.append(subprocess.Popen([sys.executable, "-m", "discover.worker", str(cf), str(out_file), str(deadline), str(i % workers)],
                                            cwd=str(PIPE)))
        running = [p for p in running if p.poll() is None]
        time.sleep(3)
    for p in running:       # hard budget: stop whoever is still going
        p.terminate()
    log.info("discover finished: %s", out_file)
    return out_file


def load_results(path=None):
    path = path or PIPE / "discover" / "out" / f"{TODAY}.jsonl"
    if not path.exists():
        return []
    return [json.loads(l) for l in path.read_text().splitlines() if l.strip()]


def as_jobs(results):
    from sources import make_job
    jobs = []
    for r in results:
        for p in r.get("postings", []):
            jobs.append(make_job("discover", r["company"], p["title"], p.get("location", ""), p["url"], ats="generic"))
        sp = r.get("spontaneous") or {}
        if sp.get("type") in ("form", "email"):
            j = make_job("spontaneous", r["company"], "Candidatura espontânea - Developer", "Portugal",
                         ("mailto:" + sp["target"]) if sp["type"] == "email" else sp["target"],
                         "Spontaneous application (found by discovery)", "email" if sp["type"] == "email" else "generic")
            if sp["type"] == "email":
                j["email"] = sp["target"]
            jobs.append(j)
    return jobs
