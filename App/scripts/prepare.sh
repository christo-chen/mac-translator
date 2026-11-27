#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/platform-target.sh"
app_dir="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$app_dir/build/ModuleCache" "$app_dir/Resources"
database="$app_dir/Resources/ecdict.sqlite"
schema_source="$app_dir/Sources/Engines/ChineseReverseIndex.swift"
schema_version=$(sed -n 's/.*static let schemaVersion = \([0-9][0-9]*\).*/\1/p' "$schema_source")
valid_database=false
if [[ -f "$database" ]]; then
  stored_version=$(sqlite3 -readonly "$database" 'PRAGMA user_version;' 2>/dev/null || true)
  stored_table=$(sqlite3 -readonly "$database" "SELECT count(*) FROM sqlite_master WHERE type='table' AND name='chinese_reverse';" 2>/dev/null || true)
  if [[ "$stored_version" == "$schema_version" && "$stored_table" == "1" ]]; then valid_database=true; fi
fi
if [[ "$valid_database" != true ]]; then
  csv="${ECDICT_CSV:-$app_dir/build/downloads/ecdict.csv}"
  if [[ ! -f "$csv" ]]; then
    if [[ -n "${ECDICT_CSV:-}" ]]; then
      echo '指定的 ECDICT CSV 不存在。' >&2; exit 1
    fi
    bash "$app_dir/scripts/download-ecdict.sh" "$csv"
  fi
  xcrun --sdk macosx swiftc -O -target "$translator_swift_target" -module-cache-path "$app_dir/build/ModuleCache" "$schema_source" "$app_dir/Tools/ImportECDICT.swift" -o "$app_dir/build/import-ecdict"
  # Build next to the destination; only replace the old database after a successful import.
  staging=$(mktemp "$database.rebuild.XXXXXX")
  rm -f "$staging"
  trap 'rm -f "$staging" "$staging-journal"' EXIT
  "$app_dir/build/import-ecdict" "$csv" "$staging" > "$app_dir/build/import-results.json"
  mv -f "$staging" "$database"
  trap - EXIT
fi
# Open dictionaries have independent schemas; imports replace resources only after validation.
python3 "$app_dir/Tools/OpenDictionaryBuild.py" --app "$app_dir"
# Distribution notices are generated from the repository's canonical public files.
if [[ -f "$app_dir/../LICENSE" && -f "$app_dir/../THIRD_PARTY_NOTICES.md" ]]; then
  mkdir -p "$app_dir/Resources/Licenses"
  if ! cmp -s "$app_dir/../LICENSE" "$app_dir/Resources/Licenses/APP-MIT.txt"; then
    cp "$app_dir/../LICENSE" "$app_dir/Resources/Licenses/APP-MIT.txt"
  fi
  if ! cmp -s "$app_dir/../THIRD_PARTY_NOTICES.md" "$app_dir/Resources/Licenses/THIRD_PARTY_NOTICES.md"; then
    cp "$app_dir/../THIRD_PARTY_NOTICES.md" "$app_dir/Resources/Licenses/THIRD_PARTY_NOTICES.md"
  fi
fi
# App icon: generated from Tools/MakeAppIcon.swift; regenerated when the tool changes.
icon="$app_dir/Resources/AppIcon.icns"
if [[ ! -f "$icon" || "$app_dir/Tools/MakeAppIcon.swift" -nt "$icon" ]]; then
  iconset="$app_dir/build/AppIcon.iconset"
  rm -rf "$iconset"
  xcrun --sdk macosx swiftc -O -target "$translator_swift_target" -module-cache-path "$app_dir/build/ModuleCache" "$app_dir/Tools/MakeAppIcon.swift" -o "$app_dir/build/make-app-icon"
  next_icon="$app_dir/build/AppIcon.next.icns"
  "$app_dir/build/make-app-icon" "$iconset" "$next_icon"
  mv -f "$next_icon" "$icon"
fi
