#!/bin/bash
# Fetch only source CSV; a failed download or invalid CSV never replaces the cache.
set -euo pipefail
unset DEEPSEEK_API_KEY CLOUDFLARE_API_TOKEN CLOUDFLARE_API_KEY CF_API_TOKEN CF_API_KEY
app_dir="$(cd "$(dirname "$0")/.." && pwd)"
destination="${1:-$app_dir/build/downloads/ecdict.csv}"
mkdir -p "$(dirname "$destination")"
staging=$(mktemp "$destination.download.XXXXXX")
trap 'rm -f "$staging"' EXIT
curl --fail --location --silent --show-error --connect-timeout 15 --max-time 300 \
  https://raw.githubusercontent.com/skywind3000/ECDICT/master/ecdict.csv -o "$staging"
python3 - "$staging" <<'PY'
import csv,sys
try:
    with open(sys.argv[1],encoding='utf-8-sig',newline='') as f:
        reader=csv.DictReader(f)
        if not {'word','phonetic','translation','exchange'}.issubset(reader.fieldnames or []): raise ValueError()
        count=sum(1 for row in reader if row.get('word'))
        if not 100000 <= count <= 2000000: raise ValueError()
except (OSError,UnicodeError,csv.Error,ValueError):
    print('ECDICT CSV integrity check failed; previous source retained.',file=sys.stderr);sys.exit(1)
print('ECDICT source verified; entries:',count)
PY
mv -f "$staging" "$destination"
