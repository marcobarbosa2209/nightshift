"""Applier selection + persistent browser context (pipeline/browser-profile)."""
import os
from contextlib import contextmanager
from pathlib import Path
from urllib.parse import urlparse

from common import PIPE
from apply.ashby import Ashby
from apply.generic import Generic
from apply.greenhouse import Greenhouse
from apply.lever import Lever
from apply.smartrecruiters import SmartRecruiters
from apply.workable import Workable

HOSTS = [("greenhouse.io", Greenhouse), ("lever.co", Lever), ("ashbyhq.com", Ashby),
         ("smartrecruiters.com", SmartRecruiters), ("workable.com", Workable)]
NEVER = ("linkedin.com", "indeed.com")


def never_automate(url):
    return any(h in urlparse(url).netloc.lower() for h in NEVER)


def pick_applier(job):
    host = urlparse(job["apply_url"]).netloc.lower()
    for h, cls in HOSTS:
        if h in host:
            return cls()
    return Generic()


@contextmanager
def browser_context(headless=None):
    from playwright.sync_api import sync_playwright
    if headless is None:
        headless = os.environ.get("HEADLESS", "1") != "0"
    prof = PIPE / "browser-profile"
    prof.mkdir(exist_ok=True)
    with sync_playwright() as p:
        kw = dict(user_data_dir=str(prof), headless=headless, viewport={"width": 1280, "height": 1000})
        try:
            ctx = p.chromium.launch_persistent_context(channel="chrome", **kw)   # real Chrome if installed
        except Exception:
            ctx = p.chromium.launch_persistent_context(**kw)                      # bundled Chromium fallback
        try:
            yield ctx
        finally:
            ctx.close()
