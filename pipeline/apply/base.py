"""Playwright form filler shared by all site adapters.

Rules baked in: answers only from profile.json (and savedAnswers); unknown required question -> small LLM maps it to a
saved answer, low confidence -> stop and queue; CAPTCHA / human check / sign-in -> never touch, queue with the URL;
submit only when `live` is True and nothing is left unresolved."""
import re
import time
from dataclasses import dataclass, field
from pathlib import Path

from common import limit_block, skills_inventory, SCREEN_MODEL, load_profile, log, norm
from llm import chat_json

PROFILE = load_profile()
MIN_CONF = 0.75

# ---------------- page inspection (runs in the browser) ----------------
FIELDS_JS = r"""
() => {
  const vis = el => { const r = el.getBoundingClientRect(), s = getComputedStyle(el);
    return r.width > 0 && r.height > 0 && s.visibility !== 'hidden' && s.display !== 'none'; };
  const txt = el => (el && el.innerText || el && el.textContent || '').replace(/\s+/g, ' ').trim();
  const labelOf = el => {
    if (el.getAttribute('aria-label')) return el.getAttribute('aria-label');
    const lb = el.getAttribute('aria-labelledby');
    if (lb) { const t = lb.split(' ').map(i => txt(document.getElementById(i))).join(' ').trim(); if (t) return t; }
    if (el.id) { const l = el.getRootNode().querySelector('label[for="' + CSS.escape(el.id) + '"]'); if (l) return txt(l); }
    const wrap = el.closest('label'); if (wrap) return txt(wrap);
    const fs = el.closest('fieldset'); if (fs && fs.querySelector('legend')) return txt(fs.querySelector('legend'));
    let p = el.parentElement;
    for (let i = 0; i < 4 && p; i++, p = p.parentElement) {
      const l = p.querySelector('label, legend, [class*="label" i]'); if (l && !l.contains(el) && txt(l)) return txt(l);
    }
    return el.getAttribute('placeholder') || el.name || '';
  };
  const out = []; let n = 0;
  const deep = (root, sel) => { let r = [...root.querySelectorAll(sel)];
    for (const h of root.querySelectorAll('*')) if (h.shadowRoot) r = r.concat(deep(h.shadowRoot, sel)); return r; };
  for (const el of deep(document, 'input, textarea, select')) {
    const type = (el.type || el.tagName).toLowerCase();
    if (['hidden', 'submit', 'button', 'image', 'reset'].includes(type)) continue;
    if (type !== 'file' && !vis(el)) continue;
    if (el.closest('[class*="recaptcha" i], [id*="recaptcha" i], [class*="hcaptcha" i]')) continue;
    el.setAttribute('data-pl', String(n));
    const o = { idx: n++, tag: el.tagName.toLowerCase(), type, id: el.id || '', name: el.name || '',
      label: labelOf(el).slice(0, 300), required: el.required || el.getAttribute('aria-required') === 'true' || /\*/.test(labelOf(el)),
      inAutofill: !!el.closest('[class*="autofill" i]'), role: el.getAttribute('role') || '', value: el.value || '', checked: !!el.checked, group: (type === 'radio') ? el.name : '' };
    if (el.tagName === 'SELECT') o.options = [...el.options].map(x => txt(x)).filter(Boolean);
    if (type === 'radio' || type === 'checkbox') { const l = el.closest('label') || (el.id && document.querySelector('label[for="' + CSS.escape(el.id) + '"]')); o.optionLabel = l ? txt(l) : ''; }
    out.push(o);
  }
  return out;
}
"""

BLOCKER_JS = r"""
() => {
  const vis = el => { const r = el.getBoundingClientRect(), s = getComputedStyle(el);
    return r.width > 0 && r.height > 0 && s.visibility !== 'hidden' && s.display !== 'none'; };
  const body = (document.body.innerText || '').toLowerCase();
  let captcha = '';
  for (const f of document.querySelectorAll('iframe')) {
    const src = (f.src || '').toLowerCase(), r = f.getBoundingClientRect();
    if (!vis(f)) continue;
    if (/turnstile|challenges\.cloudflare/.test(src)) captcha = 'Cloudflare check';
    else if (/recaptcha/.test(src) && !/size=invisible/.test(src) && (/bframe/.test(src) || (r.width >= 250 && r.height >= 60 && getComputedStyle(f).position !== 'fixed'))) captcha = 'reCAPTCHA';
    else if (/hcaptcha/.test(src) && !/invisible/.test(src) && r.width >= 250 && r.height >= 50) captcha = 'hCaptcha';
  }
  if (!captcha && (document.querySelector('iframe[src*="captcha-delivery"]') || /access is temporarily restricted|unusual activity from your device/.test(body))) captcha = 'bot protection (DataDome)';
  if (!captcha && /verify you are human|i'm not a robot|i am not a robot|human verification|are you a human|confirm you are human/.test(body)) captcha = 'human check';
  const pw = [...document.querySelectorAll('input[type=password]')].some(vis);
  const signin = pw || /(sign|log) ?in to (apply|continue)|create an account to apply|register to apply|please (sign|log) in/.test(body);
  return { captcha, signin };
}
"""


# Shared helpers injected into the page by the choice / audit scripts below.
HELPERS_JS = r"""
const vis = el => { const r = el.getBoundingClientRect(), s = getComputedStyle(el);
  return r.width > 0 && r.height > 0 && s.visibility !== 'hidden' && s.display !== 'none'; };
const txt = el => (el && (el.innerText || el.textContent) || '').replace(/\s+/g, ' ').replace(/ /g, ' ').trim();
const isReqHeading = h => !!h && (/required/i.test(h.className || '') || /\*/.test(txt(h)) || !!h.querySelector('[class*="required" i]'));
// the question heading of a control group: nearest label/legend/title that is not one of the options
const headingOf = (box, optIds) => {
  let p = box;
  for (let i = 0; i < 5 && p; i++, p = p.parentElement) {
    for (const l of p.querySelectorAll('label, legend, [class*="question-title" i], [class*="label" i]')) {
      if (!txt(l)) continue;
      if (l.querySelector('input, button')) continue;
      const f = l.getAttribute('for') || '';
      if (optIds.has(f)) continue;
      if (/option/i.test(l.className || '')) continue;
      if (box.contains(l) && l.tagName !== 'LEGEND' && !/title|heading/i.test(l.className || '') && l.closest('fieldset') !== p) continue;
      return l;
    }
  }
  return null;
};
"""

CHOICES_JS = r"""
() => {
  """ + HELPERS_JS + r"""
  const out = []; let n = 0;
  // radio groups (inputs may be visually hidden behind a custom circle, so visibility is not required)
  const groups = {};
  for (const r of document.querySelectorAll('input[type=radio]')) {
    if (r.closest('[class*="recaptcha" i], [id*="recaptcha" i]')) continue;
    (groups[r.name || r.id] = groups[r.name || r.id] || []).push(r);
  }
  for (const [name, radios] of Object.entries(groups)) {
    const ids = new Set(radios.map(r => r.id));
    const box = radios[0].closest('fieldset, [role="radiogroup"]') || radios[0].parentElement.parentElement;
    const h = headingOf(box, ids);
    const opts = radios.map(r => { const l = r.id && document.querySelector('label[for="' + CSS.escape(r.id) + '"]') || r.closest('label');
      return { id: r.id, text: txt(l) || r.value || '' }; });
    const sel = radios.find(r => r.checked);
    out.push({ kind: 'radio', idx: n++, label: txt(h) || name, required: radios.some(r => r.required || r.getAttribute('aria-required') === 'true') || isReqHeading(h) || box.getAttribute('aria-required') === 'true',
      options: opts.map(o => o.text), ids: opts.map(o => o.id), selected: sel ? (opts[radios.indexOf(sel)].text || 'checked') : '' });
  }
  // button groups: Yes/No (Ashby) and similar. A container with >=2 child buttons that expose aria-pressed/aria-checked.
  const seen = new Set();
  for (const b of document.querySelectorAll('button[aria-pressed], [role=radio][aria-checked], button[role=radio]')) {
    const box = b.parentElement; if (!box || seen.has(box)) continue; seen.add(box);
    const btns = [...box.children].filter(c => c.matches('button, [role=radio]') && (c.hasAttribute('aria-pressed') || c.hasAttribute('aria-checked')));
    if (btns.length < 2 || !vis(box)) continue;
    box.setAttribute('data-cg', String(n));
    const h = headingOf(box, new Set());
    const on = c => c.getAttribute('aria-pressed') === 'true' || c.getAttribute('aria-checked') === 'true' || /(^|[\s_-])(selected|active|checked)([\s_-]|$)/i.test(c.className || '');
    const sel = btns.find(on);
    const hid = box.querySelector('input[type=checkbox]');
    out.push({ kind: 'buttons', idx: n++, label: txt(h) || '', required: isReqHeading(h) || btns.some(c => c.getAttribute('aria-required') === 'true') || box.getAttribute('aria-required') === 'true',
      options: btns.map(txt), selected: sel ? txt(sel) : '', hasHiddenCheckbox: !!hid });
  }
  return out;
}
"""

# Pre-submit audit: every REQUIRED control that is still unanswered. Never clicks anything.
AUDIT_JS = r"""
() => {
  """ + HELPERS_JS + r"""
  const missing = []; const add = (label, kind) => { label = (label || '').replace(/\s*\*\s*$/, '').trim() || '(unlabelled ' + kind + ')'; if (!missing.some(m => m.label === label)) missing.push({ label, kind }); };
  const labelOf = el => { const id = el.id; let l = id && document.querySelector('label[for="' + CSS.escape(id) + '"]');
    return l || el.closest('label') || headingOf(el.parentElement || el, new Set([id])); };
  const done = new Set();
  // radio groups
  const groups = {};
  for (const r of document.querySelectorAll('input[type=radio]')) { if (r.closest('[class*="recaptcha" i]')) continue; (groups[r.name || r.id] = groups[r.name || r.id] || []).push(r); }
  for (const radios of Object.values(groups)) {
    const ids = new Set(radios.map(r => r.id));
    const box = radios[0].closest('fieldset, [role="radiogroup"]') || radios[0].parentElement.parentElement;
    const h = headingOf(box, ids);
    const req = radios.some(r => r.required || r.getAttribute('aria-required') === 'true') || isReqHeading(h) || box.getAttribute('aria-required') === 'true';
    if (req && !radios.some(r => r.checked)) add(txt(h) || radios[0].name, 'radio group');
    radios.forEach(r => done.add(r));
  }
  // button groups (Yes/No)
  const seen = new Set();
  for (const b of document.querySelectorAll('button[aria-pressed], [role=radio][aria-checked], button[role=radio]')) {
    const box = b.parentElement; if (!box || seen.has(box)) continue; seen.add(box);
    const btns = [...box.children].filter(c => c.matches('button, [role=radio]') && (c.hasAttribute('aria-pressed') || c.hasAttribute('aria-checked')));
    if (btns.length < 2 || !vis(box)) continue;
    const h = headingOf(box, new Set());
    const on = c => c.getAttribute('aria-pressed') === 'true' || c.getAttribute('aria-checked') === 'true' || /(^|[\s_-])(selected|active|checked)([\s_-]|$)/i.test(c.className || '');
    if ((isReqHeading(h) || box.getAttribute('aria-required') === 'true') && !btns.some(on)) add(txt(h), 'yes/no buttons');
    box.querySelectorAll('input').forEach(i => done.add(i));
  }
  // everything else
  const all = [...document.querySelectorAll('input, textarea, select')];
  for (const el of all) {
    if (done.has(el)) continue;
    const type = (el.type || el.tagName).toLowerCase();
    if (['hidden', 'submit', 'button', 'image', 'reset', 'radio'].includes(type)) continue;
    if (el.closest('[class*="recaptcha" i], [id*="recaptcha" i], [class*="hcaptcha" i], [class*="autofill" i]')) continue;
    if (type !== 'file' && !vis(el)) continue;
    const l = labelOf(el);
    const req = el.required || el.getAttribute('aria-required') === 'true' || isReqHeading(l);
    if (!req) continue;
    const name = txt(l) || el.getAttribute('aria-label') || el.placeholder || el.name;
    if (type === 'file') {
      if (el.files && el.files.length) continue;
      const entry = el.closest('[class*="field" i], [class*="entry" i]') || el.parentElement;
      if (entry && /\.(pdf|docx?|odt|rtf|txt)\b/i.test(txt(entry))) continue;      // custom widget shows the uploaded file name
      add(name, 'file upload');
    } else if (type === 'checkbox') { if (!el.checked) add(name, 'checkbox'); }
    else if (el.tagName === 'SELECT') { if (!el.value) add(name, 'select'); }
    else if (!String(el.value || '').trim()) add(name, el.getAttribute('role') === 'combobox' ? 'combobox' : 'text field');
    else if (el.getAttribute('role') === 'combobox' && el.getAttribute('aria-invalid') === 'true') add(name, 'combobox');
  }
  return missing;
}
"""

# Visible validation errors (after a Submit click, or while filling).
ERRORS_JS = r"""
() => {
  const vis = el => { const r = el.getBoundingClientRect(), s = getComputedStyle(el); return r.width > 0 && r.height > 0 && s.visibility !== 'hidden' && s.display !== 'none'; };
  const txt = el => (el.innerText || el.textContent || '').replace(/\s+/g, ' ').trim();
  const out = [];
  for (const e of document.querySelectorAll('[role=alert], [class*="error" i], [class*="invalid" i], [aria-invalid=true], [id*="error" i]')) {
    if (!vis(e) || e.matches('input, textarea, select, button, form, div[class*="container" i]') && !e.matches('[role=alert]')) continue;
    const t = txt(e); if (t && t.length < 200 && /required|missing|invalid|must|please|error|fill|complete|obrigat/i.test(t) && !out.includes(t)) out.push(t);
  }
  const bad = [...document.querySelectorAll('[aria-invalid=true]')].filter(vis).length;
  return { messages: out.slice(0, 8), invalidCount: bad };
}
"""


@dataclass
class Result:
    status: str            # submitted | filled | queued
    reason: str = ""
    todo: str = ""
    confirmation: str = ""
    plan: dict = field(default_factory=dict)
    extra: dict = field(default_factory=dict)      # e.g. the email prepared/sent by email_apply (recorded in the DB by run_night)


# ---------------- answer resolution ----------------
def profile_values():
    p = PROFILE
    cur = p["work"][0]
    return {
        "first": p["firstName"], "last": p["lastName"], "full": f"{p['firstName']} {p['lastName']}", "email": p["email"],
        "phone": p["phone"], "linkedin": p["linkedin"], "github": p["github"], "portfolio": p["portfolio"] or p["github"],
        "city": p["city"], "state": p["state"], "zip": p["postalCode"], "country": p["country"], "street": p["street"],
        "company": cur["company"], "title": cur["title"], "salary": p["salary"], "start": p["startDate"],
        "notice": "Immediately", "years": p["yearsExperience"],
    }


STANDARD = [  # (regex on label, profile key or literal "=value")
    (r"first.?name|given name|primeiro nome|^nome$", "first"), (r"last.?name|surname|family name|apelido", "last"),
    (r"full name|your name|^name\b|nome completo", "full"), (r"e-?mail", "email"),
    (r"phone|mobile|telefone|telemóvel|contact number", "phone"), (r"linkedin", "linkedin"), (r"github", "github"),
    (r"portfolio|website|personal (site|url)|blog", "portfolio"), (r"postal|zip|código postal", "zip"),
    (r"\bcity\b|cidade|location \(city\)|current location|where are you based", "city"), (r"country|país", "country"),
    (r"address|morada", "street"), (r"current (company|employer)|empresa atual", "company"),
    (r"current (job )?title|current role", "title"), (r"salary|remuneration|compensation|salário", "salary"),
    (r"start date|when can you start|available from|notice", "start"),
    (r"authori[sz]ed to work|legally (authori[sz]ed|allowed)|right to work|work permit", "=Yes"),
    (r"sponsorship|require.*visa", "=No"), (r"years of (professional )?experience", "years"),
]
CONSENT = re.compile(r"privacy|terms|consent|agree|gdpr|data protection|proteção de dados|li e aceito|accept", re.I)
MARKETING = re.compile(r"marketing|newsletter|promotional|future (opportunities|roles)|talent (pool|community)", re.I)


def match_option(answer, options):
    a = norm(answer)
    opts = [(o, norm(o)) for o in options]
    for o, n in opts:
        if n == a:
            return o
    for o, n in opts:
        if a and (n.startswith(a) or a.startswith(n) and n):
            return o
    for o, n in opts:
        if a and (a in n or (n and n in a)):
            return o
    return None


def notice_pick(options):
    """Shortest notice period among the options ('Immediately', 'Up to 4 weeks', '1 month'...)."""
    best, best_days = None, 10**6
    for o in options:
        l = o.lower()
        m = re.search(r"(\d+)\s*(day|week|month)", l)
        days = 0 if re.search(r"immediate|none|no notice|now", l) else (
            int(m.group(1)) * {"day": 1, "week": 7, "month": 30}[m.group(2)] if m else None)
        if days is not None and days < best_days:
            best, best_days = o, days
    return best


def saved_answer(label):
    l = (label or "").lower()
    for s in PROFILE.get("savedAnswers", []):
        if s["match"].lower() in l:
            return s["answer"]
    return None


def llm_answer(label, options=None):
    """Map an unusual question to profile facts. Returns (answer, confidence)."""
    facts = {k: v for k, v in PROFILE.items() if isinstance(v, (str, int)) and k not in ("gender", "race", "sexualOrientation")}
    user = (f"QUESTION: {label}\nOPTIONS: {options or 'free text'}\n\nPROFILE FACTS: {facts}\n"
            f"WORK: {PROFILE['work']}\nSKILLS: {skills_inventory(2500)}\nSAVED ANSWERS: {PROFILE['savedAnswers']}\n\n"
            'Answer ONLY from these facts. If they do not clearly answer it, set confidence below 0.3. '
            'JSON: {"answer": "<text or one of OPTIONS>", "confidence": 0..1}')
    res = chat_json(SCREEN_MODEL, "You fill job application forms truthfully from given facts. Never guess.", user,
                    timeout=120, retries=1, temperature=0)
    try:
        return str(res["answer"]), float(res["confidence"])
    except Exception:
        return None, 0.0


def resolve(f, vals):
    """Returns (answer or None, source)."""
    label = f["label"]
    for rx, key in STANDARD:
        if re.search(rx, label, re.I):
            if f["type"] in ("text", "email", "tel", "url", "textarea", "number", "search", "select-one", "select") or f.get("role") == "combobox":
                ans = key[1:] if key.startswith("=") else vals[key]
                return ans, "profile"
    s = saved_answer(label)
    if s:
        return s, "saved"
    if f["required"]:
        ans, conf = llm_answer(label, f.get("options"))
        if ans and conf >= MIN_CONF:
            return ans, f"llm({conf:.2f})"
    return None, "unknown"


# ---------------- the applier ----------------
class BaseApplier:
    name = "generic"
    apply_suffix = ""                      # appended to the URL (e.g. /apply)
    open_texts = ["apply now", "apply for this job", "apply", "i'm interested", "candidatar", "candidate-se"]
    combo_first_ok = True                  # generic comboboxes: accept the first suggestion when nothing matches exactly
    submit_texts = ["submit application", "submit", "send application", "apply", "enviar candidatura", "enviar", "candidatar"]
    success_rx = re.compile(r"thank you for (applying|your application|your interest)|application (has been |was )?(submitted|received|sent)|"
                            r"we('ve| have) received your application|candidatura (foi )?(enviada|recebida)|obrigad[oa] pela sua candidatura", re.I)

    def target_url(self, url):
        return url if not self.apply_suffix or url.rstrip("/").endswith(self.apply_suffix.strip("/")) else url.rstrip("/") + self.apply_suffix

    def prepare(self, page):
        """Open the form if it sits behind an Apply button. Only clicks if no form fields are visible yet."""
        if page.evaluate(FIELDS_JS):
            return
        cands = page.evaluate("""() => [...document.querySelectorAll('a, button')].map((e, i) => {
            const r = e.getBoundingClientRect(); e.setAttribute('data-op', i);
            return {i, t: (e.innerText || '').trim().toLowerCase().replace(/\u2019/g, "'"), href: e.href || '', vis: r.width > 0 && r.height > 0};
        }).filter(x => x.vis && x.t && x.t.length < 40)""")
        for t in self.open_texts:
            for c in cands:
                if c["t"].startswith(t) and "linkedin" not in c["href"] and "indeed" not in c["href"]:
                    try:
                        page.locator(f"[data-op='{c['i']}']").first.click(timeout=3000)
                        page.wait_for_load_state("domcontentloaded", timeout=15000)
                    except Exception:
                        if c["href"].startswith("http"):
                            page.goto(c["href"], wait_until="domcontentloaded", timeout=30000)
                    page.wait_for_timeout(2500)
                    return

    def blockers(self, page):
        try:
            return page.evaluate(BLOCKER_JS)
        except Exception:
            return {"captcha": "", "signin": False}

    # -- filling --
    def fill_fields(self, page, files):
        fields = page.evaluate(FIELDS_JS)
        vals = profile_values()
        plan = {"fields": [], "files": [], "checkboxes": [], "unresolved": [], "qinfo": {}}
        for f in fields:                                   # kind/options per label, for the app's "questions to answer" rows
            t = f["type"]
            if t == "radio":
                opts = [g.get("optionLabel") or g["value"] for g in fields if g["type"] == "radio" and g["group"] == f["group"]]
                plan["qinfo"][f["label"]] = ("single", opts)
            elif t in ("select-one", "select"):
                plan["qinfo"][f["label"]] = ("single", f.get("options") or None)
            elif t == "checkbox":
                plan["qinfo"][f.get("optionLabel") or f["label"]] = ("yesno", None)
            elif t == "textarea":
                plan["qinfo"][f["label"]] = ("textarea", None)
            elif t in ("number",):
                plan["qinfo"][f["label"]] = ("number", None)
            elif t in ("date",):
                plan["qinfo"][f["label"]] = ("date", None)
            else:
                plan["qinfo"].setdefault(f["label"], ("text", None))
        radio_done = set()
        sel = lambda f: f"[data-pl='{f['idx']}']"
        durable = lambda f: (f"#{f['id']}" if f["id"] and re.fullmatch(r"[A-Za-z][\w-]*", f["id"]) else
                             f"[name=\"{f['name']}\"]" if f["name"] else "")
        for f in fields:
            loc = page.locator(sel(f)).first
            label = f["label"]
            try:
                if f.get("inAutofill"):
                    continue                      # "Autofill from resume" widgets would overwrite what we fill
                if f["type"] == "file":
                    kind = "cover" if re.search(r"cover|carta|letter", label + f["name"], re.I) else "resume"
                    path = files.get(kind)
                    if path:
                        loc.set_input_files(path)
                        plan["files"].append({"selector": durable(f), "label": label, "path": path, "kind": kind})
                    elif f["required"]:
                        plan["unresolved"].append(label or "file upload")
                    continue
                if f["type"] == "checkbox":
                    lab = f.get("optionLabel") or label
                    if CONSENT.search(lab) and not MARKETING.search(lab):
                        loc.check(timeout=2000)
                        plan["checkboxes"].append({"selector": durable(f), "label": lab})
                    elif f["required"]:
                        plan["unresolved"].append(lab)
                    continue
                if f["type"] == "radio":
                    if f["group"] in radio_done:
                        continue
                    radio_done.add(f["group"])
                    group = [g for g in fields if g["type"] == "radio" and g["group"] == f["group"]]
                    opts = [g.get("optionLabel") or g["value"] for g in group]
                    ans, src = resolve({**f, "options": opts, "type": "text"}, vals)
                    pick = match_option(ans, opts) if ans else None
                    if pick:
                        g = group[opts.index(pick)]
                        page.locator(sel(g)).first.check(timeout=2000)
                        plan["checkboxes"].append({"selector": durable(g), "label": f"{label}: {pick}"})
                    elif f["required"]:
                        plan["unresolved"].append(label)
                    continue
                if f["type"] in ("select-one", "select"):
                    ans, src = resolve(f, vals)
                    pick = match_option(ans, f.get("options", [])) if ans else None
                    if pick:
                        loc.select_option(label=pick, timeout=2000)
                        plan["fields"].append({"selector": durable(f), "label": label, "value": pick, "type": "select"})
                    elif f["required"]:
                        plan["unresolved"].append(label)
                    continue
                # text-like
                if f["value"] and f["type"] != "textarea":
                    continue
                if f.get("role") == "combobox":
                    got = self.fill_combobox(page, loc, f, vals)
                    if got:
                        plan["fields"].append({"selector": durable(f), "label": label, "value": got, "type": "text"})
                    elif f["required"]:
                        plan["unresolved"].append(label)
                    continue
                ans, src = resolve(f, vals)
                if ans is None:
                    if f["required"]:
                        plan["unresolved"].append(label)
                    continue
                loc.fill(ans, timeout=3000)
                plan["fields"].append({"selector": durable(f), "label": label, "value": ans,
                                       "type": "textarea" if f["type"] == "textarea" else "text"})
                log.debug("filled %r via %s", label[:50], src)
            except Exception as e:
                log.debug("field %r failed: %s", label[:50], str(e)[:80])
                if f["required"]:
                    plan["unresolved"].append(label or f["name"])
        return plan

    # -- comboboxes (type, then pick a matching option) --
    def combo_candidates(self, f, vals):
        ans, _ = resolve(f, vals)
        return [ans] if ans else []

    def fill_combobox(self, page, loc, f, vals):
        """Returns the value chosen, or None when no option matched (caller queues it)."""
        for cand in self.combo_candidates(f, vals):
            try:
                loc.click(timeout=2000)
                loc.fill("", timeout=2000)
                loc.press_sequentially(cand, delay=70)
                page.wait_for_timeout(1500)
                opts = page.get_by_role("option")
                texts = []
                for i in range(min(opts.count(), 25)):
                    o = opts.nth(i)
                    if o.is_visible():
                        texts.append((i, re.sub(r"\s+", " ", o.inner_text()).strip()))
                pick = match_option(cand, [t for _, t in texts])
                if pick is None and texts and self.combo_first_ok:
                    pick = texts[0][1]
                if pick is not None:
                    opts.nth(next(i for i, t in texts if t == pick)).click(timeout=2000)
                    page.wait_for_timeout(500)
                    log.debug("combobox %r -> %r", f["label"][:40], pick)
                    return pick
            except Exception as e:
                log.debug("combobox %r failed: %s", f["label"][:40], str(e)[:80])
            try:
                loc.fill("", timeout=1000)
            except Exception:
                pass
        return None

    # -- radio groups and Yes/No button groups --
    def choice_answer(self, g, vals):
        """Pick one of the DISPLAYED options for a choice group from profile / savedAnswers / skills inventory.
        The small model is used only to choose among the displayed options; low confidence -> None (queue)."""
        label, opts = g["label"], g["options"]
        ans, src = resolve({"label": label, "type": "text", "required": True, "options": opts}, vals)
        pick = match_option(ans, opts) if ans else None
        if pick is None and re.search(r"notice period|when can you start|availab", label, re.I):
            pick = notice_pick(opts)
        if pick is None and ans and src.startswith("llm"):
            log.info("choice %r: model answer %r is not among %s", label[:50], ans, opts)
        return pick, src

    def fill_choices(self, page, plan, vals):
        try:
            groups = page.evaluate(CHOICES_JS)
        except Exception as e:
            log.debug("choices scan failed: %s", e)
            return
        for g in groups:
            if g["selected"]:
                continue
            if not g["required"]:
                continue                     # optional questions stay empty
            label = g["label"] or "(unlabelled choice)"
            low = [str(o).strip().lower() for o in g["options"]]
            plan.setdefault("qinfo", {})[label] = ("yesno" if set(low) <= {"yes", "no", "sim", "não", "nao"} else "single", g["options"])
            pick, src = self.choice_answer(g, vals)
            if not pick:
                plan["unresolved"].append(label)
                continue
            k = g["options"].index(pick)
            try:
                if g["kind"] == "radio":
                    oid = g["ids"][k]
                    lab = page.locator(f'label[for="{oid}"]').first
                    if lab.count() and lab.is_visible():
                        lab.click(timeout=2500)
                    else:
                        page.locator(f'[id="{oid}"]').first.check(force=True, timeout=2500)
                    ok = page.locator(f'[id="{oid}"]').first.is_checked()
                    plan["checkboxes"].append({"selector": f'[id="{oid}"]', "label": f"{label}: {pick}"})
                else:
                    page.locator(f"[data-cg='{g['idx']}'] > button, [data-cg='{g['idx']}'] > [role=radio]").nth(k).click(timeout=2500)
                    page.wait_for_timeout(250)
                    cur = [x for x in page.evaluate(CHOICES_JS) if x["label"] == g["label"]]
                    ok = bool(cur and cur[0]["selected"])
                    plan.setdefault("notes", []).append(f"Answered '{label}': {pick}")
                if not ok:
                    plan["unresolved"].append(label)
                else:
                    log.debug("choice %r -> %r (%s)", label[:50], pick, src)
            except Exception as e:
                log.debug("choice %r failed: %s", label[:50], str(e)[:80])
                plan["unresolved"].append(label)

    # -- pre-submit gate --
    def audit(self, page):
        """Labels of required fields that are still unanswered (empty list = safe to submit)."""
        try:
            return [m["label"] for m in page.evaluate(AUDIT_JS)]
        except Exception as e:
            log.warning("audit failed (%s); treating as not safe to submit", str(e)[:80])
            return ["(could not verify required fields)"]

    def validation_errors(self, page):
        try:
            d = page.evaluate(ERRORS_JS)
        except Exception:
            return []
        return d["messages"] or (["%d field(s) marked invalid" % d["invalidCount"]] if d["invalidCount"] else [])

    def check_limits(self, page, job):
        """Application limits stated on the form page ('limited to two applications within 90 days')."""
        try:
            body = page.inner_text("body")
        except Exception:
            return None
        return limit_block(job["company"], body)

    def find_submit(self, page):
        for t in self.submit_texts:
            b = page.get_by_role("button", name=re.compile(rf"^\s*{re.escape(t)}", re.I)).first
            try:
                if b.is_visible(timeout=800) and b.is_enabled():
                    return b
            except Exception:
                pass
        return None

    # -- main entry --
    def apply(self, ctx, job, files, live, shot_dir):
        url = self.target_url(job["apply_url"])
        page = ctx.new_page()
        shot = Path(shot_dir)
        plan = {"url": url, "job": f"{job['company']} - {job['title']}", "fields": [], "files": [], "checkboxes": [], "notes": []}
        try:
            page.goto(url, wait_until="domcontentloaded", timeout=45000)
            page.wait_for_timeout(2500)
            self.prepare(page)
            b = self.blockers(page)
            if b["captcha"]:
                return Result("queued", f"{b['captcha']} on the form", "Open the link, fill if needed, tick the check, Submit", plan=plan)
            if b["signin"]:
                return Result("queued", "needs sign-in / account", "Open the link, sign in or create an account, then apply", plan=plan)
            lim = self.check_limits(page, job)
            if lim:
                return Result("skipped", lim, plan=plan)
            filled = self.fill_fields(page, files)
            self.fill_choices(page, filled, profile_values())
            plan["choices_notes"] = filled.get("notes", [])
            plan.update({k: filled[k] for k in ("fields", "files", "checkboxes")})
            gate = self.audit(page)
            unanswered = list(dict.fromkeys(filled["unresolved"] + gate))
            filled["unresolved"] = unanswered
            plan["unanswered"] = unanswered
            plan["qinfo"] = filled.get("qinfo", {})
            plan["notes"] = plan.pop("choices_notes", []) + [f"Unresolved: {u}" for u in unanswered]
            try:
                page.screenshot(path=str(shot / "filled.png"), full_page=True)
            except Exception:
                pass
            b = self.blockers(page)
            if b["captcha"]:
                return Result("queued", f"{b['captcha']} on the form", "Open the link, tick the check, then Submit", plan=plan)
            if not plan["fields"] and not plan["files"]:
                return Result("queued", "no application form found", "Open the link and apply by hand", plan=plan)
            if filled["unresolved"]:
                return Result("queued", "not submitted: required fields unanswered: " + "; ".join(filled["unresolved"])[:300],
                              "Open the link, answer the marked questions, Submit", plan=plan)
            if not live:
                return Result("filled", "dry run: filled, not submitted", plan=plan)
            again = self.audit(page)              # last look right before the click
            if again:
                plan["unanswered"] = again
                return Result("queued", "not submitted: required fields unanswered: " + "; ".join(again)[:300],
                              "Open the link, answer the marked questions, Submit", plan=plan)
            btn = self.find_submit(page)
            if not btn:
                return Result("queued", "submit button not found", "Open the link and submit", plan=plan)
            btn.click(timeout=5000)
            page.wait_for_timeout(5000)
            b = self.blockers(page)
            if b["captcha"]:
                return Result("queued", f"{b['captcha']} appeared on submit", "Open the link, tick the check, Submit", plan=plan)
            body = page.inner_text("body")
            m = self.success_rx.search(body)
            try:
                page.screenshot(path=str(shot / "confirmation.png"), full_page=True)
            except Exception:
                pass
            if m:
                i = max(0, m.start() - 60)
                return Result("submitted", confirmation=re.sub(r"\s+", " ", body[i:i + 220]), plan=plan)
            errs = self.validation_errors(page) + [f"still unanswered: {x}" for x in self.audit(page)]
            if errs:
                return Result("queued", "not submitted: validation errors after Submit: " + "; ".join(errs)[:300],
                              "Open the link, fix the marked fields, Submit", plan=plan)
            return Result("queued", "clicked submit but no confirmation text seen", "Open the link and check whether it went through", plan=plan)
        except Exception as e:
            return Result("queued", f"browser error: {str(e)[:100]}", "Open the link and apply by hand", plan=plan)
        finally:
            page.close()
