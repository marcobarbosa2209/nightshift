"""Ollama /api/chat client with JSON output, timeouts and retries."""
import json
import re
import shutil
import subprocess
import time

import requests

from common import OLLAMA_HOST, log


def ensure_ollama(wait=30):
    """Make sure `ollama serve` answers; start it if not. Returns True when up."""
    def up():
        try:
            return requests.get(OLLAMA_HOST + "/api/tags", timeout=3).ok
        except Exception:
            return False
    if up():
        return True
    exe = shutil.which("ollama") or "/opt/homebrew/bin/ollama"
    log.info("Ollama not responding, starting `ollama serve`")
    try:
        subprocess.Popen([exe, "serve"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    except Exception as e:
        log.error("cannot start ollama: %s", e)
        return False
    for _ in range(wait):
        time.sleep(1)
        if up():
            return True
    return False


def _parse_json(text):
    text = (text or "").strip()
    try:
        return json.loads(text)
    except Exception:
        m = re.search(r"\{.*\}", text, re.S)
        if m:
            return json.loads(m.group(0))
        raise


def chat_json(model, system, user, timeout=300, retries=2, num_ctx=8192, temperature=0.2):
    """Returns a parsed dict, or None after all retries fail."""
    body = {"model": model, "stream": False, "format": "json",
            "messages": [{"role": "system", "content": system}, {"role": "user", "content": user}],
            "options": {"temperature": temperature, "num_ctx": num_ctx}}
    for attempt in range(retries + 1):
        try:
            r = requests.post(OLLAMA_HOST + "/api/chat", json=body, timeout=timeout)
            r.raise_for_status()
            return _parse_json(r.json()["message"]["content"])
        except Exception as e:
            log.warning("llm %s attempt %d failed: %s", model, attempt + 1, str(e)[:150])
            time.sleep(2 * (attempt + 1))
    return None


def chat_text(model, system, user, timeout=600, retries=2, num_ctx=8192, temperature=0.4):
    body = {"model": model, "stream": False,
            "messages": [{"role": "system", "content": system}, {"role": "user", "content": user}],
            "options": {"temperature": temperature, "num_ctx": num_ctx}}
    for attempt in range(retries + 1):
        try:
            r = requests.post(OLLAMA_HOST + "/api/chat", json=body, timeout=timeout)
            r.raise_for_status()
            return r.json()["message"]["content"].strip()
        except Exception as e:
            log.warning("llm %s text attempt %d failed: %s", model, attempt + 1, str(e)[:150])
            time.sleep(2 * (attempt + 1))
    return None
