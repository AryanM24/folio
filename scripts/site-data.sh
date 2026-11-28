#!/usr/bin/env bash
# Writes site/formats.json and docs/FORMATS.md from the app's own `folio formats --json`, so the
# landing page and the docs can never promise a conversion the app doesn't do.
# FOLIO=.build/debug/folio-cli scripts/site-data.sh uses a `swift build` binary instead of the app.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FOLIO="${FOLIO:-$ROOT/build/Folio.app/Contents/Helpers/folio}"
[[ -x "$FOLIO" ]] || { echo "Build the app first: make app" >&2; exit 1; }

"$FOLIO" formats --json | python3 "$ROOT/scripts/formats.py" "$ROOT" "$(cat "$ROOT/VERSION")"
