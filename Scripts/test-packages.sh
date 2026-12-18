#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PACKAGES=(
  "VelaCore"
  "VelaSigning"
  "VelaStore"
  "VelaGuests"
  "VelaAssistant"
)

# Include VelaDesignSystem when host macOS supports its 27.0 deployment target
HOST_MAJOR="$(sw_vers -productVersion 2>/dev/null | cut -d. -f1 || echo 0)"
if [ "$HOST_MAJOR" -ge 27 ]; then
  PACKAGES+=("VelaDesignSystem")
fi

EXTRA_FLAGS=()
DEV_DIR="$(xcode-select -p 2>/dev/null || true)"
PLUGIN_CANDIDATE="${DEV_DIR}/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/host/plugins/testing"
if [ -d "$PLUGIN_CANDIDATE" ]; then
  EXTRA_FLAGS+=(-Xswiftc -plugin-path -Xswiftc "$PLUGIN_CANDIDATE")
fi

FAILED=()
for pkg in "${PACKAGES[@]}"; do
  echo "==> Testing $pkg"
  if [ "${#EXTRA_FLAGS[@]}" -gt 0 ]; then
    if ! swift test --package-path "$ROOT/Packages/$pkg" "${EXTRA_FLAGS[@]}"; then
      FAILED+=("$pkg")
    fi
  else
    if ! swift test --package-path "$ROOT/Packages/$pkg"; then
      FAILED+=("$pkg")
    fi
  fi
done

if [ "${#FAILED[@]}" -gt 0 ]; then
  echo "FAILED PACKAGES: ${FAILED[*]}"
  exit 1
fi
echo "ALL ${#PACKAGES[@]} PURE-SWIFT PACKAGES PASSED"
