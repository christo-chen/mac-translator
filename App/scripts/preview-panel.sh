#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/platform-target.sh"
app_dir="$(cd "$(dirname "$0")/.." && pwd)"
bash "$app_dir/scripts/prepare.sh"
sources=( "$app_dir"/Sources/{Engines,Input,Panel,Router,Storage}/*.swift )
env -u DEEPSEEK_API_KEY xcrun --sdk macosx swiftc -Onone -D DEBUG -parse-as-library -target "$translator_swift_target" -module-cache-path "$app_dir/build/ModuleCache" "${sources[@]}" "$app_dir/Tools/PanelPreview.swift" -o "$app_dir/build/panel-preview"
env -u DEEPSEEK_API_KEY "$app_dir/build/panel-preview" "$app_dir"
