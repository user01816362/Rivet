#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 2 ]]; then
  echo "Usage: $0 <path-to-ipa> <expected-app-ids>"
  exit 1
fi

IPA_PATH="$1"
EXPECTED_APP_IDS="$2"

if [[ ! -s "$IPA_PATH" ]]; then
  echo "FAIL: IPA missing or empty at $IPA_PATH"
  exit 1
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
unzip -q "$IPA_PATH" -d "$TMP_DIR"

APP_DIR="$(find "$TMP_DIR/Payload" -maxdepth 1 -name '*.app' -print -quit)"
if [[ -z "$APP_DIR" ]]; then
  echo "FAIL: No .app bundle inside Payload/"
  exit 1
fi

# 1. Verify no Apple iPhoneOS SDK or .tbd stubs leaked into the distributed IPA.
SDK_LEAK="$(find "$APP_DIR" \( -iname 'iPhoneOS*.sdk' -o -name '*.tbd' \) -print -quit)"
if [[ -n "$SDK_LEAK" ]]; then
  echo "FAIL: Apple SDK or .tbd files detected inside IPA: $SDK_LEAK"
  exit 1
fi

# 2. Enforce zero ExtensionKit Extensions/*.appex.
EXTENSIONS_COUNT=0
if [[ -d "$APP_DIR/Extensions" ]]; then
  EXTENSIONS_COUNT="$(find "$APP_DIR/Extensions" -maxdepth 1 -name '*.appex' | wc -l | tr -d ' ')"
fi
if (( EXTENSIONS_COUNT != 0 )); then
  echo "FAIL: Unexpected ExtensionKit appex count in Extensions/: $EXTENSIONS_COUNT"
  exit 1
fi

# 3. Verify exact App ID count.
PLUGINS_COUNT=0
if [[ -d "$APP_DIR/PlugIns" ]]; then
  PLUGINS_COUNT="$(find "$APP_DIR/PlugIns" -maxdepth 1 -name '*.appex' | wc -l | tr -d ' ')"
fi
TOTAL_APP_IDS=$((1 + PLUGINS_COUNT + EXTENSIONS_COUNT))
echo "Detected App IDs: $TOTAL_APP_IDS (expected: $EXPECTED_APP_IDS)"
if (( TOTAL_APP_IDS != EXPECTED_APP_IDS )); then
  echo "FAIL: App ID count $TOTAL_APP_IDS does not match expected $EXPECTED_APP_IDS"
  exit 1
fi

# 4. Verify thin arm64 Mach-O executable.
EXEC_NAME="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP_DIR/Info.plist")"
BIN="$APP_DIR/$EXEC_NAME"
if [[ ! -f "$BIN" ]]; then
  echo "FAIL: Executable missing: $BIN"
  exit 1
fi
ARCHS="$(lipo -archs "$BIN")"
if [[ "$ARCHS" != "arm64" ]]; then
  echo "FAIL: Binary is not thin arm64 ($ARCHS): $BIN"
  exit 1
fi

# 5. Verify ad-hoc seal and embedded entitlements survived packaging without literal $(.
codesign --verify --deep --strict "$APP_DIR"
APP_ENTS="$(codesign -d --entitlements - --xml "$APP_DIR" 2>/dev/null || true)"
if grep -Fq '$(' <<< "$APP_ENTS"; then
  echo "FAIL: Unexpanded build variable '\$(' detected in host app entitlements!"
  exit 1
fi
for required_key in \
  'com.apple.developer.kernel.increased-memory-limit' \
  'keychain-access-groups' \
  'app.rivet.ios.host'; do
  if ! grep -q "$required_key" <<< "$APP_ENTS"; then
    echo "FAIL: Main app missing expected entitlement marker '$required_key'!"
    exit 1
  fi
done

echo "PASS: $IPA_PATH verified ($TOTAL_APP_IDS App ID, 0 Extensions/, thin arm64, sealed entitlements, zero SDK leaks)."
