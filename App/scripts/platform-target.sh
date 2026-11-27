#!/bin/bash
# Shared deployment target for App tools and spikes; Base.xcconfig is the source of truth.
translator_platform_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
translator_deployment_target=$(sed -n 's/^MACOSX_DEPLOYMENT_TARGET = \([0-9.]*\)$/\1/p' "$translator_platform_dir/../Config/Base.xcconfig")
if [[ ! "$translator_deployment_target" =~ ^[0-9]+\.[0-9]+$ ]]; then
  echo '无法读取 App/Config/Base.xcconfig 中的部署版本' >&2
  return 1
fi
translator_swift_target="arm64-apple-macosx$translator_deployment_target"
