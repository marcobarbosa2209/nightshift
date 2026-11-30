// Fills the fields of the matching plan. Never clicks Submit, never touches CAPTCHA widgets.
(async () => {
  const norm = u => u.split("#")[0].split("?")[0].replace(/\/+$/, "").replace(/^https?:\/\/(www\.)?/, "").toLowerCase();
  const here = norm(location.href);
  let res;
  try { res = await chrome.runtime.sendMessage({ type: "plans" }); } catch (e) { return; }
  if (!res || !res.ok) return;
  const idx = res.plans.findIndex(p => norm(p.url) === here || here.startsWith(norm(p.url)));
  if (idx < 0) return;
  const plan = res.plans[idx];
  await new Promise(r => setTimeout(r, 1500));   // let the page render its form

  const missed = [];
  const skip = el => el.closest("[class*=captcha i], [id*=captcha i], iframe, .g-recaptcha, .h-captcha, .cf-turnstile");
  const setVal = (el, v) => {
    const proto = el instanceof HTMLTextAreaElement ? HTMLTextAreaElement.prototype : el instanceof HTMLSelectElement ? HTMLSelectElement.prototype : HTMLInputElement.prototype;
    Object.getOwnPropertyDescriptor(proto, "value").set.call(el, v);
    el.dispatchEvent(new Event("input", { bubbles: true })); el.dispatchEvent(new Event("change", { bubbles: true }));
  };
  const byLabel = (label, sel) => {
    const l = (label || "").toLowerCase().trim(); if (!l) return null;
    for (const lab of document.querySelectorAll("label")) {
      if (lab.textContent.toLowerCase().includes(l.slice(0, 40))) {
        const t = lab.htmlFor ? document.getElementById(lab.htmlFor) : lab.querySelector(sel);
        if (t && t.matches(sel)) return t;
      }
    }
    return null;
  };
  const find = (item, sel) => {
    let el = null;
    if (item.selector) { try { el = document.querySelector(item.selector); } catch (e) {} }
    return el || byLabel(item.label, sel);
  };
  const mark = (el, bad) => { if (el) el.style.outline = bad ? "3px solid #e67e22" : ""; };

  for (const f of plan.fields) {
    const el = find(f, "input, textarea, select");
    if (!el || skip(el)) { missed.push(f.label); continue; }
    if (el instanceof HTMLSelectElement) {
      const o = [...el.options].find(o => o.text.trim().toLowerCase() === String(f.value).toLowerCase()) ||
                [...el.options].find(o => o.text.toLowerCase().includes(String(f.value).toLowerCase()));
      if (o) setVal(el, o.value); else { missed.push(f.label); mark(el, true); }
    } else setVal(el, f.value);
  }
  for (const c of plan.checkboxes) {
    const el = find(c, "input[type=checkbox], input[type=radio]");
    if (!el || skip(el)) { missed.push(c.label); continue; }
    if (!el.checked) el.click();
  }
  for (let j = 0; j < plan.files.length; j++) {
    const f = plan.files[j];
    const el = find(f, "input[type=file]") || document.querySelector("input[type=file]");
    if (!el || skip(el)) { missed.push(f.label || "file"); continue; }
    const r = await chrome.runtime.sendMessage({ type: "file", i: idx, j });
    if (!r || !r.ok) { missed.push(f.label || "file"); continue; }
    const bytes = Uint8Array.from(atob(r.b64), ch => ch.charCodeAt(0));
    const name = f.path.split("/").pop();
    const dt = new DataTransfer(); dt.items.add(new File([bytes], name, { type: "application/pdf" }));
    el.files = dt.files; el.dispatchEvent(new Event("change", { bubbles: true }));
  }
  // highlight required fields still empty (we do not guess them)
  document.querySelectorAll("input[required], textarea[required], select[required]").forEach(el => {
    if (skip(el) || el.type === "file" || el.type === "hidden") return;
    const empty = el.type === "checkbox" || el.type === "radio" ? !el.checked : !el.value;
    if (empty) { mark(el, true); }
  });
  const b = document.createElement("div");
  b.textContent = "Filled — do the human check and Submit" + (missed.length ? ` (${missed.length} not filled: ${missed.slice(0, 3).join("; ")})` : "");
  b.style.cssText = "position:fixed;z-index:2147483647;right:16px;bottom:16px;max-width:360px;padding:10px 14px;background:#1f5f73;color:#fff;font:600 13px system-ui;border-radius:8px;box-shadow:0 2px 10px #0006";
  b.onclick = () => b.remove();
  document.body.appendChild(b);
})();
