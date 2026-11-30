"""Resume tailoring. The model never writes LaTeX: it returns IDs of master bullets (plus optional light rewording
of those bullets). We assemble the .tex from the master, build a one-page PDF and run check_tailored.py.
One retry with the checker's complaints, then fall back to a plain master-based selection."""
import json
import re
import subprocess
import sys
from pathlib import Path

from common import STATE, MASTER_TEX, PROFILE_PATH, SCRIPTS, WRITE_MODEL, log
from llm import chat_json

NAME = "Marco Barbosa"


# ---------- master parsing ----------
def parse_master(text=None):
    text = text or MASTER_TEX.read_text()
    head, rest = text.split("\\section{", 1)
    rest = "\\section{" + rest
    body, _ = rest.rsplit("\\end{document}", 1)
    sections = {}
    for m in re.finditer(r"\\section\{([^}]*)\}(.*?)(?=\\section\{|\Z)", body, re.S):
        sections[m.group(1)] = m.group(2)
    return head, sections


ENTRY_RE = re.compile(r"(\\resume(?:Subheading|ProjectHeading)\{.*?)(?=\\resume(?:Subheading|ProjectHeading)\{|\Z)", re.S)
ITEM_RE = re.compile(r"\\resumeItem\{(.*)\}\s*$", re.M)


def parse_entries(section_text, prefix):
    entries = []
    for i, m in enumerate(ENTRY_RE.finditer(section_text), 1):
        raw = m.group(1)
        first_item = raw.find("\\resumeItemListStart")
        heading = raw[:first_item] if first_item >= 0 else raw
        bullets = ITEM_RE.findall(raw)
        entries.append({"id": f"{prefix}{i}", "heading": heading.rstrip() + "\n",
                        "bullets": [{"id": f"{prefix}{i}.{j}", "text": b} for j, b in enumerate(bullets, 1)]})
    return entries


def plain(t):
    return re.sub(r"\\([#&%_$])", r"\1", re.sub(r"\\textbf\{([^}]*)\}", r"\1", t)).replace("--", "-").replace("$\\cdot$", "·")


def tex_escape(t):
    t = re.sub(r"(?<!\\)([#&%_$])", r"\\\1", t)
    return t.replace("\u2013", "--").replace("\u2014", "--").replace("\u2019", "'")


def heading_label(h):
    parts = re.findall(r"\{([^{}]*)\}", h)
    return " | ".join(p for p in parts[:3] if p)


# ---------- assembling ----------
def render_entry(e, chosen):
    """chosen: list of (bullet_id, text)."""
    items = "".join(f"  \\resumeItem{{{t}}}\n" for _, t in chosen)
    return e["heading"] + "\\resumeItemListStart\n" + items + "\\resumeItemListEnd\n\n"


def assemble(head, sections, plan, parts):
    """plan: {'order': [...], 'experience': [(entry, [(bid,text)])], 'projects': [...]}"""
    out = [head, "\\section{Profile}" + sections["Profile"]]
    exp = "".join(render_entry(e, ch) for e, ch in plan["experience"])
    proj = "".join(render_entry(e, ch) for e, ch in plan["projects"])
    blocks = {"Experience": "\\section{Experience}\n\n" + exp, "Projects": "\\section{Projects}\n\n" + proj}
    order = plan["order"] if plan["order"] in (["Experience", "Projects"], ["Projects", "Experience"]) else ["Experience", "Projects"]
    out.append("\\section{Education}" + sections["Education"])
    for name in order:
        if (name == "Experience" and exp) or (name == "Projects" and proj):
            out.append(blocks[name])
    out.append("\\section{Skills}" + sections["Skills"])
    tex = "\n".join(out).rstrip() + "\n\n\\end{document}\n"
    # check_resume.py reads "\\color{accent}name@..." as "accentname@..."; a space keeps the address intact
    return re.sub(r"(\\color\{accent\})(?=[\w.]+@)", r"\1 ", tex)


def master_plan(parts, drop_projects=0, max_bullets=2):
    exp = [(e, [(b["id"], b["text"]) for b in e["bullets"]]) for e in parts["experience"]]
    projs = [(e, [(b["id"], b["text"]) for b in e["bullets"]]) for e in parts["projects"]]
    if drop_projects:
        projs = projs[:max(0, len(projs) - drop_projects)]
    return {"order": ["Experience", "Projects"], "experience": exp, "projects": projs}


def plan_from_model(res, parts):
    """Validate the model's answer against the master. Rewordings may not introduce new numbers."""
    by_entry = {e["id"]: e for e in parts["experience"] + parts["projects"]}
    by_bullet = {b["id"]: b for e in by_entry.values() for b in e["bullets"]}

    def build(key):
        out = []
        items = res.get(key, []) or []
        if not isinstance(items, list):
            return out
        for ent in items:
            # the model sometimes returns a bare id string instead of {"id": ..., "bullets": [...]}
            if isinstance(ent, str):
                ent = {"id": ent.strip()}
            if not isinstance(ent, dict):
                continue
            eid = ent.get("id")
            e = by_entry.get(eid) if isinstance(eid, str) else None
            if not e:
                continue
            chosen = []
            blist = ent.get("bullets", []) or []
            if not isinstance(blist, list):
                blist = []
            for b in blist:
                bid = b.get("id") if isinstance(b, dict) else b
                if not isinstance(bid, str):
                    continue
                src = by_bullet.get(bid)
                if not src or not bid.startswith(e["id"] + "."):
                    continue
                text = b.get("text") if isinstance(b, dict) else None
                if isinstance(text, str) and text.strip():
                    text = tex_escape(text.strip())
                    nums = set(re.findall(r"\d+(?:[.,]\d+)?", plain(text)))
                    allowed = set(re.findall(r"\d+(?:[.,]\d+)?", plain(" ".join(x["text"] for x in e["bullets"]))))
                    if not nums <= allowed or len(text) > 320:
                        text = None
                else:
                    text = None
                chosen.append((bid, text or src["text"]))
            if not chosen and not blist:
                # bare entry id (or no bullets listed): keep the master bullets for that entry
                chosen = [(bb["id"], bb["text"]) for bb in e["bullets"]]
            if chosen:
                out.append((e, chosen))
        return out

    if not isinstance(res, dict):
        return None
    order = res.get("section_order", ["Experience", "Projects"])
    plan = {"order": order if isinstance(order, list) else ["Experience", "Projects"], "experience": build("experience"),
            "projects": build("projects")}
    if not plan["experience"] and not plan["projects"]:
        return None
    return plan


SYSTEM = """You tailor a resume by SELECTING and lightly REWORDING bullets from a master resume. You cannot invent facts.
Reply with JSON only:
{"angle": "<what the posting values, <=25 words>",
 "section_order": ["Experience","Projects"] or ["Projects","Experience"],
 "experience": [{"id":"X1","bullets":[{"id":"X1.1","text":"<optional reworded bullet>"}]}],
 "projects":   [{"id":"P2","bullets":[{"id":"P2.1","text":"<optional>"}]}]}
Rules: use only entry/bullet IDs from the list; keep all experience entries; keep 3-5 of the most relevant projects,
most relevant first; keep 1-2 bullets per entry (all of them if the entry has only one or two). Rewording: lead with
the skill the posting names IF the bullet truly shows it; reuse only facts and numbers already in that entry; plain
text, no LaTeX; omit "text" to keep the bullet word for word. Never add tools or numbers that are not in the master."""


def master_listing(parts):
    lines = []
    for title, key in (("EXPERIENCE", "experience"), ("PROJECTS", "projects")):
        lines.append(title)
        for e in parts[key]:
            lines.append(f"[{e['id']}] {plain(heading_label(e['heading']))}")
            lines += [f"   {b['id']}: {plain(b['text'])}" for b in e["bullets"]]
    return "\n".join(lines)


def ask_model(job, parts, feedback=""):
    user = (f"POSTING\nTitle: {job['title']}\nCompany: {job['company']}\nLocation: {job.get('location', '')}\n"
            f"{job['description'][:5000]}\n\nMASTER\n{master_listing(parts)}\n")
    if feedback:
        user += f"\nPREVIOUS ATTEMPT PROBLEMS (fix them):\n{feedback}\n"
    return chat_json(WRITE_MODEL, SYSTEM, user, timeout=600, retries=1, temperature=0.3)


# ---------- build + check ----------
def checker_master():
    """A copy of the master with the same one-space fix (the checker misreads the master's coloured email link)."""
    p = STATE / "master-for-checks.tex"
    p.parent.mkdir(exist_ok=True)
    p.write_text(re.sub(r"(\\color\{accent\})(?=[\w.]+@)", r"\1 ", MASTER_TEX.read_text()))
    return p


def run_check(tex_path, out_pdf, posting_md):
    cmd = [sys.executable, str(SCRIPTS / "check_tailored.py"), str(tex_path), "--master", str(checker_master()),
           "--name", NAME, "--profile", str(PROFILE_PATH), "--out", str(out_pdf)]
    if posting_md and Path(posting_md).exists():
        cmd += ["--posting", str(posting_md)]
    r = subprocess.run(cmd, capture_output=True, text=True, cwd=str(Path(tex_path).parent))
    try:
        d = json.loads(r.stdout)
    except Exception:
        d = {"fix": [f"checker output unreadable: {(r.stdout or r.stderr)[:200]}"]}
    d["_code"] = r.returncode
    return d


def build_plan(head, sections, plan, parts, folder, company, posting_md):
    src = Path(folder) / "resume-src"
    src.mkdir(exist_ok=True)
    tex = src / "main.tex"
    out_pdf = Path(folder) / f"Marco_Barbosa_Resume_{re.sub(r'[^A-Za-z0-9]+', '', company)[:30] or 'Company'}.pdf"
    tex.write_text(assemble(head, sections, plan, parts))
    return run_check(tex, out_pdf, posting_md), out_pdf


def tailor(job, folder, posting_md=None):
    """Returns dict {ok, pdf, mode: 'tailored'|'fallback'|'failed', notes: [...]}."""
    text = MASTER_TEX.read_text()
    head, sections = parse_master(text)
    parts = {"experience": parse_entries(sections["Experience"], "X"), "projects": parse_entries(sections["Projects"], "P")}
    notes, feedback = [], ""

    for attempt in (1, 2):
        res = ask_model(job, parts, feedback)
        try:
            plan = plan_from_model(res, parts) if res else None
        except Exception as ex:                      # malformed model output must never crash the run
            log.warning("tailor: bad model output (%s); using master selection", ex)
            plan = None
        if not plan:
            notes.append(f"attempt {attempt}: model gave no usable plan")
            feedback = "Your last answer had no valid IDs. Use IDs exactly as listed."
            continue
        # one-page loop: trim the least relevant project (last) while the page overflows
        for _ in range(6):
            d, pdf = build_plan(head, sections, plan, parts, folder, job["company"], posting_md)
            if d.get("lines_over") and plan["projects"]:
                plan["projects"] = plan["projects"][:-1]
                continue
            break
        fix = d.get("fix") or []
        if not fix and pdf.exists():
            (Path(folder) / "changes.md").write_text(f"# Resume changes\n\nAngle: {res.get('angle', '')}\n\nReview items: {d.get('review')}\n")
            return {"ok": True, "pdf": str(pdf), "mode": "tailored", "notes": notes}
        notes.append(f"attempt {attempt} checker: {fix}")
        feedback = "; ".join(str(f) for f in fix)[:600]

    # fallback: master content with trailing projects dropped until it fits one page
    log.warning("tailor fallback for %s: %s", job["company"], notes)
    for drop in range(0, 8):
        d, pdf = build_plan(head, sections, master_plan(parts, drop), parts, folder, job["company"], posting_md)
        if not d.get("lines_over") and d.get("step") != "build" and pdf.exists():
            (Path(folder) / "changes.md").write_text("# Resume changes\n\nFallback: master content, trailing projects dropped to fit one page.\n")
            return {"ok": True, "pdf": str(pdf), "mode": "fallback", "notes": notes}
        if d.get("_code") in (1, 3):
            break
    return {"ok": False, "pdf": "", "mode": "failed", "notes": notes + [str(d.get("fix"))]}
