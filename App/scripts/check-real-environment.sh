#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/platform-target.sh"
app_dir="$(cd "$(dirname "$0")/.." && pwd)"
bash "$app_dir/scripts/prepare.sh"
sources=( "$app_dir"/Sources/Engines/{Engine,LocalDictionary,ChineseReverseIndex,OxfordDictionary,OxfordRecords,SystemDictionaryStatus,DeepSeekEngine,AIProxy,NetworkTransport,SSEParser,TranslationPrompt,OCREngine}.swift "$app_dir"/Sources/{Router,Storage}/*.swift "$app_dir/Sources/Panel/TextTranslationModel.swift" "$app_dir/Sources/Panel/DictionaryPresentation.swift" )
env -u DEEPSEEK_API_KEY xcrun --sdk macosx swiftc -O -parse-as-library -target "$translator_swift_target" -module-cache-path "$app_dir/build/ModuleCache" "${sources[@]}" "$app_dir/Tests/OCRFixture.swift" "$app_dir/Tools/RealEnvironmentCheck.swift" -o "$app_dir/build/check-real-environment"
mode="${1:-local}"
if [[ "$mode" == "compare" || "$mode" == "all" ]]; then
  status=0
  if [[ "$mode" == "all" ]]; then
    "$app_dir/build/check-real-environment" "$app_dir" local > "$app_dir/build/real-local.json" || status=1
  fi
  for round in 1 2 3; do
    for variant in baseline warm; do
      "$app_dir/build/check-real-environment" "$app_dir" "$variant" > "$app_dir/build/real-network-$variant-$round.json" || status=1
    done
  done
  if [[ "$mode" == "all" ]]; then
    "$app_dir/build/check-real-environment" "$app_dir" ocr > "$app_dir/build/real-ocr.json" || status=1
  fi
  echo "真实测试结果：$app_dir/build/real-*.json；退出状态：$status"
  exit "$status"
fi
"$app_dir/build/check-real-environment" "$app_dir" "$mode"
