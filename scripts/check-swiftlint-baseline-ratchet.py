#!/usr/bin/env python3
"""Verify SwiftLint baseline ratchet rules between base and head baselines."""

import json
import sys
from collections import Counter
from pathlib import Path

PROTECTED_RULES = (
    "force_unwrapping",
    "deprecated_foreground_color",
    "deprecated_url_path_api",
    "inline_semicolon",
    "deprecated_overlay_background",
)

DEFAULT_SWIFTLINT_CONFIG = Path(__file__).resolve().parent.parent / ".swiftlint.yml"


def _strip_yaml_comment(line: str) -> str:
    in_single = False
    in_double = False
    escaped = False
    for idx, ch in enumerate(line):
        if escaped:
            escaped = False
            continue
        if ch == "\\" and in_double:
            escaped = True
            continue
        if ch == "'" and not in_double:
            in_single = not in_single
        elif ch == '"' and not in_single:
            in_double = not in_double
        elif ch == "#" and not in_single and not in_double:
            return line[:idx]
    return line


def parse_swiftlint_protected_rules(config_path: Path) -> set[str]:
    """Parse opt_in_rules and custom_rules from .swiftlint.yml using stdlib only."""
    text = config_path.read_text(encoding="utf-8")
    current_section: str | None = None
    custom_rule_indent: int | None = None
    found_sections: set[str] = set()
    rules: set[str] = set()

    for raw_line in text.splitlines():
        cleaned = _strip_yaml_comment(raw_line).rstrip()
        if not cleaned.strip():
            continue

        indent = len(cleaned) - len(cleaned.lstrip(" "))
        stripped = cleaned.lstrip(" ")

        if indent == 0:
            if stripped.endswith(":"):
                section_name = stripped[:-1].strip()
                current_section = section_name
                if section_name in ("opt_in_rules", "custom_rules"):
                    found_sections.add(section_name)
                if section_name == "custom_rules":
                    custom_rule_indent = None
            else:
                current_section = None
            continue

        if current_section == "opt_in_rules" and stripped.startswith("- "):
            rule_id = stripped[2:].strip().strip("'\"")
            if rule_id:
                rules.add(rule_id)
        elif current_section == "custom_rules":
            if custom_rule_indent is None:
                custom_rule_indent = indent
            if indent == custom_rule_indent and stripped.endswith(":"):
                rule_id = stripped[:-1].strip().strip("'\"")
                if rule_id:
                    rules.add(rule_id)

    missing_sections = [s for s in ("opt_in_rules", "custom_rules") if s not in found_sections]
    if missing_sections:
        raise ValueError(
            f"Missing expected section(s) {', '.join(missing_sections)} in {config_path}"
        )
    if not rules:
        raise ValueError(f"No opt_in_rules or custom_rules found in {config_path}")

    return rules


def verify_protected_rules_parity(config_path: Path = DEFAULT_SWIFTLINT_CONFIG) -> None:
    """Ensure PROTECTED_RULES covers all opt_in_rules and custom_rules in .swiftlint.yml."""
    configured_rules = parse_swiftlint_protected_rules(config_path)
    missing = sorted(configured_rules - set(PROTECTED_RULES))
    if missing:
        raise ValueError(
            "PROTECTED_RULES is out of sync with .swiftlint.yml; missing: "
            + ", ".join(missing)
        )


def load_baseline(path: str):
    with open(path, "r", encoding="utf-8") as fh:
        data = json.load(fh)
    if not isinstance(data, list):
        raise ValueError(f"Expected JSON array in {path}")
    return data


def summarize(entries):
    total = len(entries)
    errors = 0
    by_rule = Counter()
    by_rule_file = Counter()
    for entry in entries:
        violation = entry.get("violation") or {}
        rule = violation.get("ruleIdentifier") or "<unknown>"
        severity = str(violation.get("severity") or "").lower()
        location = violation.get("location") or {}
        file_path = location.get("file") or "<unknown>"
        if severity == "error":
            errors += 1
        by_rule[rule] += 1
        by_rule_file[(rule, file_path)] += 1
    return total, errors, by_rule, by_rule_file


def fmt_delta(delta: int) -> str:
    return f"+{delta}" if delta >= 0 else str(delta)


def main(argv: list[str]) -> int:
    if len(argv) != 3:
        print(f"Usage: {argv[0]} <base-baseline.json> <head-baseline.json>", file=sys.stderr)
        return 2

    try:
        verify_protected_rules_parity()
    except (OSError, ValueError) as exc:
        print(f"Error: protected rules parity check failed: {exc}", file=sys.stderr)
        return 1

    try:
        base_entries = load_baseline(argv[1])
        head_entries = load_baseline(argv[2])
    except (OSError, json.JSONDecodeError, ValueError) as exc:
        print(f"Error: failed to load baseline JSON: {exc}", file=sys.stderr)
        return 1

    base_total, base_errors, base_rules, base_rule_files = summarize(base_entries)
    head_total, head_errors, head_rules, head_rule_files = summarize(head_entries)

    print("SwiftLint baseline comparison (base -> PR):")
    print(f"  Total violations: {base_total} -> {head_total} ({fmt_delta(head_total - base_total)})")
    print(f"  Error violations: {base_errors} -> {head_errors} ({fmt_delta(head_errors - base_errors)})")

    all_rules = sorted(set(base_rules) | set(head_rules))
    changed_rules = [r for r in all_rules if base_rules[r] != head_rules[r]]
    print("Rule-by-rule delta:")
    if changed_rules:
        for rule in changed_rules:
            delta = head_rules[rule] - base_rules[rule]
            tag = " [protected]" if rule in PROTECTED_RULES else ""
            print(f"  {rule}: {base_rules[rule]} -> {head_rules[rule]} ({fmt_delta(delta)}){tag}")
    else:
        print("  No rule count changes.")

    failures = []
    if head_total > base_total:
        failures.append(
            f"Total baselined violations increased ({base_total} -> {head_total}, {fmt_delta(head_total - base_total)})"
        )
    if head_errors > base_errors:
        failures.append(
            f"Total baselined error violations increased ({base_errors} -> {head_errors}, {fmt_delta(head_errors - base_errors)})"
        )
    for rule in PROTECTED_RULES:
        if head_rules[rule] > base_rules[rule]:
            delta = head_rules[rule] - base_rules[rule]
            failures.append(
                f"Protected rule '{rule}' increased ({base_rules[rule]} -> {head_rules[rule]}, {fmt_delta(delta)})"
            )

    if failures:
        print("\nBaseline ratchet check failed:", file=sys.stderr)
        for msg in failures:
            print(f"  - {msg}", file=sys.stderr)
        increased_pairs = sorted(
            (rule, file_path, base_rule_files[(rule, file_path)], head_rule_files[(rule, file_path)])
            for (rule, file_path) in (set(base_rule_files) | set(head_rule_files))
            if head_rule_files[(rule, file_path)] > base_rule_files[(rule, file_path)]
        )
        if increased_pairs:
            print("\nAdded violations by rule and file:", file=sys.stderr)
            for rule, file_path, b_cnt, h_cnt in increased_pairs:
                print(
                    f"  - {rule} in {file_path}: {b_cnt} -> {h_cnt} ({fmt_delta(h_cnt - b_cnt)})",
                    file=sys.stderr,
                )
        return 1

    print("Baseline ratchet check passed.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
