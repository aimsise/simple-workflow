#!/usr/bin/env bash
# Tests for tools/session-cost.sh -- the read-only per-agent-type token and
# turn table built from one session's transcript files.
#
# Matrix: per-type aggregation over several transcripts, de-duplication of a
# response logged once per content block, max_turns, the seconds span, the
# `(main)` row from the sibling transcript, the total row, a missing meta file
# (`(unknown)`), unparsable and unrelated lines skipped, --tsv, a trailing
# slash, the error exits (no argument, not a directory, no transcript, an
# unknown option) and that nothing is written under the session directory.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/test-helper.sh"

REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
TOOL="$REPO_DIR/tools/session-cost.sh"

FIX=$(mktemp -d)
trap 'rm -rf "$FIX"' EXIT

echo "=== session-cost.sh Tests ==="
echo ""

# assert_true <description> <true|false>
assert_true() {
  TESTS_TOTAL=$((TESTS_TOTAL + 1))
  if [ "$2" = "true" ]; then
    echo -e "  ${GREEN}PASS${NC} $1"; TESTS_PASSED=$((TESTS_PASSED + 1))
  else
    echo -e "  ${RED}FAIL${NC} $1"; TESTS_FAILED=$((TESTS_FAILED + 1))
  fi
}

# line <message-id> <timestamp> <input> <cache_write> <cache_read> <output>
line() {
  jq -c -n --arg id "$1" --arg ts "$2" --argjson i "$3" --argjson cw "$4" --argjson cr "$5" --argjson o "$6" \
    '{type: "assistant", timestamp: $ts, message: {id: $id, usage: {input_tokens: $i, cache_creation_input_tokens: $cw, cache_read_input_tokens: $cr, output_tokens: $o}}}'
}

S="$FIX/proj/sess-1"
mkdir -p "$S/subagents"
{
  line m1 2026-01-01T00:00:00.000Z 10 100 0 5
  line m1 2026-01-01T00:00:01.500Z 10 100 0 5
  echo 'not json at all'
  echo '{"type":"user","message":{"content":"hi"}}'
  echo '{"type":"assistant","message":{"id":"x","content":[]}}'
  line m2 2026-01-01T00:00:10.000Z 1 0 100 7
} > "$S/subagents/agent-a.jsonl"
echo '{"agentType":"simple-workflow:implementer"}' > "$S/subagents/agent-a.meta.json"
{
  line n1 2026-01-01T00:01:00Z 2 0 0 3
  line n2 2026-01-01T00:01:05Z 2 0 0 3
  line n3 2026-01-01T00:01:30Z 2 0 0 3
} > "$S/subagents/agent-b.jsonl"
echo '{"agentType":"simple-workflow:implementer"}' > "$S/subagents/agent-b.meta.json"
line p1 2026-01-01T00:02:00Z 4 0 0 9 > "$S/subagents/agent-c.jsonl"
# An agent a workflow started sits one directory deeper; a .jsonl file with no
# model response beside it is not a transcript.
mkdir -p "$S/subagents/workflows/wf_1"
line w1 2026-01-01T00:03:00Z 6 0 0 11 > "$S/subagents/workflows/wf_1/agent-d.jsonl"
echo '{"agentType":"workflow-subagent"}' > "$S/subagents/workflows/wf_1/agent-d.meta.json"
echo '{"type":"journal","step":1}' > "$S/subagents/workflows/wf_1/journal.jsonl"
line q1 2026-01-01T00:00:00Z 1000 0 0 50 > "$FIX/proj/sess-1.jsonl"

BEFORE=$(find "$FIX" -type f | LC_ALL=C sort | xargs cksum)
OUT=$(bash "$TOOL" --tsv "$S" 2>"$FIX/err"); RC=$?
AFTER=$(find "$FIX" -type f ! -name err | LC_ALL=C sort | xargs cksum)

row() { printf '%s\n' "$OUT" | awk -F'\t' -v k="$1" '$1 == k { print; exit }'; }
TAB=$'\t'

assert_true "exit 0 with a table" "$([ "$RC" -eq 0 ] && echo true || echo false)"
assert_true "header row" "$([ "$(printf '%s\n' "$OUT" | head -1)" = "agent_type${TAB}agents${TAB}turns${TAB}max_turns${TAB}input${TAB}cache_write${TAB}cache_read${TAB}output${TAB}seconds" ] && echo true || echo false)"
assert_true "implementer: 2 transcripts, 5 turns (duplicate block and unrelated lines not counted), max 3, sums, 10s + 30s" \
  "$([ "$(row simple-workflow:implementer)" = "simple-workflow:implementer${TAB}2${TAB}5${TAB}3${TAB}17${TAB}100${TAB}100${TAB}21${TAB}40" ] && echo true || echo false)"
assert_true "a transcript without a meta file is (unknown)" \
  "$([ "$(row '(unknown)')" = "(unknown)${TAB}1${TAB}1${TAB}1${TAB}4${TAB}0${TAB}0${TAB}9${TAB}0" ] && echo true || echo false)"
assert_true "the sibling transcript is the (main) row" \
  "$([ "$(row '(main)')" = "(main)${TAB}1${TAB}1${TAB}1${TAB}1000${TAB}0${TAB}0${TAB}50${TAB}0" ] && echo true || echo false)"
assert_true "a nested workflow agent is counted; a response-less .jsonl beside it is not" \
  "$([ "$(row workflow-subagent)" = "workflow-subagent${TAB}1${TAB}1${TAB}1${TAB}6${TAB}0${TAB}0${TAB}11${TAB}0" ] && echo true || echo false)"
assert_true "total row is last and sums every row" \
  "$([ "$(printf '%s\n' "$OUT" | tail -1)" = "total${TAB}5${TAB}8${TAB}${TAB}1027${TAB}100${TAB}100${TAB}91${TAB}40" ] && echo true || echo false)"
assert_true "nothing written or changed under the session directory" "$([ "$BEFORE" = "$AFTER" ] && echo true || echo false)"

OUT2=$(bash "$TOOL" "$S/" 2>/dev/null); RC2=$?
assert_true "aligned output with a trailing slash: exit 0, names the transcript count" \
  "$([ "$RC2" -eq 0 ] && printf '%s' "$OUT2" | grep -qF '5 transcript(s) read.' && echo true || echo false)"
assert_true "aligned output carries no path" "$([ "$(printf '%s' "$OUT2" | grep -cF "$FIX" || true)" = "0" ] && echo true || echo false)"

bash "$TOOL" >/dev/null 2>&1; RC3=$?
assert_true "no argument -> exit 1" "$([ "$RC3" -eq 1 ] && echo true || echo false)"
bash "$TOOL" "$FIX/missing" >/dev/null 2>&1; RC4=$?
assert_true "not a directory -> exit 1" "$([ "$RC4" -eq 1 ] && echo true || echo false)"
mkdir -p "$FIX/empty/subagents"
ERR5=$(bash "$TOOL" "$FIX/empty" 2>&1 >/dev/null); RC5=$?
assert_true "no transcript -> exit 1 with a message that names no path" \
  "$([ "$RC5" -eq 1 ] && [ -n "$ERR5" ] && [ "$(printf '%s' "$ERR5" | grep -cF "$FIX" || true)" = "0" ] && echo true || echo false)"
bash "$TOOL" --bogus "$S" >/dev/null 2>&1; RC6=$?
assert_true "unknown option -> exit 1" "$([ "$RC6" -eq 1 ] && echo true || echo false)"
bash "$TOOL" --help >/dev/null 2>&1; RC7=$?
assert_true "--help -> exit 0" "$([ "$RC7" -eq 0 ] && echo true || echo false)"

echo ""
print_summary
