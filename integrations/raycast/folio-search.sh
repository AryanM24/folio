#!/bin/bash

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Search Folio
# @raycast.mode silent
# @raycast.packageName Folio

# Optional parameters:
# @raycast.icon 🔍
# @raycast.argument1 { "type": "text", "placeholder": "search" }
# @raycast.description Open Folio's ⌘K search with this query.

exec /usr/bin/osascript -l JavaScript - "$1" <<'JXA'
function run(argv) {
  if (!argv[0]) return;
  const app = Application.currentApplication();
  app.includeStandardAdditions = true;
  app.openLocation("folio://search?q=" + encodeURIComponent(argv[0]));
}
JXA
