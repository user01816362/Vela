#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -lt 2 ]; then
  echo "Usage: $0 <path-to-Vela.xcarchive> <output-Vela.ipa>"
  exit 1
fi

ARCHIVE_PATH="$1"
OUTPUT_IPA="$2"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

STAGING="$(mktemp -d)"
trap 'rm -rf "$STAGING"' EXIT

APP_SRC="$ARCHIVE_PATH/Products/Applications/Vela.app"
if [ ! -d "$APP_SRC" ]; then
  echo "FAIL: Vela.app not found inside $ARCHIVE_PATH"
  exit 1
fi

mkdir -p "$STAGING/Payload"
ditto "$APP_SRC" "$STAGING/Payload/Vela.app"

APP_DST="$STAGING/Payload/Vela.app"
EXT_DST="$APP_DST/PlugIns/VelaLiveProcess.appex"
if [ ! -d "$EXT_DST" ]; then
  echo "FAIL: Expected embedded PlugIns/VelaLiveProcess.appex missing from Vela.app"
  exit 1
fi

# Expand $(AppIdentifierPrefix) cleanly into temporary validated plists
APP_ENT="$STAGING/Vela.entitlements"
EXT_ENT="$STAGING/VelaLiveProcess.entitlements"
sed 's/\$(AppIdentifierPrefix)/VELA000000./g' "$ROOT/App/Entitlements/Vela.entitlements" > "$APP_ENT"
sed 's/\$(AppIdentifierPrefix)/VELA000000./g' "$ROOT/App/Entitlements/VelaLiveProcess.entitlements" > "$EXT_ENT"

plutil -lint "$APP_ENT" >/dev/null
plutil -lint "$EXT_ENT" >/dev/null

# Inside-out ad-hoc sealing so entitlements survive unsigned CI archive
codesign --force --sign - --timestamp=none --entitlements "$EXT_ENT" "$EXT_DST"
codesign --force --sign - --timestamp=none --entitlements "$APP_ENT" "$APP_DST"
codesign --verify --deep --strict "$APP_DST"

mkdir -p "$(dirname "$OUTPUT_IPA")"
OUTPUT_IPA_ABS="$(cd "$(dirname "$OUTPUT_IPA")" && pwd)/$(basename "$OUTPUT_IPA")"
rm -f "$OUTPUT_IPA_ABS"
(cd "$STAGING" && zip -qryX "$OUTPUT_IPA_ABS" Payload)
echo "PACKAGED: $OUTPUT_IPA_ABS"
