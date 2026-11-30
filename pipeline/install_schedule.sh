#!/usr/bin/env bash
# Installs the two launchd jobs. NOT run automatically: run it yourself when you are ready.
set -euo pipefail
cd "$(dirname "$0")"
DEST="$HOME/Library/LaunchAgents"
mkdir -p "$DEST" logs
for n in com.marco.ollama com.marco.jobpipeline; do
  sed "s#/path/to/nightshift/pipeline#$PWD#g" "$n.plist" > "$DEST/$n.plist"   # the committed plist uses a placeholder path
  launchctl bootout "gui/$(id -u)/$n" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$DEST/$n.plist"
  echo "loaded $n"
done
echo "Pipeline runs daily at 01:00. To keep the Mac awake for it (optional):"
echo "  sudo pmset repeat wakeorpoweron MTWRFSU 00:55:00"
echo "Remove: launchctl bootout gui/\$(id -u)/com.marco.jobpipeline ; same for com.marco.ollama"
