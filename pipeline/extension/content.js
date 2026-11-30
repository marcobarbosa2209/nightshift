// Fills the fields of the matching plan. Never clicks Submit, never touches CAPTCHA widgets.
// Looks inside open shadow roots too (SmartRecruiters builds its form from web components), and on
// SmartRecruiters adds Experience and Education entries from the profile (plan.profile).
// step log to the local server (prefill/server.py writes state/extension.log), so a failed fill can be diagnosed
const log = (step, data) => { try { chrome.runtime.sendMessage({ type: "log", entry: { at: new Date().toISOString(), url: location.href, step, data } }); } catch (e) {} };
(async () => {
  const norm = u => decodeURIComponent(u.split("#")[0].split("?")[0]).replace(/\/+$/, "").replace(/^https?:\/\/(www\.)?/, "").toLowerCase();
  const here = norm(location.href);
  let res;
  try { res = await chrome.runtime.sendMessage({ type: "plans" }); } catch (e) { return; }
  if (!res || !res.ok) return;
  const idx = res.plans.findIndex(p => norm(p.url) === here || here.startsWith(norm(p.url)));
  if (idx < 0) { if (/smartrecruiters|ashbyhq|greenhouse|lever|workable/.test(location.hostname)) log("no plan for this url", { here }); return; }
  const plan = res.plans[idx];
  const sleep = ms => new Promise(r => setTimeout(r, ms));

  // ---- shadow-DOM-aware queries ----
  const deepAll = (sel, root = document) => {
    let out = [...root.querySelectorAll(sel)];
    if (root.shadowRoot) out = out.concat(deepAll(sel, root.shadowRoot));   // a component's own shadow root
    for (const h of root.querySelectorAll("*")) if (h.shadowRoot) out = out.concat(deepAll(sel, h.shadowRoot));
    return out;
  };
  const deepOne = (sel, root = document) => deepAll(sel, root)[0] || null;
  // polls fast at first, then once a second (a form may only appear after the user clicks Apply)
  const waitFor = async (fn, ms = 15000) => { const t = Date.now(); while (Date.now() - t < ms) { const v = fn(); if (v) return v; await sleep(Date.now() - t < 15000 ? 250 : 1000); } return null; };
  const visible = el => { const r = el.getBoundingClientRect(); return r.width > 0 && r.height > 0; };

  const missed = [];
  // closest() stops at a shadow root, so walk up through the hosts
  const upChain = el => { const out = []; let n = el; while (n) { out.push(n); n = n.parentElement || (n.getRootNode() && n.getRootNode().host) || null; } return out; };
  const skip = el => upChain(el).some(n => n.matches && n.matches("[class*=captcha i], [id*=captcha i], iframe, .g-recaptcha, .h-captcha, .cf-turnstile"));
  const setVal = (el, v) => {
    const proto = el instanceof HTMLTextAreaElement ? HTMLTextAreaElement.prototype : el instanceof HTMLSelectElement ? HTMLSelectElement.prototype : HTMLInputElement.prototype;
    el.focus();
    Object.getOwnPropertyDescriptor(proto, "value").set.call(el, v);
    el.dispatchEvent(new Event("input", { bubbles: true, composed: true }));
    el.dispatchEvent(new Event("change", { bubbles: true, composed: true }));
    el.dispatchEvent(new Event("blur", { bubbles: true, composed: true }));
  };
  // A field's label: <label for>, aria-label/-labelledby, the label attribute of its web-component host, or placeholder.
  const labelOf = el => {
    const root = el.getRootNode();
    if (el.id && root.querySelector) { const l = root.querySelector(`label[for="${CSS.escape(el.id)}"]`); if (l) return l.textContent.trim(); }
    if (el.getAttribute("aria-label")) return el.getAttribute("aria-label");
    const lb = el.getAttribute("aria-labelledby");
    if (lb && root.getElementById) { const t = lb.split(/\s+/).map(i => root.getElementById(i)?.textContent || "").join(" ").trim(); if (t) return t; }
    for (const n of upChain(el).slice(1, 6)) { if (n.getAttribute && n.getAttribute("label")) return n.getAttribute("label"); if (n.tagName === "LABEL") return n.textContent.trim(); }
    return el.getAttribute("placeholder") || "";
  };
  const byLabel = (label, sel, root = document) => {
    const l = (label || "").toLowerCase().trim(); if (!l) return null;
    return deepAll(sel, root).find(el => labelOf(el).toLowerCase().includes(l.slice(0, 40))) || null;
  };
  // a selector can hit a web-component wrapper (SmartRecruiters puts the id on <spl-input>): use the field inside it
  const inner = (el, sel) => (!el || el.matches(sel)) ? el : (deepAll(sel, el).find(visible) || deepOne(sel, el) || null);
  const find = (item, sel) => {
    let el = null;
    if (item.selector) { try { el = inner(deepOne(item.selector), sel); } catch (e) {} }
    return el || byLabel(item.label, sel);
  };
  const mark = (el, bad) => { if (el) el.style.outline = bad ? "3px solid #e67e22" : ""; };
  const fillSelect = (el, v) => {
    const s = String(v).toLowerCase();
    const o = [...el.options].find(o => o.text.trim().toLowerCase() === s) || [...el.options].find(o => o.text.toLowerCase().includes(s));
    if (o) { setVal(el, o.value); return true; }
    return false;
  };

  // let the page render its form (SmartRecruiters loads late)
  const first = plan.fields[0];
  log("plan matched", { job: plan.job, title: document.title, inputs: deepAll("input, textarea").length });
  // ready once any of the first few planned fields is on the page
  const probe = plan.fields.filter(f => f.type !== "choice").slice(0, 6);
  const ready = await waitFor(() => !first || probe.some(f => find(f, "input, textarea, select")), 600000);
  log(ready ? "form ready" : "form never appeared", { title: document.title, inputs: deepAll("input, textarea").length,
      ids: deepAll("input, textarea").slice(0, 25).map(e => e.id || e.name || labelOf(e)) });
  if (!ready) return;   // e.g. a bot check page; the script runs again when the real page loads
  await sleep(800);

  // yes/no question: find the question text, then the radio (or checkbox) whose label is the answer
  const choose = (question, answer) => {
    const q = question.toLowerCase().slice(0, 40), a = String(answer).trim().toLowerCase();
    const holders = deepAll("label, legend, span, p, div, h3, h4").filter(e => { const t = (e.textContent || "").trim().toLowerCase(); return t.includes(q) && t.length < q.length + 120; });
    for (const h of holders) {
      let box = h;
      for (let k = 0; k < 6 && box; k++, box = box.parentElement || (box.getRootNode() && box.getRootNode().host)) {
        const opts = deepAll("input[type=radio], input[type=checkbox], [role=radio]", box);
        const hit = opts.find(o => (labelOf(o) || o.getAttribute("value") || o.textContent || "").trim().toLowerCase() === a);
        if (hit) { if (!hit.checked && hit.getAttribute("aria-checked") !== "true") hit.click(); return true; }
        if (opts.length > 1) break;
      }
    }
    return false;
  };
  for (const f of plan.fields) {
    if (f.type === "choice") { if (!choose(f.label, f.value) && !f.optional) missed.push(f.label); continue; }
    const el = find(f, "input, textarea, select");
    if (!el || skip(el)) { if (!f.optional) missed.push(f.label); continue; }
    if (f.onlyIfEmpty && el.value) continue;   // never overwrite what is already there
    if (el.type === "checkbox" || el.type === "radio" || el.type === "file") continue;
    try {
    if (el instanceof HTMLSelectElement) { if (!fillSelect(el, f.value)) { missed.push(f.label); mark(el, true); } }
    else setVal(el, f.value);
    } catch (e) { missed.push(f.label); log("field error", { label: f.label, tag: el.tagName, type: el.type, err: String(e), stack: String(e.stack).slice(0, 600) }); }
  }
  log("fields done", { missed });
  for (const c of plan.checkboxes) {
    const el = find(c, "input[type=checkbox], input[type=radio]");
    if (!el || skip(el)) { missed.push(c.label); continue; }
    if (!el.checked) el.click();
  }
  for (let j = 0; j < plan.files.length; j++) {
    const f = plan.files[j];
    // only the resume may fall back to "the first file input"; a cover letter needs its own labelled input
    const el = find(f, "input[type=file]") || (f.kind === "letter" ? null : deepOne("input[type=file]"));
    if (!el || skip(el)) { if (f.kind !== "letter") missed.push(f.label || "file"); continue; }
    if (plan.generic && el.files && el.files.length) continue;   // something is already attached
    const r = await chrome.runtime.sendMessage({ type: "file", i: idx, j });
    if (!r || !r.ok) { missed.push(f.label || "file"); continue; }
    const bytes = Uint8Array.from(atob(r.b64), ch => ch.charCodeAt(0));
    const name = f.path.split("/").pop();
    const dt = new DataTransfer(); dt.items.add(new File([bytes], name, { type: "application/pdf" }));
    el.files = dt.files; el.dispatchEvent(new Event("change", { bubbles: true, composed: true }));
  }

  log("files done", { missed });
  // ---- SmartRecruiters: Experience and Education entries ----
  const MONTHS = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"];
  const parseDate = s => {            // "Feb 2025" -> {m: 2, y: 2025}; "Present" -> null
    const m = String(s || "").toLowerCase().match(/([a-z]{3})[a-z]*\.?\s+(\d{4})/);
    return m && MONTHS.includes(m[1]) ? { m: MONTHS.indexOf(m[1]) + 1, y: +m[2] } : null;
  };
  const fmtDate = (d, el) => {
    const mm = String(d.m).padStart(2, "0");
    if (el.type === "month") return `${d.y}-${mm}`;
    if (el.type === "date") return `${d.y}-${mm}-01`;
    const ph = (el.getAttribute("placeholder") || "").toUpperCase();
    if (/YYYY.*MM/.test(ph)) return `${d.y}${ph.match(/YYYY(.)MM/)?.[1] || "-"}${mm}`;
    const sep = ph.match(/MM(.)YYYY/)?.[1] || "/";
    return `${mm}${sep}${d.y}`;
  };
  const clickBtn = el => { const b = el && (el.shadowRoot ? el.shadowRoot.querySelector("button") : el); if (b) { b.click(); return true; } return false; };
  const formInputs = scope => deepAll("input, textarea, select", scope).filter(e => visible(e) && e.type !== "hidden" && e.type !== "file");
  const pickOption = async (el, text) => {   // autocomplete: type, then click the first suggestion
    setVal(el, text);
    el.dispatchEvent(new KeyboardEvent("keydown", { key: "a", bubbles: true, composed: true }));
    const opt = await waitFor(() => deepAll("[role=option], li[class*=option i], spl-select-option, spl-autocomplete-option").find(visible), 2500);
    if (opt) opt.click();
  };

  // fill one open sub-form; spec = [{keys: [...label words], value, kind}]
  const fillForm = async (scope, spec, entryName) => {
    const inputs = formInputs(scope);
    const names = inputs.map(e => `${e.tagName.toLowerCase()}:${e.type || ""}:${labelOf(e)}`);
    console.log("[prefill] SmartRecruiters form fields:", names);
    log("sub-form fields", { entry: entryName, names });
    const used = new Set();
    let isCurrent = false;   // the "currently here" box was found and ticked, so the end date stays empty
    for (const s of spec) {
      if (s.endDate && isCurrent) continue;
      if (s.value == null || s.value === "" || (s.kind === "check" && !s.value)) continue;
      const el = inputs.find(e => !used.has(e) && s.keys.some(k => labelOf(e).toLowerCase().includes(k)) &&
                                 (s.kind === "check" ? e.type === "checkbox" : e.type !== "checkbox"));
      if (!el) { if (s.kind !== "check") missed.push(`${entryName}: ${s.keys[0]}`); continue; }
      used.add(el);
      if (s.kind === "check") { if (!el.checked) el.click(); isCurrent = true; await sleep(300); continue; }
      if (s.kind === "date") {
        if (el instanceof HTMLSelectElement) { if (!fillSelect(el, `${s.value.y}`)) missed.push(`${entryName}: ${s.keys[0]}`); }
        else setVal(el, fmtDate(s.value, el));
      } else if (s.kind === "auto") await pickOption(el, s.value);
      else if (el instanceof HTMLSelectElement) { if (!fillSelect(el, s.value)) missed.push(`${entryName}: ${s.keys[0]}`); }
      else setVal(el, s.value);
      await sleep(150);
    }
  };

  const addEntries = async (section, addLabel, entries, specOf, nameOf) => {
    const host = deepOne(section);
    if (!host) return;
    for (const e of entries) {
      const name = nameOf(e);
      const already = (host.textContent || "") + (host.shadowRoot ? host.shadowRoot.textContent : "") + deepAll("*", host).map(n => n.shadowRoot ? n.shadowRoot.textContent : "").join(" ");
      const has = v => already.toLowerCase().includes(String(v || "").toLowerCase().slice(0, 24));
      if (has(e.company || e.school) && has(e.title || e.field)) continue;   // already listed (same place and same role/field)
      if (!clickBtn(deepOne(`spl-button[aria-label="${addLabel}"]`))) { missed.push(`${name} (no Add button)`); return; }
      const ok = await waitFor(() => formInputs(host).length > 1, 5000);
      if (!ok) { missed.push(`${name} (form did not open)`); return; }
      await fillForm(host, specOf(e), name);
      const save = deepAll("button, spl-button", host).find(b => /^\s*save\s*$/i.test(b.textContent) && visible(b));
      if (!save) { missed.push(`${name}: Save button`); return; }
      clickBtn(save);
      const closed = await waitFor(() => formInputs(host).length === 0, 4000);
      if (!closed) {   // leave it open for the user
        const errs = deepAll("[class*=error i], [role=alert], spl-form-field-error, .invalid-feedback", host).map(e => e.textContent.trim()).filter(Boolean).slice(0, 10);
        const vals = formInputs(host).map(e => `${labelOf(e)}=${e.type === "checkbox" ? e.checked : (e.value || "").slice(0, 25)}`);
        log("sub-form not saved", { entry: name, errs, vals });
        missed.push(`${name}: not saved, check the highlighted fields`); return;
      }
      await sleep(400);
    }
  };

  if (/smartrecruiters\.com$/.test(location.hostname) && plan.profile) {
    const p = plan.profile;
    await addEntries("oc-experience", "Add experience entry", p.work || [], w => {
      const from = parseDate(w.start), to = parseDate(w.end), current = /present|current/i.test(w.end || "");
      return [
        { keys: ["title", "position", "role"], value: w.title },
        { keys: ["company", "employer"], value: w.company },
        { keys: ["location", "office"], value: w.location, kind: "auto" },
        { keys: ["description", "summary"], value: w.highlights },
        { keys: ["currently", "current", "present"], value: current, kind: "check" },
        { keys: ["from", "start"], value: from, kind: "date" },
        { keys: ["to", "end"], value: to, kind: "date", endDate: true },
      ];
    }, w => `${w.title} at ${w.company}`);
    await addEntries("oc-education", "Add education entry", p.education || [], ed => {
      const from = parseDate(ed.start), to = parseDate(ed.end), current = to && (to.y * 12 + to.m) > (new Date().getFullYear() * 12 + new Date().getMonth() + 1);
      return [
        { keys: ["institution", "school", "university"], value: ed.school },
        { keys: ["major", "field"], value: ed.field },
        { keys: ["degree"], value: ed.degree },
        { keys: ["location"], value: ed.location || "", kind: "auto" },
        { keys: ["description"], value: ed.gpa ? `Final grade: ${ed.gpa}` : "" },
        { keys: ["currently", "current", "present"], value: !!current, kind: "check" },
        { keys: ["from", "start"], value: from, kind: "date" },
        { keys: ["to", "end"], value: to, kind: "date", endDate: true },
      ];
    }, ed => `${ed.degree}, ${ed.school}`);
  }

  // highlight required fields still empty (we do not guess them)
  deepAll("input[required], textarea[required], select[required]").forEach(el => {
    if (skip(el) || el.type === "file" || el.type === "hidden") return;
    const empty = el.type === "checkbox" || el.type === "radio" ? !el.checked : !el.value;
    if (empty) { mark(el, true); }
  });
  log("done", { missed, values: plan.fields.map(f => { const el = find(f, "input, textarea, select"); return [f.label, el ? (el.value || "").slice(0, 30) : null]; }) });
  const b = document.createElement("div");
  b.textContent = "Filled — do the human check and Submit" + (missed.length ? ` (${missed.length} not filled: ${missed.slice(0, 4).join("; ")})` : "");
  b.title = missed.join("\n");
  b.style.cssText = "position:fixed;z-index:2147483647;right:16px;bottom:16px;max-width:380px;padding:10px 14px;background:#1f5f73;color:#fff;font:600 13px system-ui;border-radius:8px;box-shadow:0 2px 10px #0006";
  b.onclick = () => b.remove();
  document.body.appendChild(b);
})().catch(e => log("error", { err: String(e), stack: String(e && e.stack).slice(0, 1200) }));
