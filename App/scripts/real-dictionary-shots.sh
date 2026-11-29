#!/bin/bash
set -euo pipefail
unset DEEPSEEK_API_KEY
script_dir="$(cd "$(dirname "$0")" && pwd)"
exec python3 "$script_dir/real_dictionary_shots.py" "$@"
