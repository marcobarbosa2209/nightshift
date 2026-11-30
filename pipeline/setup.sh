#!/usr/bin/env bash
# Creates pipeline/.venv, installs requirements and the Playwright Chromium fallback.
set -euo pipefail
cd "$(dirname "$0")"
python3 -m venv .venv
.venv/bin/python -m pip install --upgrade pip
.venv/bin/python -m pip install -r requirements.txt
.venv/bin/python -m playwright install chromium
mkdir -p logs reports state browser-profile
echo "Setup done. Next: ollama pull gpt-oss:20b ; ollama pull qwen2.5:7b ; .venv/bin/python run_night.py --dry-run --limit 3"
