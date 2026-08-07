#!/usr/bin/env bash
#
# Run fmt, validate and the native test suite across every module and
# environment.
#
# Everything here is OFFLINE: `terraform test` uses mock_provider, and
# `terraform init -backend=false` skips backend configuration. No AWS
# credentials are needed and nothing is created.
#
# Usage:
#   ./scripts/test-all.sh            # everything
#   ./scripts/test-all.sh validate   # skip the test suites (faster)

set -euo pipefail

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${REPO_ROOT}"

MODE="${1:-all}"

# A shared plugin cache stops every module directory downloading its own ~700MB
# copy of the AWS provider. Without this, a full run of this script downloads it
# eleven times.
export TF_PLUGIN_CACHE_DIR="${TF_PLUGIN_CACHE_DIR:-${HOME}/.terraform.d/plugin-cache}"
mkdir -p "${TF_PLUGIN_CACHE_DIR}"

if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
  GREEN=$'\033[32m'; RED=$'\033[31m'; DIM=$'\033[90m'; RESET=$'\033[0m'
else
  GREEN=""; RED=""; DIM=""; RESET=""
fi

FAILURES=0
TOTAL_TESTS=0

fail() { printf '%s FAIL %s%s\n' "${RED}" "${RESET}" "$1"; FAILURES=$((FAILURES + 1)); }
pass() { printf '%s  ok %s%s\n' "${GREEN}" "${RESET}" "$1"; }
note() { printf '%s      %s%s\n' "${DIM}" "$1" "${RESET}"; }

command -v terraform >/dev/null 2>&1 || {
  echo "terraform not found on PATH" >&2
  exit 1
}

# `terraform init` reads provider binaries from the shared plugin cache, and
# that read is occasionally transient-flaky -- a filesystem lock on Windows, a
# registry blip in CI. Retrying once turns a spurious red build into a two-second
# delay. A genuine failure still fails on the second attempt.
init_dir() {
  local dir="$1"
  terraform -chdir="${dir}" init -backend=false -input=false >/dev/null 2>&1 && return 0
  sleep 2
  terraform -chdir="${dir}" init -backend=false -input=false >/dev/null 2>&1
}

# ---------------------------------------------------------------------------
echo "== formatting =="
if terraform fmt -check -recursive >/dev/null 2>&1; then
  pass "terraform fmt"
else
  fail "terraform fmt -- run: terraform fmt -recursive"
  terraform fmt -check -recursive || true
fi
echo

# ---------------------------------------------------------------------------
echo "== validate =="
# `find` rather than a hardcoded list, so a new module is covered automatically
# instead of being silently untested.
while IFS= read -r dir; do
  [[ -z "${dir}" ]] && continue
  rel="${dir#"${REPO_ROOT}/"}"

  if ! init_dir "${dir}"; then
    fail "${rel} (init)"
    terraform -chdir="${dir}" init -backend=false -input=false 2>&1 | tail -10
    continue
  fi

  if terraform -chdir="${dir}" validate >/dev/null 2>&1; then
    pass "${rel}"
  else
    fail "${rel}"
    terraform -chdir="${dir}" validate || true
  fi
done < <(
  find "${REPO_ROOT}/modules" "${REPO_ROOT}/environments" "${REPO_ROOT}/bootstrap" \
    -name '*.tf' -not -path '*/.terraform/*' -exec dirname {} \; 2>/dev/null \
    | sort -u
)
echo

[[ "${MODE}" == "validate" ]] && {
  echo "skipping test suites (validate mode)"
  exit $(( FAILURES > 0 ? 1 : 0 ))
}

# ---------------------------------------------------------------------------
echo "== terraform test =="
while IFS= read -r testdir; do
  [[ -z "${testdir}" ]] && continue
  moduledir="$(dirname "${testdir}")"
  rel="${moduledir#"${REPO_ROOT}/"}"

  init_dir "${moduledir}" || true

  output="$(terraform -chdir="${moduledir}" test -no-color 2>&1)" && status=0 || status=$?

  # "Success! N passed, 0 failed."
  count="$(printf '%s' "${output}" | grep -oE 'Success! [0-9]+ passed' | grep -oE '[0-9]+' | head -1 || true)"

  if [[ ${status} -eq 0 ]]; then
    TOTAL_TESTS=$(( TOTAL_TESTS + ${count:-0} ))
    pass "${rel} (${count:-0} tests)"
  else
    fail "${rel}"
    printf '%s\n' "${output}" | tail -25
  fi
done < <(find "${REPO_ROOT}/modules" -type d -name tests -not -path '*/.terraform/*' | sort)

# ---------------------------------------------------------------------------
echo
if (( FAILURES > 0 )); then
  printf '%s%d check(s) FAILED%s\n' "${RED}" "${FAILURES}" "${RESET}"
  exit 1
fi
printf '%sall checks passed -- %d tests%s\n' "${GREEN}" "${TOTAL_TESTS}" "${RESET}"
