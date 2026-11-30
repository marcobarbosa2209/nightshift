// Fetches plans and file bytes from the local server (service workers are not bound by page CORS).
const BASE = "http://127.0.0.1:8765";
chrome.runtime.onMessage.addListener((msg, _sender, send) => {
  (async () => {
    try {
      if (msg.type === "plans") {
        send({ ok: true, plans: await (await fetch(BASE + "/plans")).json() });
      } else if (msg.type === "log") {
        await fetch(BASE + "/log", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(msg.entry) });
        send({ ok: true });
      } else if (msg.type === "file") {
        const buf = await (await fetch(`${BASE}/file?i=${msg.i}&j=${msg.j}`)).arrayBuffer();
        let bin = ""; const b = new Uint8Array(buf);
        for (let k = 0; k < b.length; k += 0x8000) bin += String.fromCharCode.apply(null, b.subarray(k, k + 0x8000));
        send({ ok: true, b64: btoa(bin) });
      }
    } catch (e) { send({ ok: false, error: String(e) }); }
  })();
  return true;
});
