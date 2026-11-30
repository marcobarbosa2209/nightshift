"""Minimal Composio client over the MCP endpoint (works with the consumer 'ck_' key in COMPOSIO_API_KEY).
Never logs the key. call(tool, args) -> parsed JSON result of the MCP tool."""
import json
import os

import requests
from dotenv import load_dotenv

load_dotenv(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".env"))

URL = "https://connect.composio.dev/mcp"
_sess = {}
CALLS = 0          # billable-ish tool executions this process made (execute / workbench); run_night stores it in runs.composio_calls


class ComposioError(RuntimeError):
    pass


def _headers():
    k = os.environ.get("COMPOSIO_API_KEY", "").strip()
    if not k:
        raise ComposioError("COMPOSIO_API_KEY empty")
    h = {"x-consumer-api-key": k, "Accept": "application/json, text/event-stream", "Content-Type": "application/json"}
    if _sess.get("id"):
        h["Mcp-Session-Id"] = _sess["id"]
    return h


def _parse(r):
    if r.status_code in (401, 403):
        raise PermissionError(f"Composio {r.status_code} (key invalid)")
    if r.status_code >= 400:
        raise ComposioError(f"Composio HTTP {r.status_code}: {r.text[:150]}")
    r.encoding = "utf-8"
    txt = r.text
    if "data:" in txt:
        datas = [l[5:].strip() for l in txt.splitlines() if l.startswith("data:")]
        txt = datas[-1] if datas else "{}"
    return json.loads(txt) if txt.strip() else {}


def _rpc(method, params=None, rid=1, notify=False):
    body = {"jsonrpc": "2.0", "method": method, "params": params or {}}
    if not notify:
        body["id"] = rid
    r = requests.post(URL, headers=_headers(), json=body, timeout=180)
    if r.headers.get("Mcp-Session-Id"):
        _sess["id"] = r.headers["Mcp-Session-Id"]
    return None if notify else _parse(r)


def _init():
    if _sess.get("ok"):
        return
    _rpc("initialize", {"protocolVersion": "2025-03-26", "capabilities": {},
                        "clientInfo": {"name": "nightshift", "version": "1"}})
    _rpc("notifications/initialized", notify=True)
    _sess["ok"] = True


def call(tool, args=None):
    _init()
    d = _rpc("tools/call", {"name": tool, "arguments": args or {}}, rid=2)
    if "error" in d:
        raise ComposioError(str(d["error"])[:300])
    res = d.get("result", {})
    out = []
    for c in res.get("content", []):
        if c.get("type") == "text":
            out.append(c["text"])
    txt = "\n".join(out)
    try:
        parsed = json.loads(txt)
    except Exception:
        parsed = {"text": txt}
    if res.get("isError"):
        raise ComposioError(str(parsed)[:300])
    return parsed


def list_tools():
    _init()
    return _rpc("tools/list", rid=3).get("result", {}).get("tools", [])


def session_id():
    if not _sess.get("sid"):
        r = call("COMPOSIO_SEARCH_TOOLS", {"queries": [{"use_case": "gmail"}], "session": {"generate_id": True}})
        _sess["sid"] = (r.get("data") or {}).get("session", {}).get("id") or "cell"
    return _sess["sid"]


def _unwrap(x):
    """Peel {'data':...,'successful':...} / {'response':...} wrappers down to the payload."""
    for _ in range(4):
        if isinstance(x, dict) and set(x) & {"response", "data"} and not set(x) & {"messages", "labels", "jobs", "results"}:
            nxt = x.get("response") if "response" in x else x.get("data")
            if nxt is None:
                break
            x = nxt
        else:
            break
    return x


def execute(slug, args, account=None):
    """Run one app tool. Returns the payload (dict). Raises ComposioError with the tool's error text."""
    global CALLS
    CALLS += 1
    item = {"tool_slug": slug, "arguments": args}
    if account:
        item["account"] = account
    try:
        r = call("COMPOSIO_MULTI_EXECUTE_TOOL", {"tools": [item], "sync_response_to_workbench": False,
                                                 "session_id": session_id()})
    except ComposioError as e:
        raise ComposioError(str(e)[:400])
    res = (r.get("data") or {}).get("results") or [{}]
    one = res[0]
    if one.get("error"):
        raise ComposioError(str(one["error"])[:300])
    payload = one.get("response", one)
    if isinstance(payload, dict) and payload.get("successful") is False:
        raise ComposioError(str(payload.get("error"))[:300])
    return _unwrap(payload)


def workbench(code, thought="run helper"):
    global CALLS
    CALLS += 1
    r = call("COMPOSIO_REMOTE_WORKBENCH", {"code_to_execute": code, "thought": thought, "session_id": session_id()})
    return r


def upload_file(path):
    """Upload a local file to Composio storage (via the remote workbench) and return {name, mimetype, s3key}
    for file_uploadable fields such as GMAIL_SEND_EMAIL.attachment."""
    import base64
    import mimetypes
    import re
    from pathlib import Path
    p = Path(path)
    mime = mimetypes.guess_type(p.name)[0] or "application/octet-stream"
    b64 = base64.b64encode(p.read_bytes()).decode()
    code = ("import base64\n"
            f"open('/home/user/{p.name}', 'wb').write(base64.b64decode('{b64}'))\n"
            f"res, err = upload_local_file('/home/user/{p.name}')\n"
            "d = (res or {}).get('data', res) if isinstance(res, dict) else {}\n"
            "print('S3KEY=' + str((d or {}).get('s3key')) + ' ERR=' + str(err))\n")
    r = workbench(code, "upload resume pdf for email attachment")
    out = ((r.get("data") or {}).get("stdout") or "")
    m = re.search(r"S3KEY=(\S+)", out)
    if not m or m.group(1) == "None":
        raise ComposioError("upload gave no s3key: " + str(r)[:300])
    return {"name": p.name, "mimetype": mime, "s3key": m.group(1)}
