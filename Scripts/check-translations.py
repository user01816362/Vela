#!/usr/bin/env python3
"""Validate EN + Arabic (.xcstrings) parity, placeholders, and AppShortcuts rules."""

import json
import pathlib
import re
import sys

PLACEHOLDER_RE = re.compile(r"%(?:\d+\$)?(?:lld|llu|ld|lu|d|u|f|@)")


def extract_placeholders(text: str) -> list[str]:
    return sorted(PLACEHOLDER_RE.findall(text))


def validate_catalog(path: pathlib.Path, is_shortcuts: bool = False) -> list[str]:
    errors: list[str] = []
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except Exception as exc:
        return [f"{path}: invalid JSON ({exc})"]

    if data.get("sourceLanguage") != "en":
        errors.append(f"{path}: sourceLanguage must be 'en'")

    strings = data.get("strings", {})
    if not isinstance(strings, dict) or not strings:
        errors.append(f"{path}: contains no string entries")
        return errors

    # Guard against Xcode STRING_CATALOG_GENERATE_SYMBOLS case-only collisions
    seen_symbol_keys: dict[tuple[str, tuple[str, ...]], str] = {}
    for key in strings:
        norm_text = re.sub(r"[^a-z0-9]+", "", PLACEHOLDER_RE.sub("", key).lower())
        sig = (norm_text, tuple(extract_placeholders(key)))
        if norm_text and sig in seen_symbol_keys and seen_symbol_keys[sig] != key:
            errors.append(
                f"{path}: symbol-generation collision between '{seen_symbol_keys[sig]}' and '{key}'"
            )
        elif norm_text:
            seen_symbol_keys[sig] = key

    for key, entry in strings.items():
        if not isinstance(entry, dict):
            errors.append(f"{path}[{key}]: entry is not an object")
            continue
        locs = entry.get("localizations", {})
        for lang in ("en", "ar"):
            if lang not in locs:
                errors.append(f"{path}[{key}]: missing '{lang}' localization")
                continue
            loc = locs[lang]
            if "stringUnit" in loc:
                val = loc["stringUnit"].get("value", "")
                if not isinstance(val, str) or not val.strip():
                    errors.append(f"{path}[{key}]({lang}): empty stringUnit value")
                elif is_shortcuts and "${applicationName}" not in val:
                    errors.append(f"{path}[{key}]({lang}): AppShortcut phrase missing ${{applicationName}}")
            elif "variations" in loc and "plural" in loc["variations"]:
                plural = loc["variations"]["plural"]
                required_forms = ("one", "other") if lang == "en" else ("zero", "one", "two", "few", "many", "other")
                for form in required_forms:
                    if form not in plural:
                        errors.append(f"{path}[{key}]({lang}): missing plural form '{form}'")
            else:
                errors.append(f"{path}[{key}]({lang}): missing stringUnit or plural variations")

        if "en" in locs and "ar" in locs:
            en_unit = locs["en"].get("stringUnit", {}).get("value")
            ar_unit = locs["ar"].get("stringUnit", {}).get("value")
            if isinstance(en_unit, str) and isinstance(ar_unit, str):
                en_ph = extract_placeholders(en_unit)
                ar_ph = extract_placeholders(ar_unit)
                if en_ph != ar_ph:
                    errors.append(f"{path}[{key}]: placeholder mismatch en={en_ph} ar={ar_ph}")

    return errors


def main() -> int:
    root = pathlib.Path(__file__).resolve().parent.parent
    catalogs = sorted(root.glob("App/Resources/*.xcstrings")) + sorted(
        root.glob("Packages/*/Sources/*/Resources/*.xcstrings")
    )
    if not catalogs:
        print("FAIL: No .xcstrings catalogs found")
        return 1

    all_errors: list[str] = []
    total_keys = 0
    for catalog in catalogs:
        is_shortcuts = catalog.name == "AppShortcuts.xcstrings"
        errs = validate_catalog(catalog, is_shortcuts=is_shortcuts)
        all_errors.extend(errs)
        try:
            total_keys += len(json.loads(catalog.read_text(encoding="utf-8")).get("strings", {}))
        except Exception:
            pass

    if all_errors:
        for err in all_errors:
            print(f"FAIL: {err}")
        return 1

    print(f"PASS: Validated {len(catalogs)} String Catalog(s), {total_keys} EN+AR entries")
    return 0


if __name__ == "__main__":
    sys.exit(main())
