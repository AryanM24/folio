# Formats

Every conversion Folio 0.2.0 does: 111 source formats and 1047 pairs. This page is generated from `folio formats --json` by `scripts/site-data.sh`, so don't edit it by hand.

- **Bold**: can be lossless. Pick the Lossless quality and Folio checks the result.
- Plain: visually lossless or smaller with some loss, depending on the quality.
- *Italic*: content only. Text and data come across; layout, images or formatting may not.

`folio formats --json` also lists what each pair drops.

## PDF

| From | To |
| --- | --- |
| pdf | **pdf**, **png**, jpeg, heic, **tiff**, *txt*, *md*, *docx*, *rtf* |
| ai | **pdf**, **png**, jpeg, heic, **tiff**, *txt*, *md*, *docx*, *rtf* |

## Documents, ebooks and mail

| From | To |
| --- | --- |
| docx | pdf, rtf, odt, html, *md*, *txt*, rtfd, webarchive, *epub* |
| doc | pdf, docx, rtf, odt, html, *md*, *txt*, rtfd, webarchive, *epub* |
| rtf | pdf, docx, odt, html, *md*, *txt*, rtfd, webarchive, *epub* |
| odt | pdf, docx, rtf, html, *md*, *txt*, rtfd, webarchive, *epub* |
| html | pdf, docx, rtf, odt, *md*, *txt*, rtfd, webarchive, *epub* |
| md | pdf, docx, rtf, odt, html, **txt**, rtfd, webarchive, *epub* |
| txt | pdf, docx, rtf, odt, html, **md**, rtfd, webarchive, *epub* |
| rtfd | pdf, docx, rtf, odt, html, *md*, *txt*, webarchive, *epub* |
| webarchive | pdf, docx, rtf, odt, html, *md*, *txt*, rtfd, *epub* |
| epub | pdf, docx, rtf, odt, html, *md*, *txt*, rtfd, webarchive |
| eml | pdf, docx, rtf, odt, html, *md*, *txt*, **zip** |
| mbox | pdf, docx, rtf, odt, html, *md*, *txt*, **eml** |
| pptx | *md*, *txt* |
| pages | pdf, jpeg |
| key | pdf, jpeg |
| numbers | pdf, jpeg |

## Spreadsheets and data

| From | To |
| --- | --- |
| xlsx | **ods**, *csv*, *tsv*, *json*, *jsonl*, *sqlite*, *html*, *md*, *ics*, *vcf*, *gpx*, *kml*, *geojson* |
| xls | *xlsx*, *ods*, *csv*, *tsv*, *json*, *jsonl*, *sqlite*, *html*, *md* |
| ods | **xlsx**, *csv*, *tsv*, *json*, *jsonl*, *sqlite*, *html*, *md*, *ics*, *vcf*, *gpx*, *kml*, *geojson* |
| csv | **xlsx**, **ods**, **tsv**, *json*, *jsonl*, *sqlite*, *html*, *md*, *ics*, *vcf*, *gpx*, *kml*, *geojson* |
| tsv | **xlsx**, **ods**, **csv**, *json*, *jsonl*, *sqlite*, *html*, *md*, *ics*, *vcf*, *gpx*, *kml*, *geojson* |
| json | **xlsx**, **ods**, *csv*, *tsv*, *jsonl*, *sqlite*, *html*, *md*, *ics*, *vcf*, *gpx*, *kml*, *geojson*, **plist**, **toml**, *xml* |
| jsonl | *xlsx*, *ods*, *csv*, *tsv*, *json*, *sqlite*, *html*, *md* |
| sqlite | *xlsx*, *ods*, *csv*, *tsv*, *json*, *jsonl*, *html*, *md* |
| ics | *xlsx*, *ods*, *csv*, *tsv*, *json*, *jsonl*, *sqlite*, *html*, *md* |
| vcf | *xlsx*, *ods*, *csv*, *tsv*, *json*, *jsonl*, *sqlite*, *html*, *md* |
| gpx | *xlsx*, *ods*, *csv*, *tsv*, *json*, *jsonl*, *sqlite*, *html*, *md*, *kml*, *geojson* |
| kml | *xlsx*, *ods*, *csv*, *tsv*, *json*, *jsonl*, *sqlite*, *html*, *md*, *gpx*, *geojson* |
| geojson | *xlsx*, *ods*, *csv*, *tsv*, *json*, *jsonl*, *sqlite*, *html*, *md*, *gpx*, *kml* |
| plist | **json**, **xml**, **plist** |
| xml | **json**, **plist**, **xml** |
| toml | **json** |
| json5 | **json** |

## Images

| From | To |
| --- | --- |
| png | **png**, jpeg, heic, avif, **tiff**, gif, **bmp**, **jp2**, **psd**, **ico**, **icns**, **exr**, **tga**, **pbm**, **apng**, heics, **pdf** |
| jpeg | **png**, **jpeg**, heic, avif, **tiff**, gif, **bmp**, **jp2**, **psd**, **ico**, **icns**, **exr**, **tga**, **pbm**, **apng**, heics, **pdf** |
| heic | **png**, jpeg, **heic**, avif, **tiff**, gif, **bmp**, **jp2**, **psd**, **ico**, **icns**, **exr**, **tga**, **pbm**, **apng**, heics, pdf |
| avif | **png**, jpeg, heic, **avif**, **tiff**, gif, **bmp**, **jp2**, **psd**, **ico**, **icns**, **exr**, **tga**, **pbm**, **apng**, heics, pdf |
| tiff | **png**, jpeg, heic, avif, **tiff**, gif, **bmp**, **jp2**, **psd**, **ico**, **icns**, **exr**, **tga**, **pbm**, **apng**, heics, pdf |
| gif | **png**, jpeg, heic, avif, **tiff**, **gif**, **bmp**, **jp2**, **psd**, **ico**, **icns**, **exr**, **tga**, **pbm**, **apng**, heics, pdf |
| bmp | **png**, jpeg, heic, avif, **tiff**, gif, **bmp**, **jp2**, **psd**, **ico**, **icns**, **exr**, **tga**, **pbm**, **apng**, heics, pdf |
| jp2 | **png**, jpeg, heic, avif, **tiff**, gif, **bmp**, **jp2**, **psd**, **ico**, **icns**, **exr**, **tga**, **pbm**, **apng**, heics, pdf |
| webp | **png**, jpeg, heic, avif, **tiff**, gif, **bmp**, **jp2**, **psd**, **ico**, **icns**, **exr**, **tga**, **pbm**, **apng**, heics, pdf |
| jxl | **png**, jpeg, heic, avif, **tiff**, gif, **bmp**, **jp2**, **psd**, **ico**, **icns**, **exr**, **tga**, **pbm**, **apng**, heics, pdf |
| raw | **png**, jpeg, heic, avif, **tiff**, gif, **bmp**, **jp2**, **psd**, **ico**, **icns**, **exr**, **tga**, **pbm**, **apng**, heics, pdf |
| psd | **png**, jpeg, heic, avif, **tiff**, gif, **bmp**, **jp2**, **psd**, **ico**, **icns**, **exr**, **tga**, **pbm**, **apng**, heics, pdf |
| ico | **png**, jpeg, heic, avif, **tiff**, gif, **bmp**, **jp2**, **psd**, **ico**, **icns**, **exr**, **tga**, **pbm**, **apng**, heics, pdf |
| icns | **png**, jpeg, heic, avif, **tiff**, gif, **bmp**, **jp2**, **psd**, **ico**, **icns**, **exr**, **tga**, **pbm**, **apng**, heics, pdf |
| exr | png, jpeg, heic, avif, **tiff**, gif, bmp, jp2, psd, **ico**, **icns**, **exr**, tga, pbm, apng, heics, pdf |
| hdr | png, jpeg, heic, avif, **tiff**, gif, bmp, jp2, psd, **ico**, **icns**, **exr**, tga, pbm, apng, heics, pdf |
| tga | **png**, jpeg, heic, avif, **tiff**, gif, **bmp**, **jp2**, **psd**, **ico**, **icns**, **exr**, **tga**, **pbm**, **apng**, heics, pdf |
| pbm | **png**, jpeg, heic, avif, **tiff**, gif, **bmp**, **jp2**, **psd**, **ico**, **icns**, **exr**, **tga**, **pbm**, **apng**, heics, pdf |
| apng | **png**, jpeg, heic, avif, **tiff**, gif, **bmp**, **jp2**, **psd**, **ico**, **icns**, **exr**, **tga**, **pbm**, **apng**, heics, pdf |
| heics | **png**, jpeg, heic, avif, **tiff**, gif, **bmp**, **jp2**, **psd**, **ico**, **icns**, **exr**, **tga**, **pbm**, **apng**, **heics**, pdf |
| svg | png, jpeg, heic, avif, tiff, gif, bmp, jp2, psd, ico, icns, exr, tga, pbm, apng, heics, **pdf** |
| dds | **png**, jpeg, heic, avif, **tiff**, gif, **bmp**, **jp2**, **psd**, **ico**, **icns**, **exr**, **tga**, **pbm**, **apng**, heics, pdf |
| eps | png, jpeg, heic, avif, tiff, gif, bmp, jp2, psd, ico, icns, exr, tga, pbm, apng, heics, pdf |

## Audio

| From | To |
| --- | --- |
| m4a | m4a, m4b, opus, **alac**, **flac**, **wav**, **aiff**, **caf** |
| alac | m4a, m4b, opus, **flac**, **wav**, **aiff**, **caf** |
| flac | m4a, m4b, opus, **alac**, **wav**, **aiff**, **caf** |
| wav | m4a, m4b, opus, **alac**, **flac**, **aiff**, **caf** |
| aiff | m4a, m4b, opus, **alac**, **flac**, **wav**, **caf** |
| mp3 | m4a, m4b, opus, **alac**, **flac**, **wav**, **aiff**, **caf** |
| ogg | m4a, m4b, opus, **alac**, **flac**, **wav**, **aiff**, **caf** |
| opus | m4a, m4b, **alac**, **flac**, **wav**, **aiff**, **caf** |
| caf | m4a, m4b, opus, **alac**, **flac**, **wav**, **aiff** |
| aac | m4a, m4b, opus, **alac**, **flac**, **wav**, **aiff**, **caf** |
| ac3 | m4a, m4b, opus, **alac**, **flac**, **wav**, **aiff**, **caf** |
| w64 | m4a, m4b, opus, **alac**, **flac**, **wav**, **aiff**, **caf** |
| m4b | m4a, opus, **alac**, **flac**, **wav**, **aiff**, **caf** |
| mid | m4a, alac, flac, wav, aiff, caf |

## Video

| From | To |
| --- | --- |
| mp4 | mp4, **mov**, **m4v**, **3gp**, prores, **m4a**, **wav**, gif, **srt**, **vtt** |
| mov | mov, **mp4**, **m4v**, **3gp**, prores, **m4a**, **wav**, gif, **srt**, **vtt** |
| m4v | m4v, **mp4**, **mov**, **3gp**, prores, **m4a**, **wav**, gif, **srt**, **vtt** |
| ts | **mp4**, **mov**, **m4v**, **3gp**, prores, **m4a**, **wav**, gif, **srt**, **vtt** |
| mpg | **mp4**, **mov**, **m4v**, **3gp**, prores, **m4a**, **wav**, gif, **srt**, **vtt** |
| 3gp | 3gp, **mp4**, **mov**, **m4v**, prores, **m4a**, **wav**, gif, **srt**, **vtt** |
| dv | **mp4**, **mov**, **m4v**, **3gp**, prores, **m4a**, **wav**, gif, **srt**, **vtt** |
| mkv | **mp4**, **mov**, **m4v**, **m4a**, **wav**, gif |
| webm | **mp4**, **mov**, **m4v**, **m4a**, **wav**, gif |

## Subtitles

| From | To |
| --- | --- |
| srt | **vtt**, **ass** |
| vtt | **srt**, **ass** |
| ass | srt, vtt |

## Archives

| From | To |
| --- | --- |
| zip | **zip**, **tar**, **tgz**, **tbz**, **txz**, **7z**, **iso**, **cpio**, **xar** |
| tar | **zip**, **tgz**, **tbz**, **txz**, **7z**, **iso**, **cpio**, **xar** |
| tgz | **zip**, **tar**, **tgz**, **tbz**, **txz**, **7z**, **iso**, **cpio**, **xar** |
| tbz | **zip**, **tar**, **tgz**, **tbz**, **txz**, **7z**, **iso**, **cpio**, **xar** |
| txz | **zip**, **tar**, **tgz**, **tbz**, **txz**, **7z**, **iso**, **cpio**, **xar** |
| gz | **gz**, **bz2**, **xz**, **zip**, **tar**, **tgz**, **tbz**, **txz**, **7z**, **iso**, **cpio**, **xar** |
| bz2 | **gz**, **bz2**, **xz**, **zip**, **tar**, **tgz**, **tbz**, **txz**, **7z**, **iso**, **cpio**, **xar** |
| xz | **gz**, **bz2**, **xz**, **zip**, **tar**, **tgz**, **tbz**, **txz**, **7z**, **iso**, **cpio**, **xar** |
| 7z | **zip**, **tar**, **tgz**, **tbz**, **txz**, **7z**, **iso**, **cpio**, **xar** |
| rar | **zip**, **tar**, **tgz**, **tbz**, **txz**, **7z**, **iso**, **cpio**, **xar** |
| iso | **zip**, **tar**, **tgz**, **tbz**, **txz**, **7z**, **cpio**, **xar** |
| cpio | **zip**, **tar**, **tgz**, **tbz**, **txz**, **7z**, **iso**, **xar** |
| xar | **zip**, **tar**, **tgz**, **tbz**, **txz**, **7z**, **iso**, **cpio** |

## Fonts

| From | To |
| --- | --- |
| ttf | **woff**, **woff2** |
| otf | **woff**, **woff2** |
| ttc | **ttf**, **otf**, **woff**, **woff2** |
| woff | **ttf**, **otf**, **woff2** |
| woff2 | **ttf**, **otf**, **woff** |

## 3D models

| From | To |
| --- | --- |
| usdz | usda, usdc, obj, stl, ply, abc |
| usda | usdz, usdc, obj, stl, ply, abc |
| usdc | usdz, usda, obj, stl, ply, abc |
| obj | usdz, usda, usdc, stl, ply, abc |
| stl | usdz, usda, usdc, obj, ply, abc |
| ply | usdz, usda, usdc, obj, stl, abc |
| abc | usdz, usda, usdc, obj, stl, ply |
| gltf | usdz, usda, usdc, obj, stl, ply, abc |
| glb | usdz, usda, usdc, obj, stl, ply, abc |
