#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -lt 1 ]; then
  echo "Usage: $0 <path-to-Vela.ipa>"
  exit 1
fi

IPA_PATH="$1"
if [ ! -s "$IPA_PATH" ]; then
  echo "FAIL: IPA missing or empty: $IPA_PATH"
  exit 1
fi

STAGING="$(mktemp -d)"
trap 'rm -rf "$STAGING"' EXIT

unzip -qq "$IPA_PATH" -d "$STAGING"
APP="$STAGING/Payload/Vela.app"
if [ ! -d "$APP" ]; then
  echo "FAIL: Payload/Vela.app missing"
  exit 1
fi

# 1. Research directory must NEVER leak into IPA (SIGPIPE-safe)
LEAKED_RESEARCH="$(find "$APP" -iname "Research" -o -name "Zeus*.txt")"
if [ -n "$LEAKED_RESEARCH" ]; then
  echo "FAIL: Research assets leaked into Vela.ipa: $LEAKED_RESEARCH"
  exit 1
fi

# 2. Verify exact App ID budget: 2 (Vela.app + 1 PlugIns/VelaLiveProcess.appex, 0 Extensions/)
EXT_DIRS=()
[ -d "$APP/PlugIns" ] && EXT_DIRS+=("$APP/PlugIns")
[ -d "$APP/Extensions" ] && EXT_DIRS+=("$APP/Extensions")
EXT_COUNT=0
if [ "${#EXT_DIRS[@]}" -gt 0 ]; then
  EXT_COUNT="$(find "${EXT_DIRS[@]}" -maxdepth 1 -name "*.appex" | wc -l | tr -d ' ')"
fi
if [ "$EXT_COUNT" -ne 1 ]; then
  echo "FAIL: Expected exactly 1 embedded extension (2 App IDs total), found $EXT_COUNT"
  exit 1
fi
EXT="$APP/PlugIns/VelaLiveProcess.appex"
if [ ! -d "$EXT" ]; then
  echo "FAIL: Expected PlugIns/VelaLiveProcess.appex"
  exit 1
fi

# 3. Verify thin arm64 on main binary and extension
for bin in "$APP/Vela" "$EXT/VelaLiveProcess"; do
  ARCHS="$(lipo -archs "$bin")"
  if [ "$ARCHS" != "arm64" ]; then
    echo "FAIL: Expected thin arm64 for $bin, got '$ARCHS'"
    exit 1
  fi
done

# 4. Inspect sealed entitlements (SIGPIPE-safe via here-strings)
HOST_ENT="$(codesign -d --entitlements - --xml "$APP" 2>/dev/null || true)"
EXT_ENT="$(codesign -d --entitlements - --xml "$EXT" 2>/dev/null || true)"

if [ -z "$HOST_ENT" ] || [ -z "$EXT_ENT" ]; then
  echo "FAIL: Sealed entitlements missing from Vela.app or VelaLiveProcess.appex"
  exit 1
fi
if grep -q '\$(' <<< "$HOST_ENT"$'\n'"$EXT_ENT"; then
  echo "FAIL: Unexpanded build variable \$( leaked into sealed entitlements"
  exit 1
fi
if ! grep -q '\.host<' <<< "$HOST_ENT"; then
  echo "FAIL: Host missing .host Keychain group in sealed entitlements"
  exit 1
fi
if grep -q '\.host<' <<< "$EXT_ENT"; then
  echo "FAIL: SECURITY VIOLATION — VelaLiveProcess sealed entitlements contain .host Keychain group"
  exit 1
fi

echo "PASS: Vela.ipa verified (2 App IDs, thin arm64, clean sealed entitlements, isolated extension, zero Research leakage)"
