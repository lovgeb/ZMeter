#!/usr/bin/env python3
"""Validate ZMeter .lproj localization catalogs across all eight bundled locales.

Checks:
  - Required locales exist for Core (Localizable.strings + Localizable.stringsdict),
    App InfoPlist (InfoPlist.strings), and Widget (Localizable.strings).
  - Strict .strings syntax validation (escaped strings, '=' separator, ';' terminator,
    no duplicate keys, no empty values).
  - Strict .stringsdict XML plist validation (NSStringLocalizedFormatKey and plural specs).
  - 100% key parity between en.lproj and all seven non-English locales.
  - 100% printf format specifier parity (handling %% escapes and positional specifiers).
  - Simplified Chinese glossary check (forbids '智能体' in favor of 'Agent').
"""

from __future__ import annotations

import argparse
import os
import plistlib
import re
import sys
from collections import Counter
from pathlib import Path

REQUIRED_LOCALES = ("en", "zh-Hans", "zh-Hant", "ja", "ko", "de", "fr", "es")

FORMAT_SPEC_RE = re.compile(
    r"%%|%(?:(?P<pos>\d+)\$)?[-+# 0']*(?:\*|\d+)?(?:\.(?:\*|\d+))?"
    r"(?P<length>hh|h|ll|l|q|L|z|t|j)?(?P<type>[@dDuUxXoOfeEgGcCsSp])"
)


def report_error(message: str) -> None:
    if os.environ.get("GITHUB_ACTIONS") == "true":
        print(f"::error::{message}", file=sys.stderr)
    else:
        print(f"Error: {message}", file=sys.stderr)


def extract_format_specifiers(text: str) -> Counter[str]:
    """Return multiset of normalized format specifiers (ignoring positional index and %%)."""
    specs: Counter[str] = Counter()
    for match in FORMAT_SPEC_RE.finditer(text):
        token = match.group(0)
        if token == "%%":
            continue
        length = match.group("length") or ""
        conv = match.group("type")
        specs[f"%{length}{conv}"] += 1
    return specs


def parse_strings_file(path: Path) -> tuple[dict[str, str], list[str]]:
    """Strictly parse an Apple .strings file and return (entries, errors)."""
    errors: list[str] = []
    entries: dict[str, str] = {}
    if not path.is_file():
        return entries, [f"Missing strings file: {path}"]

    text = path.read_text(encoding="utf-8")
    n = len(text)
    i = 0
    line = 1

    def advance_ws_and_comments(idx: int, ln: int) -> tuple[int, int]:
        while idx < n:
            ch = text[idx]
            if ch in " \t\r":
                idx += 1
            elif ch == "\n":
                idx += 1
                ln += 1
            elif text.startswith("//", idx):
                nl = text.find("\n", idx)
                if nl == -1:
                    return n, ln
                idx = nl + 1
                ln += 1
            elif text.startswith("/*", idx):
                end = text.find("*/", idx + 2)
                if end == -1:
                    errors.append(f"{path}:{ln}: Unterminated block comment")
                    return n, ln
                ln += text.count("\n", idx, end + 2)
                idx = end + 2
            else:
                break
        return idx, ln

    def read_quoted(idx: int, ln: int) -> tuple[str | None, int, int]:
        if idx >= n or text[idx] != '"':
            errors.append(f"{path}:{ln}: Expected '\"'")
            return None, n, ln
        idx += 1
        buf: list[str] = []
        while idx < n:
            ch = text[idx]
            if ch == "\\":
                idx += 1
                if idx >= n:
                    errors.append(f"{path}:{ln}: Trailing backslash inside string")
                    return None, n, ln
                esc = text[idx]
                if esc == "n":
                    buf.append("\n")
                elif esc == "r":
                    buf.append("\r")
                elif esc == "t":
                    buf.append("\t")
                elif esc == '"':
                    buf.append('"')
                elif esc == "\\":
                    buf.append("\\")
                elif esc == "U" and idx + 4 < n:
                    hex_digits = text[idx + 1 : idx + 5]
                    try:
                        buf.append(chr(int(hex_digits, 16)))
                        idx += 4
                    except ValueError:
                        errors.append(f"{path}:{ln}: Invalid \\U escape '\\U{hex_digits}'")
                        return None, n, ln
                else:
                    buf.append(esc)
                idx += 1
            elif ch == '"':
                return "".join(buf), idx + 1, ln
            elif ch == "\n":
                errors.append(f"{path}:{ln}: Unescaped newline inside quoted string")
                return None, n, ln
            else:
                buf.append(ch)
                idx += 1
        errors.append(f"{path}:{ln}: Unterminated quoted string")
        return None, n, ln

    while True:
        i, line = advance_ws_and_comments(i, line)
        if i >= n:
            break
        key_line = line
        key, i, line = read_quoted(i, line)
        if key is None:
            break
        i, line = advance_ws_and_comments(i, line)
        if i >= n or text[i] != "=":
            errors.append(f"{path}:{line}: Expected '=' after key {key!r}")
            break
        i += 1
        i, line = advance_ws_and_comments(i, line)
        val, i, line = read_quoted(i, line)
        if val is None:
            break
        i, line = advance_ws_and_comments(i, line)
        if i >= n or text[i] != ";":
            errors.append(f"{path}:{line}: Expected ';' after value for key {key!r}")
            break
        i += 1

        if key in entries:
            errors.append(f"{path}:{key_line}: Duplicate key {key!r}")
        if not val.strip():
            errors.append(f"{path}:{key_line}: Empty value for key {key!r}")
        entries[key] = val

    return entries, errors


def validate_strings_group(
    group_name: str,
    base_dir: Path,
    filename: str,
    check_zh_glossary: bool = False,
) -> list[str]:
    errors: list[str] = []
    tables: dict[str, dict[str, str]] = {}

    for locale in REQUIRED_LOCALES:
        path = base_dir / f"{locale}.lproj" / filename
        entries, parse_errors = parse_strings_file(path)
        errors.extend(parse_errors)
        tables[locale] = entries

    en_table = tables.get("en", {})
    if not en_table:
        errors.append(f"{group_name}: en.lproj/{filename} has no entries")
        return errors

    en_keys = set(en_table.keys())
    for locale in REQUIRED_LOCALES:
        if locale == "en":
            continue
        loc_table = tables.get(locale, {})
        loc_keys = set(loc_table.keys())

        missing = sorted(en_keys - loc_keys)
        extra = sorted(loc_keys - en_keys)
        if missing:
            sample = ", ".join(repr(k) for k in missing[:10])
            suffix = f" (+{len(missing) - 10} more)" if len(missing) > 10 else ""
            errors.append(f"{group_name} ({locale}): missing {len(missing)} key(s): {sample}{suffix}")
        if extra:
            sample = ", ".join(repr(k) for k in extra[:10])
            suffix = f" (+{len(extra) - 10} more)" if len(extra) > 10 else ""
            errors.append(f"{group_name} ({locale}): unexpected extra {len(extra)} key(s): {sample}{suffix}")

        for key in sorted(en_keys & loc_keys):
            en_specs = extract_format_specifiers(en_table[key])
            loc_specs = extract_format_specifiers(loc_table[key])
            if en_specs != loc_specs:
                errors.append(
                    f"{group_name} ({locale}): format specifier mismatch for key {key!r}: "
                    f"en={dict(en_specs)} vs {locale}={dict(loc_specs)}"
                )

    if check_zh_glossary:
        for key, value in tables.get("zh-Hans", {}).items():
            if "智能体" in value:
                errors.append(
                    f"{group_name} (zh-Hans): forbidden glossary term '智能体' in key {key!r} (use 'Agent')"
                )

    return errors


def validate_stringsdict_group(group_name: str, base_dir: Path, filename: str) -> list[str]:
    errors: list[str] = []
    tables: dict[str, dict] = {}

    for locale in REQUIRED_LOCALES:
        path = base_dir / f"{locale}.lproj" / filename
        if not path.is_file():
            errors.append(f"Missing stringsdict file: {path}")
            continue
        try:
            with path.open("rb") as fh:
                parsed = plistlib.load(fh)
        except Exception as exc:  # noqa: BLE001
            errors.append(f"Invalid plist syntax in {path}: {exc}")
            continue
        if not isinstance(parsed, dict) or not parsed:
            errors.append(f"{path}: expected non-empty dictionary root")
            continue

        for key, entry in parsed.items():
            if not isinstance(entry, dict):
                errors.append(f"{path}: entry {key!r} must be a dictionary")
                continue
            fmt = entry.get("NSStringLocalizedFormatKey")
            if not isinstance(fmt, str) or not fmt.strip():
                errors.append(f"{path}: entry {key!r} missing NSStringLocalizedFormatKey")
            plural_vars = [
                (var_name, spec)
                for var_name, spec in entry.items()
                if var_name != "NSStringLocalizedFormatKey"
            ]
            if not plural_vars:
                errors.append(f"{path}: entry {key!r} has no plural variable specification")
            for var_name, spec in plural_vars:
                if not isinstance(spec, dict):
                    errors.append(f"{path}: variable {var_name!r} in {key!r} must be a dictionary")
                    continue
                if spec.get("NSStringFormatSpecTypeKey") != "NSStringPluralRuleType":
                    errors.append(f"{path}: variable {var_name!r} in {key!r} must use NSStringPluralRuleType")
                if "other" not in spec or not isinstance(spec["other"], str) or not spec["other"].strip():
                    errors.append(f"{path}: variable {var_name!r} in {key!r} must define non-empty 'other' rule")

        tables[locale] = parsed

    en_keys = set(tables.get("en", {}).keys())
    for locale in REQUIRED_LOCALES:
        if locale == "en" or locale not in tables:
            continue
        loc_keys = set(tables[locale].keys())
        missing = sorted(en_keys - loc_keys)
        extra = sorted(loc_keys - en_keys)
        if missing:
            errors.append(f"{group_name} ({locale}): missing stringsdict key(s): {missing}")
        if extra:
            errors.append(f"{group_name} ({locale}): extra stringsdict key(s): {extra}")

    return errors


def validate_repository(root: Path) -> list[str]:
    errors: list[str] = []
    errors.extend(
        validate_strings_group(
            "Core Localizable.strings",
            root / "Sources/ZMeterCore/Resources",
            "Localizable.strings",
            check_zh_glossary=True,
        )
    )
    errors.extend(
        validate_stringsdict_group(
            "Core Localizable.stringsdict",
            root / "Sources/ZMeterCore/Resources",
            "Localizable.stringsdict",
        )
    )
    errors.extend(
        validate_strings_group(
            "App InfoPlist.strings",
            root / "Resources/AppLocalization",
            "InfoPlist.strings",
        )
    )
    errors.extend(
        validate_strings_group(
            "Widget Localizable.strings",
            root / "Resources/ZMeterWidget",
            "Localizable.strings",
            check_zh_glossary=True,
        )
    )
    return errors


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Validate ZMeter .lproj Localizable.strings, Localizable.stringsdict, and InfoPlist.strings catalogs."
    )
    parser.add_argument(
        "--root",
        type=Path,
        default=Path("."),
        help="Repository root directory (default: current working directory).",
    )
    args = parser.parse_args()
    errors = validate_repository(args.root.resolve())
    if errors:
        for err in errors:
            report_error(err)
        return 1

    print(
        f"OK: validated {len(REQUIRED_LOCALES)} locales "
        f"({', '.join(REQUIRED_LOCALES)}) across core, stringsdict, InfoPlist, and widget catalogs."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
