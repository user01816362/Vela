#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FAILURES=0

fail() {
  echo "FAIL: $1"
  FAILURES=$((FAILURES + 1))
}

pass() {
  echo "PASS: $1"
}

echo "==> Running Vela zero-disk static verification suite"

# 1. Zero legacy #available checks in Swift source
if grep -rnE '(#available|@available\s*\(\s*iOS\s+(1[0-9]|2[0-6]))' "$ROOT/App/Sources" "$ROOT/Extensions" "$ROOT/Packages" --include="*.swift" >/dev/null 2>&1; then
  grep -rnE '(#available|@available\s*\(\s*iOS\s+(1[0-9]|2[0-6]))' "$ROOT/App/Sources" "$ROOT/Extensions" "$ROOT/Packages" --include="*.swift"
  fail "Found legacy #available or pre-iOS 27 @available check"
else
  pass "Pure iOS 27.0+ (zero legacy #available checks)"
fi

# 2. Resizability guard: forbid UIScreen.main, userInterfaceIdiom, interfaceOrientation, UIRequiresFullScreen
if grep -rnE '\bUIScreen\.main\b|\buserInterfaceIdiom\b|\binterfaceOrientation\b|\bUI_USER_INTERFACE_IDIOM\b' "$ROOT/App/Sources" "$ROOT/Extensions" "$ROOT/Packages" --include="*.swift" >/dev/null 2>&1; then
  grep -rnE '\bUIScreen\.main\b|\buserInterfaceIdiom\b|\binterfaceOrientation\b|\bUI_USER_INTERFACE_IDIOM\b' "$ROOT/App/Sources" "$ROOT/Extensions" "$ROOT/Packages" --include="*.swift"
  fail "Found deprecated shared-state API breaking resizability"
else
  pass "App resizability (zero UIScreen.main / idiom / orientation layout hacks)"
fi

if grep -q "UIRequiresFullScreen" "$ROOT/App/Resources/Info.plist"; then
  fail "Info.plist must not declare UIRequiresFullScreen"
else
  pass "Info.plist omits UIRequiresFullScreen"
fi

# 3. Dynamic Type guard: forbid fixed system point sizes and minimumScaleFactor
if grep -rnE '\.font\(\.system\(size:|\.minimumScaleFactor\(' "$ROOT/App/Sources" "$ROOT/Packages/VelaDesignSystem/Sources" --include="*.swift" >/dev/null 2>&1; then
  grep -rnE '\.font\(\.system\(size:|\.minimumScaleFactor\(' "$ROOT/App/Sources" "$ROOT/Packages/VelaDesignSystem/Sources" --include="*.swift"
  fail "Found fixed font size or minimumScaleFactor anti-pattern"
else
  pass "Dynamic Type hygiene (semantic text styles only)"
fi

# 4. iOS 27 @State macro guard: forbid comma-separated @State declarations (literal '<' avoids ERE word-boundary bug)
if grep -rnE '@State[[:space:]]+(private[[:space:]]+)?var[[:space:]]+[^=]*,' "$ROOT/App/Sources" "$ROOT/Packages/VelaDesignSystem/Sources" --include="*.swift" | grep -vE '\([^)]*,|<[^>]*,' >/dev/null 2>&1; then
  grep -rnE '@State[[:space:]]+(private[[:space:]]+)?var[[:space:]]+[^=]*,' "$ROOT/App/Sources" "$ROOT/Packages/VelaDesignSystem/Sources" --include="*.swift" | grep -vE '\([^)]*,|<[^>]*,'
  fail "Found comma-separated @State declaration (rejected by iOS 27 @State macro)"
else
  pass "iOS 27 @State macro declaration syntax"
fi

# 5. Swift 6 public default Bundle.module guard
if grep -rnE 'public[[:space:]]+(func|init)[^\{]*Bundle\.module' "$ROOT/Packages" --include="*.swift" >/dev/null 2>&1; then
  grep -rnE 'public[[:space:]]+(func|init)[^\{]*Bundle\.module' "$ROOT/Packages" --include="*.swift"
  fail "Found internal Bundle.module in public default argument value"
else
  pass "Swift 6 Bundle visibility guard"
fi

# 6. Zero try! or unstable .hashValue IDs in production source files
if grep -rnE '\btry!' "$ROOT/App/Sources" "$ROOT/Extensions" "$ROOT/Packages" --include="*.swift" | grep -v "/Tests/" >/dev/null 2>&1; then
  grep -rnE '\btry!' "$ROOT/App/Sources" "$ROOT/Extensions" "$ROOT/Packages" --include="*.swift" | grep -v "/Tests/"
  fail "Found try! in production Swift source"
else
  pass "Zero try! crash traps in production sources"
fi

if grep -rnE '\.hashValue\b' "$ROOT/App/Sources" "$ROOT/Extensions" --include="*.swift" >/dev/null 2>&1; then
  grep -rnE '\.hashValue\b' "$ROOT/App/Sources" "$ROOT/Extensions" --include="*.swift"
  fail "Found non-deterministic .hashValue used in App/Extension code"
else
  pass "Deterministic identifiers (zero .hashValue persistence)"
fi

# 7. Zero Kova leakage or forbidden RE/CLI/DRM identifiers in source
if grep -rniE '\bKova[A-Za-z0-9_]*\b|FairPlayCore' "$ROOT/App/Sources" "$ROOT/Extensions" "$ROOT/Packages" "$ROOT/project.yml" >/dev/null 2>&1; then
  grep -rniE '\bKova[A-Za-z0-9_]*\b|FairPlayCore' "$ROOT/App/Sources" "$ROOT/Extensions" "$ROOT/Packages" "$ROOT/project.yml"
  fail "Found forbidden Kova or DRM identifier in Vela source"
else
  pass "Clean Vela identity (zero Kova or DRM leakage)"
fi

# 8. Apple latest localization standard guards
if grep -rnE '\bNSLocalizedString\(|Locale\.current\b|\.textCase\(\.(uppercase|lowercase)\)|alignment:\s*\.(left|right)\b' "$ROOT/App/Sources" "$ROOT/Packages/VelaDesignSystem/Sources" --include="*.swift" >/dev/null 2>&1; then
  grep -rnE '\bNSLocalizedString\(|Locale\.current\b|\.textCase\(\.(uppercase|lowercase)\)|alignment:\s*\.(left|right)\b' "$ROOT/App/Sources" "$ROOT/Packages/VelaDesignSystem/Sources" --include="*.swift"
  fail "Found legacy localization or non-RTL alignment pattern"
else
  pass "Apple latest localization standard (String Catalogs, no NSLocalizedString, no Locale.current in views, no .textCase transforms, RTL leading/trailing)"
fi

# 9. File size modularity check (<= 350 lines per Swift source file)
OVERSIZED=0
while IFS= read -r file; do
  lines=$(wc -l < "$file")
  if [ "$lines" -gt 350 ]; then
    echo "OVERSIZED ($lines lines): $file"
    OVERSIZED=$((OVERSIZED + 1))
  fi
done < <(find "$ROOT/App/Sources" "$ROOT/Extensions" "$ROOT/Packages" -name "*.swift" -not -path "*/Tests/*" 2>/dev/null)
if [ "$OVERSIZED" -gt 0 ]; then
  fail "$OVERSIZED production Swift files exceed 350-line modularity limit"
else
  pass "Modularity check (all production Swift files <= 350 lines)"
fi

# 10. Host-only Keychain isolation & XcodeGen CODE_SIGN_ENTITLEMENTS safety
if grep -q "\.host<" "$ROOT/App/Entitlements/VelaLiveProcess.entitlements"; then
  fail "SECURITY VIOLATION: VelaLiveProcess.entitlements must NEVER contain .host Keychain group"
else
  pass "VelaLiveProcess Keychain isolation (no .host group)"
fi

if grep -qE '^[[:space:]]+entitlements:' "$ROOT/project.yml"; then
  fail "project.yml must use CODE_SIGN_ENTITLEMENTS instead of XcodeGen entitlements: block"
else
  pass "project.yml preserves static .entitlements via CODE_SIGN_ENTITLEMENTS"
fi

# 11. Validate all plist / entitlements / xcprivacy XML files & Info.plist prerequisites
python3 - "$ROOT" <<'PY'
import pathlib, plistlib, sys

root = pathlib.Path(sys.argv[1])
plist_paths = [
    root / "App/Resources/Info.plist",
    root / "App/Resources/PrivacyInfo.xcprivacy",
    root / "App/Entitlements/Vela.entitlements",
    root / "App/Entitlements/VelaLiveProcess.entitlements",
    root / "Extensions/VelaLiveProcess/Info.plist",
    root / "Extensions/VelaLiveProcess/PrivacyInfo.xcprivacy",
]

for p in plist_paths:
    with p.open("rb") as f:
        data = plistlib.load(f)
    if p.name == "Info.plist" and "App/Resources" in str(p):
        assert "UILaunchScreen" in data, "Missing UILaunchScreen (ITMS-90870)"
        ipad_orients = set(data.get("UISupportedInterfaceOrientations~ipad", []))
        expected = {
            "UIInterfaceOrientationPortrait",
            "UIInterfaceOrientationPortraitUpsideDown",
            "UIInterfaceOrientationLandscapeLeft",
            "UIInterfaceOrientationLandscapeRight",
        }
        assert ipad_orients == expected, f"iPad orientations incomplete: {ipad_orients}"
        ats = data.get("NSAppTransportSecurity", {})
        assert ats.get("NSAllowsArbitraryLoads") is False, "ATS must keep NSAllowsArbitraryLoads = false"
    if p.name == "PrivacyInfo.xcprivacy" and "App/Resources" in str(p):
        types = {item.get("NSPrivacyAccessedAPIType") for item in data.get("NSPrivacyAccessedAPITypes", [])}
        assert "NSPrivacyAccessedAPICategorySystemBootTime" in types, "Missing SystemBootTime privacy declaration"
    if p.name == "Vela.entitlements":
        groups = data.get("keychain-access-groups", [])
        assert any(g.endswith(".host") for g in groups), "Host missing .host Keychain group"
    if p.name == "VelaLiveProcess.entitlements":
        groups = data.get("keychain-access-groups", [])
        assert not any(g.endswith(".host") for g in groups), "Extension must never include .host Keychain group"
print("PASS: All plist/entitlement/privacy XML manifests validated")
PY

# 12. Validate YAML syntax (tab-free + real YAML parser via ruby)
if command -v ruby >/dev/null 2>&1; then
  ruby -ryaml -e '
    files = [File.join(ARGV[0], "project.yml")] + Dir.glob(File.join(ARGV[0], ".github/workflows/*.yml")).sort
    files.each do |path|
      content = File.read(path)
      raise "Tab found in #{path}" if content.include?("\t")
      YAML.safe_load(content)
    end
    puts "PASS: #{files.length} YAML manifests parsed and validated"
  ' "$ROOT"
else
  python3 - "$ROOT" <<'PY'
import pathlib, sys
root = pathlib.Path(sys.argv[1])
yamls = [root / "project.yml"] + sorted((root / ".github/workflows").glob("*.yml"))
for y in yamls:
    assert "\t" not in y.read_text(encoding="utf-8"), f"Tab found in {y}"
print(f"PASS: {len(yamls)} YAML manifests checked (tab-free)")
PY
fi

if [ "$FAILURES" -gt 0 ]; then
  echo "FAILED with $FAILURES error(s)"
  exit 1
fi
echo "ALL VELA STATIC CHECKS PASSED"
