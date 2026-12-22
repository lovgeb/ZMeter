#!/usr/bin/env python3
"""Validate synchronized version and build metadata across ZMeter release files.

Checks:
  - Resources/Info.plist (CFBundleShortVersionString, CFBundleVersion)
  - Resources/ZMeterWidget-Info.plist (CFBundleShortVersionString, CFBundleVersion)
  - project.yml (settings.base.MARKETING_VERSION, settings.base.CURRENT_PROJECT_VERSION)
  - Optional RELEASE_TAG env var or --tag argument (vMAJOR.MINOR.PATCH[-prerelease])
"""

from __future__ import annotations

import argparse
import os
import plistlib
import re
import sys
from pathlib import Path

SEMVER_RE = re.compile(r"^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$")
TAG_RE = re.compile(r"^v([0-9]+\.[0-9]+\.[0-9]+)(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?$")
BUILD_RE = re.compile(r"^[0-9]+$")


def fail(message: str) -> None:
    if os.environ.get("GITHUB_ACTIONS") == "true":
        print(f"::error::{message}", file=sys.stderr)
    else:
        print(f"Error: {message}", file=sys.stderr)


def read_plist_versions(path: Path) -> tuple[str, str]:
    if not path.is_file():
        raise ValueError(f"Missing plist file: {path}")
    with path.open("rb") as fh:
        data = plistlib.load(fh)
    if not isinstance(data, dict):
        raise ValueError(f"Unexpected plist root in {path}")
    short_version = data.get("CFBundleShortVersionString")
    bundle_version = data.get("CFBundleVersion")
    if not isinstance(short_version, str) or not short_version.strip():
        raise ValueError(f"Missing or empty CFBundleShortVersionString in {path}")
    if not isinstance(bundle_version, str) or not bundle_version.strip():
        raise ValueError(f"Missing or empty CFBundleVersion in {path}")
    return short_version.strip(), bundle_version.strip()


def _unquote_yaml_scalar(raw: str) -> str:
    value = raw.strip()
    if len(value) >= 2 and value[0] == value[-1] and value[0] in ("'", '"'):
        return value[1:-1].strip()
    # Strip trailing inline comment if unquoted
    if " #" in value:
        value = value.split(" #", 1)[0].strip()
    return value


def read_project_yml_versions(path: Path) -> tuple[str, str]:
    if not path.is_file():
        raise ValueError(f"Missing project spec: {path}")

    in_settings = False
    settings_indent = -1
    in_base = False
    base_indent = -1
    marketing_version: str | None = None
    current_project_version: str | None = None

    for raw_line in path.read_text(encoding="utf-8").splitlines():
        stripped = raw_line.strip()
        if not stripped or stripped.startswith("#"):
            continue

        indent = len(raw_line) - len(raw_line.lstrip(" "))

        if not in_settings:
            if stripped == "settings:" and indent == 0:
                in_settings = True
                settings_indent = indent
            continue

        if indent <= settings_indent:
            break

        if not in_base:
            if stripped == "base:":
                in_base = True
                base_indent = indent
            continue

        if indent <= base_indent:
            break

        if ":" not in stripped:
            continue

        key, raw_val = stripped.split(":", 1)
        key = key.strip()
        val = _unquote_yaml_scalar(raw_val)
        if key == "MARKETING_VERSION":
            marketing_version = val
        elif key == "CURRENT_PROJECT_VERSION":
            current_project_version = val

    if not marketing_version:
        raise ValueError(f"Missing settings.base.MARKETING_VERSION in {path}")
    if not current_project_version:
        raise ValueError(f"Missing settings.base.CURRENT_PROJECT_VERSION in {path}")
    return marketing_version, current_project_version


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Validate version and build metadata across Info.plist, ZMeterWidget-Info.plist, and project.yml."
    )
    parser.add_argument(
        "--root",
        type=Path,
        default=Path("."),
        help="Repository root directory (default: current working directory).",
    )
    parser.add_argument(
        "--tag",
        default=os.environ.get("RELEASE_TAG", ""),
        help="Optional release tag to verify against version metadata (default: RELEASE_TAG env var).",
    )
    args = parser.parse_args()

    root: Path = args.root
    app_plist = root / "Resources" / "Info.plist"
    widget_plist = root / "Resources" / "ZMeterWidget-Info.plist"
    project_yml = root / "project.yml"

    errors: list[str] = []

    try:
        app_version, app_build = read_plist_versions(app_plist)
        widget_version, widget_build = read_plist_versions(widget_plist)
        proj_version, proj_build = read_project_yml_versions(project_yml)
    except ValueError as exc:
        fail(str(exc))
        return 1

    sources = [
        ("Resources/Info.plist (CFBundleShortVersionString)", app_version),
        ("Resources/ZMeterWidget-Info.plist (CFBundleShortVersionString)", widget_version),
        ("project.yml (MARKETING_VERSION)", proj_version),
    ]
    for label, value in sources:
        if not SEMVER_RE.match(value):
            errors.append(
                f"{label}='{value}' is not a valid semantic version (expected MAJOR.MINOR.PATCH)."
            )

    build_sources = [
        ("Resources/Info.plist (CFBundleVersion)", app_build),
        ("Resources/ZMeterWidget-Info.plist (CFBundleVersion)", widget_build),
        ("project.yml (CURRENT_PROJECT_VERSION)", proj_build),
    ]
    for label, value in build_sources:
        if not BUILD_RE.match(value):
            errors.append(f"{label}='{value}' must be a non-empty integer.")

    if len({app_version, widget_version, proj_version}) != 1:
        errors.append(
            "Marketing version mismatch: "
            f"Resources/Info.plist={app_version}, "
            f"Resources/ZMeterWidget-Info.plist={widget_version}, "
            f"project.yml={proj_version}."
        )

    if len({app_build, widget_build, proj_build}) != 1:
        errors.append(
            "Build number mismatch: "
            f"Resources/Info.plist={app_build}, "
            f"Resources/ZMeterWidget-Info.plist={widget_build}, "
            f"project.yml={proj_build}."
        )

    release_tag = args.tag.strip()
    if release_tag:
        match = TAG_RE.match(release_tag)
        if not match:
            errors.append(
                f"Tag '{release_tag}' is not a valid semantic version tag (expected vMAJOR.MINOR.PATCH)."
            )
        else:
            tag_version = match.group(1)
            if tag_version != app_version:
                errors.append(
                    f"Tag version '{tag_version}' (from '{release_tag}') does not match "
                    f"synchronized version '{app_version}'."
                )

    if errors:
        for err in errors:
            fail(err)
        return 1

    summary = (
        f"Verified version metadata across Resources/Info.plist, "
        f"Resources/ZMeterWidget-Info.plist, and project.yml "
        f"(version {app_version}, build {app_build})"
    )
    if release_tag:
        summary += f" matching tag {release_tag}"
    print(summary + ".")
    return 0


if __name__ == "__main__":
    sys.exit(main())
