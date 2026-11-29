#!/bin/bash

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Open in Folio
# @raycast.mode silent
# @raycast.packageName Folio

# Optional parameters:
# @raycast.icon 📄
# @raycast.description Open the file selected in Finder in Folio's editor.

exec /usr/bin/osascript -l JavaScript - <<'JXA'
function run() {
  const finder = Application("Finder");
  const item = finder.selection()[0];
  if (!item) return "Select a file in Finder first";
  const path = decodeURIComponent(item.url()).replace(/^file:\/\//, "");
  const app = Application.currentApplication();
  app.includeStandardAdditions = true;
  app.openLocation("folio://open?path=" + encodeURIComponent(path));
}
JXA
