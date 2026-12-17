#!/usr/bin/env bash
# Checks the built Mawida BP page against the site list.
#
#   tests/page.sh <page> <packages host> <sites.tsv>
set -euo pipefail
page=$1 packages_host=$2 sites=$3
[ -f "$page" ] || { echo "no Mawida BP page"; exit 1; }
while IFS=$'\t' read -r _ item _ _; do
	item=${item//\{registry\}/030650017690.dkr.ecr.us-east-1.amazonaws.com}
	item=${item//\{region\}/us-east-1}
	item=${item//\{packages\}/$packages_host}
	[ "$(grep -cF "<code>$item</code>" "$page")" -ge 2 ] || { echo "page misses $item in both languages"; exit 1; }
done <"$sites"
grep -q 'id="en"' "$page"
if grep -qE '@(SITES|URL)' "$page"; then echo "placeholders left in the page"; exit 1; fi
[ "$(grep -cF 'install.sh | sh</code>' "$page")" -ge 2 ] || { echo "the install command asks for the link, in both languages"; exit 1; }
if grep -qF "sh -s -- '&lt;" "$page"; then echo "no command puts the link where ps shows it"; exit 1; fi
grep -qF 'curl -x http://' "$page" || { echo "the proxy install command reaches install.sh through the proxy"; exit 1; }
grep -qF -- '--cacert' "$page" || { echo "the proxy install command trusts the proxy's CA"; exit 1; }
