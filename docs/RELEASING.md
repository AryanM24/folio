# Releasing

1. Update `VERSION` (semantic versioning) and move the `Unreleased` entries in `CHANGELOG.md` under the new version with today's date.
2. Run the checks:

   ```sh
   make test
   make launch-time        # launch and quit must both stay under 1 s
   ```

3. Store your notarization credentials once (use an app-specific password from appleid.apple.com):

   ```sh
   xcrun notarytool store-credentials folio --apple-id <you@example.com> --team-id <TEAMID>
   ```

4. Build, sign with your Developer ID, notarize, staple and package. This writes the versioned zip and disk image, the unversioned `Folio.dmg` and `SHA256SUMS.txt` to `build/`:

   ```sh
   SIGN_ID="Developer ID Application: <Name> (<TEAMID>)" NOTARY_PROFILE=folio make release
   V=$(cat VERSION)
   ```

   `security find-identity -v -p codesigning` lists your identities. Without `NOTARY_PROFILE` the build is signed but not notarized, and the script warns you.

5. Check it opens without a Gatekeeper warning: `spctl --assess --type execute -v build/Folio.app` should say `source=Notarized Developer ID`.

6. Tag and publish:

   ```sh
   git tag "v$V" && git push --tags
   gh release create "v$V" "build/Folio-$V.dmg" "build/Folio-$V.zip" build/Folio.dmg build/SHA256SUMS.txt \
     --title "Folio $V" --notes-file <(sed -n "/## \[$V\]/,/## \[/p" CHANGELOG.md | sed '$d')
   ```

The landing page's Download button points at `releases/latest/download/Folio.dmg`, so it picks up the new build automatically. Keep uploading the unversioned `Folio.dmg`.

Until a release is notarized (step 4), say so in the release notes and keep the README's *Install* section and the website's FAQ answer, which explain **Open Anyway**. Once one is, remove both.
