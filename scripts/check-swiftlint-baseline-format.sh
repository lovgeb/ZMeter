#!/usr/bin/env bash
set -euo pipefail

BASELINE_FILE="${1:-.swiftlint-baseline.json}"

if ! command -v jq >/dev/null 2>&1; then
  echo "Error: jq is required to verify SwiftLint baseline formatting." >&2
  exit 1
fi

if [ ! -f "${BASELINE_FILE}" ]; then
  echo "Error: SwiftLint baseline file not found: ${BASELINE_FILE}" >&2
  exit 1
fi

TMP_FILE="$(mktemp)"
trap 'rm -f "${TMP_FILE}"' EXIT

jq -S 'if type == "array" then sort_by(.violation.location.file, .violation.location.line, .violation.location.character, .violation.ruleIdentifier) else error("Expected JSON array") end' \
  "${BASELINE_FILE}" > "${TMP_FILE}"

if ! cmp -s "${BASELINE_FILE}" "${TMP_FILE}"; then
  echo "Error: ${BASELINE_FILE} is not in canonical multi-line sorted format." >&2
  echo "Run 'make lint-baseline' locally to regenerate and format it." >&2
  exit 1
fi
