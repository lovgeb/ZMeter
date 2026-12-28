#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
RULESET_FILE="${RULESET_FILE:-${REPO_ROOT}/.github/rulesets/main.json}"

CHECK_ONLY=false
REPO=""

usage() {
  cat <<EOF
Usage: $(basename "$0") [--check] [owner/repo]

Applies or verifies the repository ruleset defined in .github/rulesets/main.json.

Options:
  --check      Verify live GitHub ruleset matches local config without modifying GitHub.
  -h, --help   Show this help message.
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --check)
      CHECK_ONLY=true
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    -*)
      echo "Error: Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
    *)
      if [ -n "${REPO}" ]; then
        echo "Error: Unexpected extra argument: $1" >&2
        usage >&2
        exit 2
      fi
      REPO="$1"
      ;;
  esac
  shift
done

REPO="${REPO:-${GITHUB_REPOSITORY:-lovgeb/ZMeter}}"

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
  gh api \
    --paginate \
    -H "Accept: application/vnd.github+json" \
    "repos/${REPO}/rulesets?includes_parents=false" \
    | jq -rs --arg name "${RULESET_NAME}" \
      'add // [] | map(select(.name == $name and .source_type == "Repository" and .target == "branch")) | .[0].id // empty'
)"

normalize_ruleset() {
  jq -S '
    {
      name,
      target,
      enforcement,
      bypass_actors: ((.bypass_actors // []) | sort_by(.actor_type, .actor_id, .bypass_mode)),
      conditions: (
        (.conditions // {})
        | if has("ref_name") then
            .ref_name |= {
              include: ((.include // []) | sort),
              exclude: ((.exclude // []) | sort)
            }
          else .
          end
      ),
      rules: (
        (.rules // [])
        | map(
            if .type == "required_status_checks" and (.parameters.required_status_checks? != null) then
              .parameters.required_status_checks |= sort_by(.context, (.integration_id // 0))
            else .
            end
          )
        | sort_by(.type)
      )
    }
  '
}

if [ "${CHECK_ONLY}" = true ]; then
  if [ -z "${EXISTING_ID}" ]; then
    echo "Error: Repository branch ruleset '${RULESET_NAME}' not found on ${REPO}." >&2
    exit 1
  fi

  TMP_DIR="$(mktemp -d)"
  trap 'rm -rf "${TMP_DIR}"' EXIT

  normalize_ruleset < "${RULESET_FILE}" > "${TMP_DIR}/expected.json"
  gh api \
    -H "Accept: application/vnd.github+json" \
    "repos/${REPO}/rulesets/${EXISTING_ID}" \
    | normalize_ruleset > "${TMP_DIR}/actual.json"

  if diff -u "${TMP_DIR}/expected.json" "${TMP_DIR}/actual.json" > "${TMP_DIR}/diff.txt"; then
    echo "Ruleset '${RULESET_NAME}' (id=${EXISTING_ID}) on ${REPO} matches ${RULESET_FILE}."
    exit 0
  else
    echo "Error: Ruleset '${RULESET_NAME}' (id=${EXISTING_ID}) on ${REPO} has drifted from ${RULESET_FILE}:" >&2
    cat "${TMP_DIR}/diff.txt" >&2
    exit 1
  fi
fi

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
