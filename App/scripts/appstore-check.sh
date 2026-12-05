#!/bin/bash
set -euo pipefail
unset DEEPSEEK_API_KEY
cd "$(dirname "$0")/.."
mkdir -p build
python3 - <<'PY'
import json
import plistlib
import re
import subprocess
from pathlib import Path

build = Path("build")
derived = build / "DerivedData"
report = {}
for configuration, product in [("AppStore", "MacTranslatorAppStore"), ("Release", "MacTranslator")]:
    checks = {}
    report[configuration] = checks
    log = build / ("check-" + configuration + ".log")
    with log.open("w") as output:
        result = subprocess.run(["xcodebuild", "-quiet", "-hideShellScriptEnvironment", "-project", "MacTranslator.xcodeproj",
            "-scheme", "MacTranslator", "-configuration", configuration, "-derivedDataPath", str(derived),
            "-destination", "platform=macOS,arch=arm64", "build"], stdout=output, stderr=subprocess.STDOUT)
    checks["built"] = result.returncode == 0
    if not checks["built"]:
        continue
    app = derived / "Build/Products" / configuration / (product + ".app")
    contents = app / "Contents"
    binary = contents / "MacOS" / product
    resources = contents / "Resources"
    try:
        def run(*command):
            return subprocess.check_output(command, stderr=subprocess.PIPE)
        run("codesign", "--verify", "--strict", app)
        checks["signature_valid"] = True
        imports = run("xcrun", "nm", "-u", binary)
        strings = run("/usr/bin/strings", "-a", binary)
        info = plistlib.loads((contents / "Info.plist").read_bytes())
        checks["arm64"] = run("lipo", "-archs", binary).strip() == b"arm64"
        checks["minimum_macos_26"] = bool(re.search(rb"^\s*minos 26\.0(?:\.0)?$", run("xcrun", "vtool", "-show-build", binary), re.M)) and info.get("LSMinimumSystemVersion") == "26.0"
        manifest = resources / "PrivacyInfo.xcprivacy"
        if configuration == "Release":
            checks["private_dictionary_present"] = b"DCSCopyRecordsForSearchString" in strings
            checks["update_repository_present"] = bool(info.get("UpdateRepository"))
            checks["store_manifest_absent"] = not manifest.exists()
            continue
        github_keychain_services = ("com.cwz.mac-translator.deepseek", "com.cwz.mac-translator.free-ai")
        executable = binary.read_bytes()
        checks["github_keychain_service_matches"] = [
            service for service in github_keychain_services
            if any(service.encode(encoding) in executable for encoding in ("utf-8", "utf-16le"))
        ]
        checks["no_github_keychain_services"] = not checks["github_keychain_service_matches"]
        checks["bundle_id_matches"] = info.get("CFBundleIdentifier") == "com.cwz.mac-translator.appstore"
        required = {"com.apple.security." + key: True for key in ("app-sandbox", "network.client", "device.audio-input", "files.user-selected.read-write")}
        entitlements = plistlib.loads(run("codesign", "-d", "--xml", "--entitlements", "-", app))
        checks["signed_entitlements"] = entitlements
        checks["no_temporary_exceptions"] = not any(key.startswith("com.apple.security.temporary-exception.") for key in entitlements)
        checks["exact_entitlements"] = entitlements == required and all(v is True for v in entitlements.values())
        checks["reference_category"] = info.get("LSApplicationCategoryType") == "public.app-category.reference"
        checks["encryption"] = info.get("ITSAppUsesNonExemptEncryption") is False
        checks["policy_url"] = info.get("PrivacyPolicyURL") == "https://github.com/christo-chen/mac-translator/blob/main/PRIVACY.md"
        checks["no_updates"] = "UpdateRepository" not in info
        services = info.get("NSServices", [])
        checks["text_service"] = len(services) == 1 and services[0].get("NSMessage") == "translateSelection" and services[0].get("NSSendTypes") == ["public.utf8-plain-text"]
        checks["localized_services"] = all((resources / lang / "ServicesMenu.strings").is_file() for lang in ["en.lproj", "zh-Hans.lproj"])
        checks["privacy_manifest"] = plistlib.loads(manifest.read_bytes()).get("NSPrivacyTracking") is False
        forbidden = "DCSCopyTextDefinition DCSCopyRecordsForSearchString DCSDictionaryCreate DCSCopyAvailableDictionaries AXUIElement AXIsProcessTrusted CGEventPost CGPreflightPostEventAccess CGRequestPostEventAccess dlopen dlsym api.github.com releases/latest".split()
        for name, data in [("imports", imports), ("strings", strings)]:
            checks[name + "_matches"] = [symbol for symbol in forbidden if symbol.encode() in data]
            checks[name + "_clean"] = not checks[name + "_matches"]
        checks["no_ui_test_entry"] = b"-UITestMode" not in strings
    except (OSError, ValueError, subprocess.CalledProcessError, plistlib.InvalidFileException) as error:
        checks["inspection_completed"] = False
        checks["inspection_error"] = type(error).__name__
failed = [f"{config}.{key}" for config, checks in report.items() for key, value in checks.items() if value is False]
report["passed"] = not failed
path = build / "appstore-check.json"
path.write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n")
print(path, "PASS" if not failed else "FAIL " + ", ".join(failed))
raise SystemExit(bool(failed))
PY
