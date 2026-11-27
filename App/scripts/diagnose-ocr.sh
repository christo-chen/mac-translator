#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/platform-target.sh"
app_dir="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$app_dir/build/ModuleCache"
env -u DEEPSEEK_API_KEY xcrun --sdk macosx swiftc -Onone -parse-as-library -target "$translator_swift_target" -module-cache-path "$app_dir/build/ModuleCache" "$app_dir"/Sources/Storage/SQLite.swift "$app_dir"/Sources/Engines/{Engine,OCREngine}.swift "$app_dir"/Sources/Router/TextRouter.swift "$app_dir/Tests/OCRFixture.swift" "$app_dir/Tools/DiagnoseOCR.swift" -o "$app_dir/build/diagnose-ocr"
env -u DEEPSEEK_API_KEY "$app_dir/build/diagnose-ocr" "$app_dir/build/ocr-diagnostic-fixture.png"
