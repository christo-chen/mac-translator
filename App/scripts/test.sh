#!/bin/bash
set -euo pipefail
app_dir="$(cd "$(dirname "$0")/.." && pwd)"
bash "$app_dir/scripts/prepare.sh"
env -u DEEPSEEK_API_KEY xcodebuild -hideShellScriptEnvironment -project "$app_dir/MacTranslator.xcodeproj" -scheme MacTranslator -configuration Debug -derivedDataPath "$app_dir/build/DerivedData" -destination 'platform=macOS,arch=arm64' build-for-testing "$@"
xcrun xctest "$app_dir/build/DerivedData/Build/Products/Debug/MacTranslatorTests.xctest"
