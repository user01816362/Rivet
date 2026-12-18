#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PLUGIN_ARGS=()

DEV_DIR="${DEVELOPER_DIR:-$(xcode-select -p)}"
for candidate in \
  "$DEV_DIR/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/host/plugins/testing" \
  "$DEV_DIR/usr/lib/swift/host/plugins/testing"; do
  if [[ -d "$candidate" ]]; then
    PLUGIN_ARGS=(-Xswiftc -plugin-path -Xswiftc "$candidate")
    break
  fi
done

FAILED=()
for pkg in RivetCore RivetAnalysis RivetWorkbench RivetEnvironment RivetChat RivetAgent; do
  echo "==> Testing $pkg"
  if ! swift test --package-path "$ROOT_DIR/Packages/$pkg" ${PLUGIN_ARGS[@]+"${PLUGIN_ARGS[@]}"}; then
    echo "FAIL: $pkg"
    FAILED+=("$pkg")
  fi
done

if (( ${#FAILED[@]} > 0 )); then
  echo "FAILED PACKAGES: ${FAILED[*]}"
  exit 1
fi
