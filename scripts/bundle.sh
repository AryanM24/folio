#!/usr/bin/env bash
# Assembles Folio.app from a SwiftPM build. Xcode isn't required.
#
#   scripts/bundle.sh [debug|release]
#
# Output: build/Folio.app (ad-hoc signed, hardened runtime). For distribution,
# re-sign with a Developer ID and notarize; see docs/RELEASING.md.
set -euo pipefail

CONFIG="${1:-release}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="$(cat "$ROOT/VERSION")"
BUILD="$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || echo 1)"
APP="$ROOT/build/Folio.app"

# SWIFT_JOBS=2 caps parallel compiles on a Mac short of memory.
JOBS="${SWIFT_JOBS:+--jobs $SWIFT_JOBS}"
swift build --package-path "$ROOT" -c "$CONFIG" $JOBS --product Folio
swift build --package-path "$ROOT" -c "$CONFIG" $JOBS --product folio-cli
BIN_DIR="$(swift build --package-path "$ROOT" -c "$CONFIG" --show-bin-path)"
BIN="$BIN_DIR/Folio"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Folio"
# The `folio` command and MCP server. Helpers/, not MacOS/: `folio` and `Folio` would be
# the same file on a case-insensitive volume.
cp "$BIN_DIR/folio-cli" "$APP/Contents/Helpers/folio"
sed -e "s/\$(VERSION)/$VERSION/" -e "s/\$(BUILD)/$BUILD/" "$ROOT/Resources/Info.plist" > "$APP/Contents/Info.plist"

# Finder Quick Actions / Services, generated from the tool catalog in code.
"$BIN" --services-json > "$ROOT/build/services.json"
python3 - "$APP/Contents/Info.plist" "$ROOT/build/services.json" <<'PY'
import json, plistlib, sys
plist_path, services_path = sys.argv[1], sys.argv[2]
with open(plist_path, "rb") as f: info = plistlib.load(f)
with open(services_path) as f: info["NSServices"] = json.load(f)
with open(plist_path, "wb") as f: plistlib.dump(info, f)
PY

# App icon, rendered from code and cached between builds.
ICONSET="$ROOT/build/AppIcon.iconset"
if [[ ! -f "$ROOT/build/AppIcon.icns" || "$ROOT/scripts/make-icon.swift" -nt "$ROOT/build/AppIcon.icns" ]]; then
  swift "$ROOT/scripts/make-icon.swift" "$ICONSET" >/dev/null
  iconutil -c icns "$ICONSET" -o "$ROOT/build/AppIcon.icns"
fi
cp "$ROOT/build/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

# The agent panel's Mastra agent, bundled into one file that the person's own Node runs.
AGENT_JS="$ROOT/build/agent/folio-agent.mjs"
if [[ ! -f "$AGENT_JS" || -n "$(find "$ROOT/agent/src" "$ROOT/agent/package-lock.json" -newer "$AGENT_JS" 2>/dev/null)" ]]; then
  if command -v npm >/dev/null; then
    (cd "$ROOT/agent" && npm ci --silent --no-audit --no-fund && npm run --silent build >/dev/null)
  else
    echo "warning: npm not found, so the agent panel isn't bundled" >&2
  fi
fi
if [[ -f "$AGENT_JS" ]]; then
  mkdir -p "$APP/Contents/Resources/Agent"
  cp "$AGENT_JS" "$APP/Contents/Resources/Agent/folio-agent.mjs"
fi

# Sign inside out: the helper first, then the app that seals it.
codesign --force --options runtime --identifier app.folio.Folio.cli --sign - "$APP/Contents/Helpers/folio" 2>/dev/null
codesign --force --options runtime --entitlements "$ROOT/Resources/Folio.entitlements" --sign - "$APP" 2>/dev/null
codesign --verify --deep --strict "$APP"
echo "Built $APP ($VERSION, build $BUILD, $CONFIG)"
