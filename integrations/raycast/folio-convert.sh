#!/bin/bash

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Convert with Folio
# @raycast.mode silent
# @raycast.packageName Folio

# Optional parameters:
# @raycast.icon 🔄
# @raycast.argument1 { "type": "text", "placeholder": "to (png, pdf, mp4…)", "optional": true }
# @raycast.description Open Folio's Convert panel for the files selected in Finder.

# Opens folio://convert; Folio shows the panel and nothing runs until you click Convert.
exec /usr/bin/osascript -l JavaScript - "$1" <<'JXA'
function run(argv) {
  const finder = Application("Finder");
  const paths = finder.selection().map(item => decodeURIComponent(item.url()).replace(/^file:\/\//, ""));
  if (paths.length === 0) return "Select files in Finder first";
  let link = "folio://convert?" + paths.map(p => "path=" + encodeURIComponent(p)).join("&");
  if (argv[0]) link += "&to=" + encodeURIComponent(argv[0]);
  const app = Application.currentApplication();
  app.includeStandardAdditions = true;
  app.openLocation(link);
}
JXA
