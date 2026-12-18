#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
FAIL=0

check_forbidden() {
  local pattern="$1"
  local label="$2"
  local scope="${3:-all}"
  local matches=""
  local dirs=()
  for d in "$ROOT_DIR/App/Sources" "$ROOT_DIR/Packages"; do
    [[ -d "$d" ]] && dirs+=("$d")
  done
  (( ${#dirs[@]} == 0 )) && return 0

  if [[ "$scope" == "prod" ]]; then
    matches="$(grep -rnE --exclude-dir=.build --exclude-dir=Tests --include='*.swift' "$pattern" "${dirs[@]}" | grep -vE ':[0-9]+:[[:space:]]*//' || true)"
  elif [[ "$scope" == "app" ]]; then
    if [[ -d "$ROOT_DIR/App/Sources" ]]; then
      matches="$(grep -rnE --include='*.swift' "$pattern" "$ROOT_DIR/App/Sources" | grep -vE ':[0-9]+:[[:space:]]*//' || true)"
    fi
  else
    matches="$(grep -rnE --exclude-dir=.build --include='*.swift' "$pattern" "${dirs[@]}" | grep -vE ':[0-9]+:[[:space:]]*//' || true)"
  fi

  if [[ -n "$matches" ]]; then
    echo "FAIL: Forbidden pattern detected ($label):"
    echo "$matches"
    FAIL=1
  fi
}

# Resizability & multi-window hygiene (Apple app-resizability)
check_forbidden 'UIScreen\.main' 'UIScreen.main (breaks foldable iPhone Duo & resizable scenes)'
check_forbidden '\binterfaceOrientation\b' 'interfaceOrientation (use size classes / scene geometry)'
check_forbidden 'userInterfaceIdiom' 'userInterfaceIdiom (use horizontalSizeClass / ViewThatFits)'
check_forbidden 'UIApplication\.shared\.windows' 'UIApplication.shared.windows (use scene APIs)'

# Pure iOS 27.0+ App hygiene (zero legacy availability or ObservableObject clutter)
check_forbidden '#available\s*\(\s*iOS' 'Legacy #available(iOS ...) forbidden in iOS 27-only App target' 'app'
check_forbidden '\bObservableObject\b' 'Legacy ObservableObject forbidden (use @Observable)' 'app'
check_forbidden '\bNavigationView\b' 'Deprecated NavigationView forbidden (use NavigationSplitView / NavigationStack)' 'app'

# Crash & safety hygiene
check_forbidden '\btry!' 'force-try (try!) forbidden in production code' 'prod'
check_forbidden '\bexit\s*\(' 'exit() forbidden in iOS app code'
check_forbidden 'topEdgeEffect' 'private KVC topEdgeEffect forbidden'

# iOS 27 @State macro forbids comma-separated multi-variable declarations
if ! python3 - "$ROOT_DIR" <<'PY'
import pathlib, sys
root = pathlib.Path(sys.argv[1])
bad = []
for sub in ("App/Sources", "Packages"):
    base = root / sub
    if not base.exists():
        continue
    for p in sorted(base.rglob("*.swift")):
        if ".build" in p.parts:
            continue
        for i, line in enumerate(p.read_text(errors="ignore").splitlines(), 1):
            s = line.strip()
            if s.startswith("@State ") or s.startswith("@State("):
                depth, in_str, has_top_comma = 0, False, False
                for ch in s:
                    if ch == '"':
                        in_str = not in_str
                    elif not in_str:
                        if ch in "([{<":
                            depth += 1
                        elif ch in ")]}>":
                            depth = max(0, depth - 1)
                        elif ch == "," and depth == 0:
                            has_top_comma = True
                if has_top_comma:
                    bad.append(f"{p.relative_to(root)}:{i}: {s}")
if bad:
    print("FAIL: iOS 27 @State macro forbids comma-separated multi-variable declarations:")
    for item in bad:
        print(f"  {item}")
    sys.exit(1)
PY
then
  FAIL=1
fi

# Info.plist & PrivacyInfo.xcprivacy strict validation
if ! python3 - "$ROOT_DIR/App/Resources/Info.plist" "$ROOT_DIR/App/Resources/PrivacyInfo.xcprivacy" <<'PY'
import plistlib, sys

with open(sys.argv[1], "rb") as f:
    plist = plistlib.load(f)

errors = []
if "UIRequiresFullScreen" in plist:
    errors.append("UIRequiresFullScreen must NOT be present in Info.plist")
if not isinstance(plist.get("UILaunchScreen"), dict):
    errors.append("UILaunchScreen dictionary is required in Info.plist")
manifest = plist.get("UIApplicationSceneManifest")
if not isinstance(manifest, dict) or manifest.get("UIApplicationSupportsMultipleScenes") is not True:
    errors.append("UIApplicationSceneManifest.UIApplicationSupportsMultipleScenes must be true")

required_ipad = {
    "UIInterfaceOrientationPortrait",
    "UIInterfaceOrientationPortraitUpsideDown",
    "UIInterfaceOrientationLandscapeLeft",
    "UIInterfaceOrientationLandscapeRight",
}
actual_ipad = set(plist.get("UISupportedInterfaceOrientations~ipad", []))
missing_ipad = required_ipad - actual_ipad
if missing_ipad:
    errors.append(f"UISupportedInterfaceOrientations~ipad missing {sorted(missing_ipad)}")

with open(sys.argv[2], "rb") as f:
    privacy = plistlib.load(f)
if privacy.get("NSPrivacyTracking") is not False:
    errors.append("PrivacyInfo.xcprivacy must declare NSPrivacyTracking = false")
if not isinstance(privacy.get("NSPrivacyAccessedAPITypes"), list) or not privacy["NSPrivacyAccessedAPITypes"]:
    errors.append("PrivacyInfo.xcprivacy must declare NSPrivacyAccessedAPITypes")

if errors:
    for err in errors:
        print(f"FAIL: {err}")
    sys.exit(1)
PY
then
  FAIL=1
fi

# Modularity discipline (no god files > 500 lines)
while IFS= read -r file; do
  lines="$(wc -l < "$file" | tr -d ' ')"
  if (( lines > 500 )); then
    echo "FAIL: Monolithic file > 500 lines ($lines lines): $file"
    FAIL=1
  fi
done < <(find "$ROOT_DIR/App/Sources" "$ROOT_DIR/Packages" -name '*.swift' -not -path '*/.build/*' 2>/dev/null)

if (( FAIL != 0 )); then
  exit 1
fi

echo "PASS: Rivet quality, resizability, iOS 27 macro, privacy, and modularity checks succeeded."
