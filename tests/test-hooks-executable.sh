#!/usr/bin/env bash
# test-hooks-executable.sh -- every script registered in hooks/hooks.json must
# exist and be executable. Claude Code runs these commands by path, so a missing
# execute bit makes the hook fail with exit 126, which is a non-blocking error:
# the guard is silently disabled. Per-hook suites do not catch this because they
# drive the scripts through `bash <path>`.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/test-helper.sh"

REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

echo "=== hooks.json Executable Tests ==="
echo ""

check() {
  local desc="$1"
  shift
  TESTS_TOTAL=$((TESTS_TOTAL + 1))
  if "$@"; then
    echo -e "  ${GREEN}PASS${NC} $desc"
    TESTS_PASSED=$((TESTS_PASSED + 1))
  else
    echo -e "  ${RED}FAIL${NC} $desc"
    TESTS_FAILED=$((TESTS_FAILED + 1))
  fi
}

# Commands look like: "${CLAUDE_PLUGIN_ROOT}"/hooks/<name>.sh
SCRIPTS=$(jq -r '.hooks[][].hooks[].command // empty' "$REPO_DIR/hooks/hooks.json" \
  | grep -oE 'hooks/[A-Za-z0-9._/-]+\.sh' | sort -u || true)

# Guards against a vacuous pass if the command format changes.
check "hooks.json registers at least one hook script" test -n "$SCRIPTS"

while IFS= read -r script; do
  [ -n "$script" ] || continue
  check "$script exists and is executable" test -f "$REPO_DIR/$script" -a -x "$REPO_DIR/$script"
done <<<"$SCRIPTS"

echo ""
print_summary
