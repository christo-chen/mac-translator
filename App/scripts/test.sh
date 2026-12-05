#!/bin/bash
set -euo pipefail
app_dir="$(cd "$(dirname "$0")/.." && pwd)"
unset DEEPSEEK_API_KEY
configuration=Debug
if [[ "${1:-}" == "--appstore" ]]; then configuration=AppStore; shift; fi
derived="$app_dir/build/DerivedData"
if [[ "$configuration" == AppStore ]]; then derived="$app_dir/build/AppStoreUnitDerivedData"; fi
bash "$app_dir/scripts/prepare.sh"
env -u DEEPSEEK_API_KEY xcodebuild -hideShellScriptEnvironment -project "$app_dir/MacTranslator.xcodeproj" -scheme MacTranslator -configuration "$configuration" -derivedDataPath "$derived" -destination 'platform=macOS,arch=arm64' build-for-testing "$@"
xcrun xctest "$derived/Build/Products/$configuration/MacTranslatorTests.xctest"
