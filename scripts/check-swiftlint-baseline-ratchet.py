#!/usr/bin/env python3
"""Verify SwiftLint baseline ratchet rules between base and head baselines."""

import json
import sys
from collections import Counter

PROTECTED_RULES = (
    "force_unwrapping",
    "deprecated_foreground_color",
    "deprecated_url_path_api",
    "inline_semicolon",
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
