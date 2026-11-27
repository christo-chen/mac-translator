#!/bin/bash
# 诊断用：尝试多种 OCR 设置识别中英混排文字，不联网、不截屏、不读剪贴板。
set -euo pipefail
source "$(dirname "$0")/platform-target.sh"
app_dir="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$app_dir/build/ModuleCache"
xcrun --sdk macosx swiftc -O -parse-as-library -target "$translator_swift_target" \
  -module-cache-path "$app_dir/build/ModuleCache" \
  "$app_dir"/Sources/Storage/SQLite.swift "$app_dir"/Sources/Engines/{Engine,OCREngine}.swift \
  "$app_dir"/Sources/Router/TextRouter.swift "$app_dir/Tests/OCRFixture.swift" "$app_dir/Tools/OCRProbe.swift" \
  -o "$app_dir/build/ocr-probe" > "$app_dir/build/ocr-probe-build.log" 2>&1 || { echo "编译失败，详见 App/build/ocr-probe-build.log"; exit 1; }
"$app_dir/build/ocr-probe" "$app_dir/build/ocr-probe.json" 2>&1 | tee "$app_dir/build/ocr-probe.log"
