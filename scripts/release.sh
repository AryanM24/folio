#!/usr/bin/env bash
# Builds, signs, notarizes and packages a release into build/. Steps 3–5 of docs/RELEASING.md.
#
#   SIGN_ID="Developer ID Application: <Name> (<TEAMID>)" NOTARY_PROFILE=folio scripts/release.sh
#
# NOTARY_PROFILE is a notarytool keychain profile, made once with
#   xcrun notarytool store-credentials folio --apple-id <you@example.com> --team-id <TEAMID>
# Without it the build is signed but not notarized, and the script says so.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
V="$(cat "$ROOT/VERSION")"
APP="$ROOT/build/Folio.app"
: "${SIGN_ID:?set SIGN_ID to your Developer ID Application identity (security find-identity -v -p codesigning)}"

"$ROOT/scripts/bundle.sh" release

# The bundled helper is nested code: sign it before the app.
codesign --force --options runtime --timestamp --identifier app.folio.Folio.cli \
  --sign "$SIGN_ID" "$APP/Contents/Helpers/folio"
codesign --force --options runtime --timestamp \
  --entitlements "$ROOT/Resources/Folio.entitlements" --sign "$SIGN_ID" "$APP"
codesign --verify --deep --strict "$APP"

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  ditto -c -k --keepParent "$APP" "$ROOT/build/Folio-notarize.zip"
  xcrun notarytool submit "$ROOT/build/Folio-notarize.zip" --keychain-profile "$NOTARY_PROFILE" --wait
  rm "$ROOT/build/Folio-notarize.zip"
  xcrun stapler staple "$APP"
  spctl --assess --type execute "$APP"
else
  echo "warning: NOTARY_PROFILE not set, so this build is NOT notarized. Keep the README's Open Anyway note." >&2
fi

ditto -c -k --keepParent "$APP" "$ROOT/build/Folio-$V.zip"
S="$(mktemp -d)"
cp -R "$APP" "$S/" && ln -s /Applications "$S/Applications"
rm -f "$ROOT/build/Folio-$V.dmg"
hdiutil create -volname "Folio $V" -srcfolder "$S" -format UDZO -fs APFS "$ROOT/build/Folio-$V.dmg"
rm -rf "$S"
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  # The disk image is its own download, so it gets its own ticket.
  codesign --force --timestamp --sign "$SIGN_ID" "$ROOT/build/Folio-$V.dmg"
  xcrun notarytool submit "$ROOT/build/Folio-$V.dmg" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$ROOT/build/Folio-$V.dmg"
fi
cp "$ROOT/build/Folio-$V.dmg" "$ROOT/build/Folio.dmg"
(cd "$ROOT/build" && shasum -a 256 "Folio-$V.zip" "Folio-$V.dmg" > SHA256SUMS.txt)
echo "build/Folio-$V.zip, build/Folio-$V.dmg, build/Folio.dmg and build/SHA256SUMS.txt are ready. Publish with step 6 of docs/RELEASING.md."
