#!/bin/bash
set -euo pipefail
app_dir="$(cd "$(dirname "$0")/.." && pwd)"
translator_configuration="${TRANSLATOR_CONFIGURATION:-Release}"
bash "$app_dir/scripts/prepare.sh"
env -u DEEPSEEK_API_KEY xcodebuild -hideShellScriptEnvironment -project "$app_dir/MacTranslator.xcodeproj" -scheme MacTranslator -configuration "$translator_configuration" -derivedDataPath "$app_dir/build/DerivedData" -destination 'platform=macOS,arch=arm64' build "$@"
echo "App: $app_dir/build/DerivedData/Build/Products/$translator_configuration/MacTranslator.app"
