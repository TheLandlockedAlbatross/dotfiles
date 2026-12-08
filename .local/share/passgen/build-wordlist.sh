#!/usr/bin/env bash
# Rebuild words-scowl95-4-12.txt from SCOWL 2020.12.07 and print its sha256.
# The result must match PINNED_SHA256 in ~/.local/bin/passgen; if you change
# the list on purpose, update the pin there too.
#
# Source: http://wordlist.aspell.net (SCOWL), licence in SCOWL-Copyright.txt.
# Selection: every *-words.* list in final/ (all sizes up to 95, American,
# British, British-z, Canadian, Australian, variants 1-3). Not included:
# proper names, upper (capitalised) words, abbreviations, contractions,
# roman numerals, hacker slang. Filter: ASCII letters only, 4 to 12 long,
# lowercased, deduplicated.
set -euo pipefail
URL=https://downloads.sourceforge.net/project/wordlist/SCOWL/2020.12.07/scowl-2020.12.07.tar.gz
TAR_SHA=5587667caa20c4891390c2d42dbb4d5c4c3f41bee77af1457ece3ba23fb859cc
out=${1:-words-scowl95-4-12.txt}
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
curl -sSfL -o "$work/scowl.tar.gz" "$URL"
echo "$TAR_SHA  $work/scowl.tar.gz" | sha256sum -c --quiet
mkdir "$work/x"; tar -xzf "$work/scowl.tar.gz" -C "$work/x"
cat "$work"/x/*/final/*-words.* | iconv -f ISO-8859-1 -t UTF-8 |
  LC_ALL=C grep -E '^[A-Za-z]{4,12}$' | tr 'A-Z' 'a-z' | LC_ALL=C sort -u >"$out"
wc -l <"$out"
sha256sum "$out"
