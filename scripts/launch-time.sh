#!/usr/bin/env bash
# Measures cold launch (process start → first window on screen) and quit time.
# Targets: launch < 1 s, quit < 1 s. Prints both in milliseconds.
set -euo pipefail
APP="$(cd "$(dirname "$0")/.." && pwd)/build/Folio.app"
now() { python3 -c 'import time; print(int(time.time()*1000))'; }
windows() { osascript -e 'tell application "System Events" to count windows of process "Folio"' 2>/dev/null || echo 0; }
quit_and_wait() { osascript -e 'quit app "Folio"' 2>/dev/null || true; while pgrep -x Folio >/dev/null; do sleep 0.02; done; }

quit_and_wait
# Warm-up: macOS scans a freshly built bundle on its first launch, which installed copies never pay.
open "$APP"
until [[ "$(windows)" -gt 0 ]]; do sleep 0.1; done
quit_and_wait
sleep 1
start=$(now)
open "$APP"
until [[ "$(windows)" -gt 0 ]]; do sleep 0.02; done
launch=$(( $(now) - start ))

start=$(now)
osascript -e 'quit app "Folio"'
while pgrep -x Folio >/dev/null; do sleep 0.02; done
quit=$(( $(now) - start ))

echo "launch: ${launch} ms (target < 1000)"
echo "quit:   ${quit} ms (target < 1000)"
[[ $launch -lt 1000 && $quit -lt 1000 ]]
