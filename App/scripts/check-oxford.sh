#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/platform-target.sh"
app_dir="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$app_dir/build/ModuleCache"
xcrun --sdk macosx swiftc -O -parse-as-library -target "$translator_swift_target" -module-cache-path "$app_dir/build/ModuleCache" "$app_dir"/Sources/Storage/{SQLite,Performance}.swift "$app_dir"/Sources/Engines/{Engine,OxfordDictionary,OxfordRecords,SystemDictionaryStatus}.swift "$app_dir/Sources/Router/TextRouter.swift" "$app_dir/Tools/OxfordCheck.swift" -o "$app_dir/build/check-oxford"
"$app_dir/build/check-oxford"
