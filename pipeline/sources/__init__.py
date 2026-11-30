"""Job sources. Each returns a list of job dicts:
{source, company, title, location, url, apply_url, description, ats, posted}"""
import re
import html


def strip_html(s):
    s = html.unescape(s or "")
    s = re.sub(r"<\s*(br|/p|/li|/h\d)\s*/?>", "\n", s, flags=re.I)
    s = re.sub(r"<[^>]+>", " ", s)
    return re.sub(r"[ \t]+", " ", re.sub(r"\n\s*\n+", "\n\n", s)).strip()


def make_job(source, company, title, location, url, description="", ats="", apply_url=None, posted=""):
    return {"source": source, "company": company, "title": (title or "").strip(), "location": location or "",
            "url": url, "apply_url": apply_url or url, "description": description or "", "ats": ats, "posted": posted}
