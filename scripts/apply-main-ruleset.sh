#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
RULESET_FILE="${RULESET_FILE:-${REPO_ROOT}/.github/rulesets/main.json}"
REPO="${1:-${GITHUB_REPOSITORY:-lovgeb/ZMeter}}"

if ! command -v gh >/dev/null 2>&1; then
  echo "Error: GitHub CLI (gh) is required to apply repository rulesets." >&2
  exit 1
fi

if ! command -v jq >/dev/null 2>&1; then
  echo "Error: jq is required to parse ${RULESET_FILE}." >&2
  exit 1
fi

if [ ! -f "${RULESET_FILE}" ]; then
  echo "Error: Ruleset file not found: ${RULESET_FILE}" >&2
  exit 1
fi

if ! jq -e . "${RULESET_FILE}" >/dev/null 2>&1; then
  echo "Error: Invalid JSON in ${RULESET_FILE}." >&2
  exit 1
fi

if ! gh auth status >/dev/null 2>&1; then
  echo "Error: gh is not authenticated. Run 'gh auth login' with repository admin credentials first." >&2
  exit 1
fi

RULESET_NAME="$(jq -r '.name // empty' "${RULESET_FILE}")"
if [ -z "${RULESET_NAME}" ]; then
  echo "Error: Ruleset file ${RULESET_FILE} must define a non-empty 'name' field." >&2
  exit 1
fi

EXISTING_ID="$(
  gh api "repos/${REPO}/rulesets" \
    --jq ".[] | select(.name == $(jq -Rn --arg n "${RULESET_NAME}" '$n')) | .id" \
    | head -n 1
)"

if [ -n "${EXISTING_ID}" ]; then
  echo "Updating existing '${RULESET_NAME}' ruleset (id=${EXISTING_ID}) on ${REPO}..."
  gh api \
    --method PUT \
    -H "Accept: application/vnd.github+json" \
    "repos/${REPO}/rulesets/${EXISTING_ID}" \
    --input "${RULESET_FILE}" >/dev/null
  echo "Updated ruleset '${RULESET_NAME}' (id=${EXISTING_ID}) on ${REPO}."
else
  echo "Creating '${RULESET_NAME}' ruleset on ${REPO}..."
  CREATED_ID="$(
    gh api \
      --method POST \
      -H "Accept: application/vnd.github+json" \
      "repos/${REPO}/rulesets" \
      --input "${RULESET_FILE}" \
      --jq '.id'
  )"
  echo "Created ruleset '${RULESET_NAME}' (id=${CREATED_ID}) on ${REPO}."
fi
