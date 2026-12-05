#!/bin/bash
# Intentionally no `set -e`: failures in unit tests must never skip the UI phase.
set -uo pipefail
app_dir="$(cd "$(dirname "$0")/.." && pwd)"
build_dir="$app_dir/build"
mkdir -p "$build_dir"
log="$build_dir/ui-test.log"
mode="execute"
configuration=Debug
derived="$build_dir/DerivedData"
process=MacTranslator
startup_process_pattern=MacTranslator
test_args=()
build_flags=()
for arg in "$@"; do
  case "$arg" in
    --build-only) mode=build-only ;;
    --appstore)
      configuration=AppStore
      derived="$build_dir/AppStoreUITestDerivedData"
      process=MacTranslatorAppStore
      startup_process_pattern='MacTranslator(AppStore)?'
      test_args=(--appstore)
      # Only the app under UI test consumes these AppStore overrides.
      build_flags=(APPSTORE_TEST_FLAGS=DEBUG APPSTORE_APP_SANDBOX=NO APPSTORE_APP_ENTITLEMENTS=)
      ;;
    *) echo "用法：bash App/scripts/ui-test.sh [--appstore] [--build-only]"; exit 2 ;;
  esac
done
# A full build log must never inherit an API credential. UI mode has no keychain/network.
unset DEEPSEEK_API_KEY
# Preserve older runs instead of deleting diagnostic artifacts.
archive="$build_dir/ui-previous-$(date +%Y%m%d-%H%M%S)-$$"
for artifact in ui-tests.xcresult ui-screenshots ui-artifacts ui-attachments-raw ui-test-summary.json ui-result-tests.json ui-test.log ui-unit-tests.log; do
  if [[ -e "$build_dir/$artifact" ]]; then mkdir -p "$archive"; mv "$build_dir/$artifact" "$archive/" 2>/dev/null; fi
done
: > "$log"
mkdir -p "$build_dir/ui-screenshots" "$build_dir/ui-artifacts"
if [[ "$mode" == "execute" ]]; then
  # Match full executable names. Both editions register the same global hotkeys.
  /usr/bin/pkill -TERM -x "$startup_process_pattern" >> "$log" 2>&1 || true
  for attempt in {1..50}; do /usr/bin/pgrep -x "$startup_process_pattern" >/dev/null || break; sleep 0.1; done
fi
{
  echo "UI 测试配置 ${configuration}，测试身份 regular（有 Dock 图标），正式版为 accessory。"
  echo '=== 原有单元测试 ==='
} >> "$log"
bash "$app_dir/scripts/test.sh" ${test_args[@]+"${test_args[@]}"} > "$build_dir/ui-unit-tests.log" 2>&1
unit_status=$?
cat "$build_dir/ui-unit-tests.log" >> "$log"
echo "单元测试退出 ${unit_status}；继续 UI 阶段。" >> "$log"

env -u DEEPSEEK_API_KEY xcodebuild -hideShellScriptEnvironment -project "$app_dir/MacTranslator.xcodeproj" -scheme MacTranslatorUI -configuration "$configuration" -derivedDataPath "$derived" ${build_flags[@]+"${build_flags[@]}"} -destination 'platform=macOS,arch=arm64' -parallel-testing-enabled NO build-for-testing >> "$log" 2>&1
ui_build_status=$?
ui_status=""
ui_reason=""
if [[ $ui_build_status -ne 0 ]]; then
  ui_reason="UI 测试构建失败，未运行；详见 ui-test.log"
elif [[ "$mode" == "build-only" ]]; then
  ui_reason="仅执行 build-for-testing；UI 测试未运行（当前会话不能连接 testmanagerd）"
else
  automation_state="$(/usr/bin/automationmodetool 2>&1)"
  echo "$automation_state" >> "$log"
  if [[ "$automation_state" == *"Automation Mode is disabled"* ]]; then
    echo "检测到 Automation Mode 未开启：接下来仍会尝试运行 UI 测试。首次运行若弹出允许控制此电脑/管理员认证，请在本机完成系统提示。"
    echo "若认证提示没有出现，可在 Xcode 打开 MacTranslatorUI scheme，执行 Product → Test 完成首次授权，再重跑本命令；脚本不会更改免认证配置。"
  fi
  if /usr/bin/pgrep -x "$startup_process_pattern" >/dev/null; then
    ui_reason="翻译 App 仍在运行，未启动 UI 测试以避免快捷键冲突；请先退出运行中的版本。"
    echo "$ui_reason"
  else
    env -u DEEPSEEK_API_KEY xcodebuild -hideShellScriptEnvironment -project "$app_dir/MacTranslator.xcodeproj" -scheme MacTranslatorUI -configuration "$configuration" -derivedDataPath "$derived" ${build_flags[@]+"${build_flags[@]}"} -destination 'platform=macOS,arch=arm64' -parallel-testing-enabled NO -resultBundlePath "$build_dir/ui-tests.xcresult" test-without-building >> "$log" 2>&1
    ui_status=$?
    if [[ $ui_status -ne 0 ]] && /usr/bin/grep -Eqi 'not authorized|enable UI automation|Automation Mode|not permitted to use accessibility|Failed to establish.*testmanager|Failed to connect.*testmanager' "$log"; then
      ui_reason="UI 自动化未获授权或 testmanagerd 不可用。请在正常桌面会话的终端运行；按系统提示允许测试 Runner 控制此电脑，并在系统设置→隐私与安全性中检查辅助功能/自动化授权。脚本未修改权限，详见日志。"
      echo "$ui_reason"
    fi
  fi
fi
# A failed test can leave its app alive; never reopen it after testing.
if [[ -n "$ui_status" ]]; then /usr/bin/pkill -TERM -x "$process" >> "$log" 2>&1 || true; fi
args=( --app-dir "$app_dir" --unit-exit "$unit_status" --ui-build-exit "$ui_build_status" --ui-reason "$ui_reason" --mode "$mode" --configuration "$configuration" )
if [[ -n "$ui_status" ]]; then args+=( --ui-exit "$ui_status" ); fi
python3 "$app_dir/scripts/ui_test_summary.py" "${args[@]}"
summary_status=$?
if [[ $summary_status -ne 0 ]]; then exit 1; fi
exit 0
