#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/platform-target.sh"
app_dir="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$app_dir/build/ModuleCache"
xcrun --sdk macosx swiftc -O -parse-as-library -target "$translator_swift_target" -module-cache-path "$app_dir/build/ModuleCache" "$app_dir"/Sources/Storage/Performance.swift "$app_dir"/Sources/Storage/SQLite.swift "$app_dir"/Sources/Storage/KeyStore.swift "$app_dir"/Sources/Engines/{Engine,DeepSeekEngine,AIProxy,NetworkTransport,SSEParser,TranslationPrompt}.swift "$app_dir"/Sources/Router/TextRouter.swift "$app_dir/Tools/NetworkCheck.swift" -o "$app_dir/build/check-network"
"$app_dir/build/check-network"
