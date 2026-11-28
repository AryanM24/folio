#!/usr/bin/env python3
"""Reads `folio formats --json` on stdin; writes site/formats.json and docs/FORMATS.md.

Usage: folio formats --json | scripts/formats.py ROOT VERSION
"""
import json, sys

FAMILIES = [
    ("pdf", "PDF", "pdf ai"),
    ("document", "Documents, ebooks and mail", "docx doc rtf odt html md txt rtfd webarchive epub eml mbox pptx pages key numbers"),
    ("spreadsheet", "Spreadsheets and data", "xlsx xls ods csv tsv json jsonl sqlite ics vcf gpx kml geojson plist xml toml json5"),
    ("image", "Images", "png jpeg heic avif tiff gif bmp jp2 webp jxl raw psd ico icns exr hdr tga pbm apng heics svg dds eps"),
    ("audio", "Audio", "m4a alac flac wav aiff mp3 ogg opus caf aac ac3 w64 m4b mid"),
    ("video", "Video", "mp4 mov m4v ts mpg 3gp dv mkv webm"),
    ("subtitles", "Subtitles", "srt vtt ass"),
    ("archive", "Archives", "zip tar tgz tbz txz gz bz2 xz 7z rar iso cpio xar"),
    ("font", "Fonts", "ttf otf ttc woff woff2"),
    ("3d", "3D models", "usdz usda usdc obj stl ply abc gltf glb"),
]
FAMILY = {f: key for key, _, fs in FAMILIES for f in fs.split()}

root, version = sys.argv[1], sys.argv[2]
data = json.load(sys.stdin)
pairs = {}
for p in data["pairs"]:
    pairs.setdefault(p["from"], []).append({k: p[k] for k in ("to", "fidelity", "lossless_available", "drops") if k in p})
missing = sorted(set(pairs) - set(FAMILY))
if missing:  # a new source format needs a family here before it can be published
    sys.exit(f"scripts/formats.py: no family for {', '.join(missing)}")

site = {"version": version, "pairs": [{"from": f, "family": FAMILY[f], "targets": pairs[f]}
                                      for _, _, fs in FAMILIES for f in fs.split() if f in pairs]}
with open(f"{root}/site/formats.json", "w") as out:
    json.dump(site, out, separators=(",", ":"))
    out.write("\n")


def cell(t):
    if t["lossless_available"] or t["fidelity"] == "lossless":
        return f"**{t['to']}**"
    return f"*{t['to']}*" if t["fidelity"] == "content_only" else t["to"]


n_pairs = sum(len(v) for v in pairs.values())
lines = [
    "# Formats",
    "",
    f"Every conversion Folio {version} does: {len(pairs)} source formats and {n_pairs} pairs. "
    "This page is generated from `folio formats --json` by `scripts/site-data.sh`, so don't edit it by hand.",
    "",
    "- **Bold**: can be lossless. Pick the Lossless quality and Folio checks the result.",
    "- Plain: visually lossless or smaller with some loss, depending on the quality.",
    "- *Italic*: content only. Text and data come across; layout, images or formatting may not.",
    "",
    "`folio formats --json` also lists what each pair drops.",
    "",
]
for key, title, fs in FAMILIES:
    rows = [f for f in fs.split() if f in pairs]
    if not rows:
        continue
    lines += [f"## {title}", "", "| From | To |", "| --- | --- |"]
    lines += [f"| {f} | {', '.join(cell(t) for t in pairs[f])} |" for f in rows]
    lines.append("")
with open(f"{root}/docs/FORMATS.md", "w") as out:
    out.write("\n".join(lines))
print(f"Wrote site/formats.json and docs/FORMATS.md ({len(pairs)} sources, {n_pairs} pairs)")
