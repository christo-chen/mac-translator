#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/platform-target.sh"
app_dir="$(cd "$(dirname "$0")/.." && pwd)"
bash "$app_dir/scripts/prepare.sh"
xcrun --sdk macosx swiftc -O -parse-as-library -target "$translator_swift_target" -module-cache-path "$app_dir/build/ModuleCache" "$app_dir"/Sources/Storage/{SQLite,Performance}.swift "$app_dir"/Sources/Engines/{Engine,LocalDictionary,ChineseReverseIndex}.swift "$app_dir"/Sources/Router/TextRouter.swift "$app_dir/Tools/Benchmark.swift" -o "$app_dir/build/benchmark"
"$app_dir/build/benchmark" "$app_dir/Resources/ecdict.sqlite" > "$app_dir/build/local-performance.json"
xcrun --sdk macosx swiftc -O -parse-as-library -target "$translator_swift_target" -module-cache-path "$app_dir/build/ModuleCache" "$app_dir"/Sources/Storage/{SQLite,Performance}.swift "$app_dir"/Sources/Engines/{Engine,OCREngine}.swift "$app_dir"/Sources/Router/TextRouter.swift "$app_dir/Tests/OCRFixture.swift" "$app_dir/Tools/OCRBenchmark.swift" -o "$app_dir/build/ocr-benchmark"
"$app_dir/build/ocr-benchmark" > "$app_dir/build/ocr-performance.json"
echo "性能结果：$app_dir/build/local-performance.json 和 ocr-performance.json"
