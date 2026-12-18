#!/usr/bin/env python3
"""Validates JSON integrity & EN/AR localization completeness across App & Packages."""

import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
REQUIRED_LOCALES = {"en", "ar"}
STRINGS_LINE = re.compile(r'^"((?:\\.|[^"\\])*)"\s*=\s*"((?:\\.|[^"\\])*)"\s*;\s*$')
failures = []

for catalog in sorted(ROOT.rglob("*.xcstrings")):
    if ".build" in catalog.parts:
        continue
    try:
        data = json.loads(catalog.read_text(encoding="utf-8"))
    except Exception as exc:
        failures.append(f"{catalog}: invalid JSON ({exc})")
        continue

    strings = data.get("strings", {})
    for key, entry in strings.items():
        localizations = entry.get("localizations", {})
        locs = set(localizations.keys())
        missing = REQUIRED_LOCALES - locs
        if missing:
            failures.append(f"{catalog.relative_to(ROOT)}: key '{key}' missing locales {sorted(missing)}")
            continue
        for locale in REQUIRED_LOCALES:
            value = localizations.get(locale, {}).get("stringUnit", {}).get("value", "")
            if not isinstance(value, str) or not value.strip():
                failures.append(f"{catalog.relative_to(ROOT)}: key '{key}' has empty '{locale}' value")

def parse_strings(path: pathlib.Path) -> tuple[dict[str, str], list[str]]:
    entries: dict[str, str] = {}
    errors: list[str] = []
    rel = path.relative_to(ROOT)
    for line_no, raw in enumerate(path.read_text(encoding="utf-8").splitlines(), start=1):
        line = raw.strip()
        if not line or line.startswith("//") or line.startswith("/*"):
            continue
        match = STRINGS_LINE.match(line)
        if not match:
            errors.append(f"{rel}:{line_no}: malformed strings entry")
            continue
        key, val = match.group(1), match.group(2)
        if key in entries:
            errors.append(f"{rel}:{line_no}: duplicate key '{key}'")
        if not val.strip():
            errors.append(f"{rel}:{line_no}: empty translation for '{key}'")
        entries[key] = val
    return entries, errors

for en_file in sorted(ROOT.rglob("en.lproj/Localizable.strings")):
    if ".build" in en_file.parts:
        continue
    ar_file = en_file.parent.parent / "ar.lproj" / "Localizable.strings"
    if not ar_file.exists():
        failures.append(f"Missing Arabic counterpart for {en_file.relative_to(ROOT)}")
        continue

    en_entries, en_errs = parse_strings(en_file)
    ar_entries, ar_errs = parse_strings(ar_file)
    failures.extend(en_errs)
    failures.extend(ar_errs)

    en_keys = set(en_entries.keys())
    ar_keys = set(ar_entries.keys())
    missing_ar = en_keys - ar_keys
    orphan_ar = ar_keys - en_keys
    if missing_ar:
        failures.append(f"{ar_file.relative_to(ROOT)}: missing keys {sorted(missing_ar)}")
    if orphan_ar:
        failures.append(f"{ar_file.relative_to(ROOT)}: orphan keys not in English {sorted(orphan_ar)}")

if failures:
    print("FAIL: Localization validation failed:")
    for item in failures:
        print(" -", item)
    sys.exit(1)

print("PASS: All Rivet String Catalogs and EN/AR lproj files verified.")
