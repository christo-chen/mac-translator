#!/bin/bash
set -euo pipefail
unset DEEPSEEK_API_KEY CLOUDFLARE_API_TOKEN CLOUDFLARE_API_KEY CF_API_TOKEN CF_API_KEY
app_dir="$(cd "$(dirname "$0")/.." && pwd)"
exec python3 "$app_dir/Tools/PackageRelease.py" "$@"
