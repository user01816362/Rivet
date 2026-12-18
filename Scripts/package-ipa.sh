#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "Usage: $0 <path-to-xcarchive> <output-ipa-path>"
  exit 1
fi

ARCHIVE_PATH="$1"
OUTPUT_IPA="$2"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SRC_APP="$ARCHIVE_PATH/Products/Applications/Rivet.app"
APP_ENTITLEMENTS="$ROOT_DIR/App/Entitlements/Rivet.entitlements"

if [[ ! -d "$SRC_APP" ]]; then
  echo "FAIL: Built app not found at $SRC_APP"
  exit 1
fi
if [[ ! -f "$APP_ENTITLEMENTS" ]]; then
  echo "FAIL: Entitlements file missing at $APP_ENTITLEMENTS"
  exit 1
fi

OUT_DIR="$(dirname "$OUTPUT_IPA")"
mkdir -p "$OUT_DIR"
ABS_OUT_IPA="$(cd "$OUT_DIR" && pwd)/$(basename "$OUTPUT_IPA")"
rm -f "$ABS_OUT_IPA"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

STAGE_PAYLOAD="$TMP_DIR/Payload"
STAGE_APP="$STAGE_PAYLOAD/Rivet.app"
mkdir -p "$STAGE_PAYLOAD"
ditto "$SRC_APP" "$STAGE_APP"

# Remove Finder metadata and stale code signatures before ad-hoc sealing.
find "$STAGE_APP" \( -name '.DS_Store' -o -name '._*' \) -delete
find "$STAGE_APP" -type d -name '_CodeSignature' -prune -exec rm -rf {} +

if [[ -d "$STAGE_APP/Extensions" ]]; then
  UNEXPECTED_EXT="$(find "$STAGE_APP/Extensions" -maxdepth 1 -name '*.appex' -print -quit)"
  if [[ -n "$UNEXPECTED_EXT" ]]; then
    echo "FAIL: Unexpected ExtensionKit appex found under Extensions/: $UNEXPECTED_EXT"
    exit 1
  fi
fi

# Sign any embedded frameworks first.
if [[ -d "$STAGE_APP/Frameworks" ]]; then
  while IFS= read -r item; do
    codesign --force --sign - --timestamp=none "$item"
  done < <(find "$STAGE_APP/Frameworks" -maxdepth 1 \( -name '*.framework' -o -name '*.dylib' \))
fi

# Expand $(AppIdentifierPrefix) to a valid 10-char synthetic prefix so sideloaders rebase cleanly.
STAGED_ENTS="$TMP_DIR/Rivet.entitlements"
sed 's/\$(AppIdentifierPrefix)/RIVT000000./g' "$APP_ENTITLEMENTS" > "$STAGED_ENTS"
if grep -Fq '$(' "$STAGED_ENTS"; then
  echo "FAIL: Unexpanded build variable remains in staged entitlements." >&2
  exit 1
fi
plutil -lint "$STAGED_ENTS" >/dev/null

codesign --force --sign - --timestamp=none --entitlements "$STAGED_ENTS" "$STAGE_APP"
codesign --verify --deep --strict --verbose=2 "$STAGE_APP"

(
  cd "$TMP_DIR"
  zip -qrX "$ABS_OUT_IPA" Payload -x '._*' -x '*/._*' -x '.DS_Store' -x '*/.DS_Store' -x '__MACOSX/*'
)

echo "Packaged and ad-hoc signed -> $ABS_OUT_IPA"
