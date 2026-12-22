#!/usr/bin/env bash
# Tests for tools/eval-panel-yield.sh, the read-only aggregator of the
# multi-verifier's per-lens reports (eval-round-{n}-v{i}.md).
#
# (1) Differential: for every combination of per-lens verdicts the tool's
#     rebuilt merge must equal the merge the committed panel script
#     (skills/impl/workflows/eval-panel.mjs) computes, in both merge modes.
#     The panel script is run with stub sandbox globals, the same technique
#     tests/test-eval-panel-merge.mjs uses. Skipped when node is absent.
# (2) Summary counts on a hand-built fixture.
# (3) Usage errors, --help, and that the tool writes nothing.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/test-helper.sh
source "$SCRIPT_DIR/test-helper.sh"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
TOOL="$REPO_DIR/tools/eval-panel-yield.sh"
PANEL="$REPO_DIR/skills/impl/workflows/eval-panel.mjs"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

check() {
  local description="$1" result="$2"
  TESTS_TOTAL=$((TESTS_TOTAL + 1))
  if [ "$result" = "true" ]; then
    echo -e "  ${GREEN}PASS${NC} $description"
    TESTS_PASSED=$((TESTS_PASSED + 1))
  else
    echo -e "  ${RED}FAIL${NC} $description"
    TESTS_FAILED=$((TESTS_FAILED + 1))
  fi
}

# write_report <file> <status> <verdicts>: verdicts is a space-separated list
# of N:V with V = P (checked), F (FAILED), S (unchecked, silent) or O
# (omitted, also silent).
write_report() {
  local file="$1" status="$2" item n v
  mkdir -p "$(dirname "$file")"
  {
    printf '## Status: %s\n\n# Evaluation report\n\n' "$status"
    for item in $3; do
      n="${item%%:*}"; v="${item#*:}"
      case "$v" in
        P) printf -- '- [x] AC-%s: criterion %s holds\n' "$n" "$n" ;;
        F) printf -- '- [ ] AC-%s — FAILED: criterion %s does not hold\n' "$n" "$n" ;;
        S) printf -- '- [ ] AC-%s: criterion %s\n' "$n" "$n" ;;
        O) ;;
      esac
    done
  } > "$file"
}

echo "=== eval-panel-yield ==="

# --- (1) Differential against the panel's own merge ---------------------------
echo "- differential: tool merge == eval-panel.mjs merge"
DIFF_ROOT="$WORK/diff"
SPEC="$WORK/spec.tsv"
: > "$SPEC"
# Round 1: all three lenses valid, the 27 combinations of {P,F,S}.
# Round 2: V3 IN_PROGRESS (invalid), the 9 combinations of V1 x V2.
# Round 3: V1 IN_PROGRESS (invalid), the 9 combinations of V2 x V3.
build_round() {
  local round="$1" invalid="$2" a b c w1 w2 w3 n=0 l1="" l2="" l3=""
  for a in P F S; do for b in P F S; do for c in P F S; do
    w1="$a"; w2="$b"; w3="$c"
    # The invalid lens contributes one silent verdict per AC: keep one of its
    # three loop values and blank it (never reassign the loop variable).
    case "$invalid" in
      3) [ "$c" = "P" ] || continue; w3="S" ;;
      1) [ "$a" = "P" ] || continue; w1="S" ;;
    esac
    n=$((n + 1))
    l1="$l1 $n:$w1"; l2="$l2 $n:$w2"; l3="$l3 $n:$w3"
    printf '%s\tAC-%s\t%s\t%s\t%s\t%s\n' "$round" "$n" "$w1" "$w2" "$w3" "$invalid" >> "$SPEC"
  done; done; done
  local s1="FAIL" s2="FAIL" s3="FAIL"
  [ "$invalid" = "1" ] && s1="IN_PROGRESS"
  [ "$invalid" = "3" ] && s3="IN_PROGRESS"
  write_report "$DIFF_ROOT/t1/eval-round-$round-v1.md" "$s1" "$l1"
  write_report "$DIFF_ROOT/t1/eval-round-$round-v2.md" "$s2" "$l2"
  write_report "$DIFF_ROOT/t1/eval-round-$round-v3.md" "$s3" "$l3"
}
build_round 1 0
build_round 2 3
build_round 3 1

if command -v node >/dev/null 2>&1; then
  cat > "$WORK/oracle.mjs" <<'JS'
import { readFileSync } from "node:fs";
const [panelPath, specPath, refuteMerge] = process.argv.slice(2);
const src = readFileSync(panelPath, "utf8").replace(/^\s*export\s+const\s+meta\b/m, "const meta");
const AsyncFunction = Object.getPrototypeOf(async function () {}).constructor;
const body = new AsyncFunction("args", "agent", "parallel", "pipeline", "phase", "log", "budget", "workflow", src);
const rows = readFileSync(specPath, "utf8").trim().split("\n").map((l) => l.split("\t"));
const rounds = new Map();
for (const [round, ac, a, b, c, invalid] of rows) {
  if (!rounds.has(round)) rounds.set(round, { invalid, acs: [] });
  rounds.get(round).acs.push({ ac, v: [a, b, c] });
}
const word = { P: "PASS", F: "FAIL" };
for (const [round, r] of rounds) {
  const envelopes = [0, 1, 2].map((i) => ({
    status: String(i + 1) === r.invalid ? "IN_PROGRESS" : "FAIL",
    acs: r.acs.filter((x) => word[x.v[i]]).map((x) => ({ id: x.ac, verdict: word[x.v[i]] })),
    issues: [],
  }));
  const agent = async (_prompt, opts) => {
    const m = /\bV([123])\b/.exec(String((opts && opts.label) || ""));
    return envelopes[Number(m[1]) - 1];
  };
  const parallel = async (thunks) => Promise.all(thunks.map((t) => t()));
  const noop = () => {};
  const merged = await body(
    { evaluator_model: "opus", refute_merge: refuteMerge, round },
    agent, parallel, noop, noop, noop, { total: null, spent: () => 0, remaining: () => Infinity }, noop,
  );
  for (const x of merged.acs) console.log(`${round}\t${x.id}\t${x.verdict}`);
}
JS
  for mode in refute majority; do
    js_mode="auto"; [ "$mode" = "majority" ] && js_mode="off"
    expected="$(node "$WORK/oracle.mjs" "$PANEL" "$SPEC" "$js_mode" | LC_ALL=C sort)"
    actual="$(bash "$TOOL" --tsv --merge "$mode" "$DIFF_ROOT" | awk -F '\t' 'NR > 1 { print $2 "\t" $4 "\t" $8 }' | LC_ALL=C sort)"
    n_expected="$(printf '%s\n' "$expected" | grep -c . || true)"
    same="false"
    if [ -n "$expected" ] && [ "$expected" = "$actual" ]; then same="true"; fi
    # 27 + 9 + 9 combinations minus the all-silent one in each round = 42.
    check "merge=$mode: the panel renders 42 AC verdicts (26 + 8 + 8)" "$([ "$n_expected" -eq 42 ] && echo true || echo false)"
    check "merge=$mode: all $n_expected AC verdicts match eval-panel.mjs" "$same"
    if [ "$same" != "true" ]; then
      diff <(printf '%s\n' "$expected") <(printf '%s\n' "$actual") | head -20 || true
    fi
  done
else
  echo "  (skip) node not on PATH — differential check against eval-panel.mjs not run"
fi

# --- (2) Summary counts on a hand-built fixture -------------------------------
echo "- summary counts"
SUM_ROOT="$WORK/sum"
# Ticket A, Size M, round 1, all lenses valid:
#   AC-1 V1 F, V2 P, V3 P  -> refuted lone V1
#   AC-2 V1 P, V2 F, V3 F  -> FAIL, panel-only V2+V3
#   AC-3 V1 P, V2 P, V3 F  -> refuted lone V3
#   AC-4 V1 S, V2 P, V3 F  -> FAIL (silence is not refutation), V1 silent
#   AC-5 V1 F, V2 F, V3 P  -> FAIL, caught by V1
mkdir -p "$SUM_ROOT/a"
printf '# Ticket\n\n| Field | Value |\n|---|---|\n| Size | M |\n' > "$SUM_ROOT/a/ticket.md"
write_report "$SUM_ROOT/a/eval-round-1-v1.md" "FAIL" "1:F 2:P 3:P 4:S 5:F"
write_report "$SUM_ROOT/a/eval-round-1-v2.md" "FAIL" "1:P 2:F 3:P 4:P 5:F"
write_report "$SUM_ROOT/a/eval-round-1-v3.md" "FAIL-CRITICAL" "1:P 2:F 3:F 4:F 5:P"
# Ticket B, Size L, round 1, V3 invalid (IN_PROGRESS):
#   AC-1 V1 P, V2 F -> refuted lone V2 (the only other valid lens refutes)
#   AC-2 V1 P, V2 P -> PASS
printf '| Size | L |\n' > "$SUM_ROOT/b-ticket.md"
mkdir -p "$SUM_ROOT/b"; mv "$SUM_ROOT/b-ticket.md" "$SUM_ROOT/b/ticket.md"
write_report "$SUM_ROOT/b/eval-round-1-v1.md" "PASS" "1:P 2:P"
write_report "$SUM_ROOT/b/eval-round-1-v2.md" "FAIL" "1:F 2:P"
write_report "$SUM_ROOT/b/eval-round-1-v3.md" "IN_PROGRESS" "1:S 2:S"
# Ticket C, no ticket.md: round 2 has only V1 valid -> skipped; a valid V2
# report with no readable AC line counts as format drift.
write_report "$SUM_ROOT/c/eval-round-2-v1.md" "PASS" "1:P"
write_report "$SUM_ROOT/c/eval-round-2-v2.md" "IN_PROGRESS" "1:S"
write_report "$SUM_ROOT/c/eval-round-3-v1.md" "PASS" "1:P"
printf '## Status: PASS\n\nAll criteria hold.\n' > "$SUM_ROOT/c/eval-round-3-v2.md"
# Ticket D, no ticket.md: V1 invalid, V2 and V3 fail AC-1 -> FAIL, V1 invalid
# (never counted as panel-only).
write_report "$SUM_ROOT/d/eval-round-1-v1.md" "IN_PROGRESS" "1:S"
write_report "$SUM_ROOT/d/eval-round-1-v2.md" "FAIL" "1:F"
write_report "$SUM_ROOT/d/eval-round-1-v3.md" "FAIL" "1:F"

out="$(bash "$TOOL" "$SUM_ROOT")"
has() { if printf '%s\n' "$out" | grep -qF -- "$1"; then echo true; else echo false; fi; }
check "header names the merge rule" "$(has 'eval-panel-yield (merge=refute)')"
check "5 rounds in 4 dirs, 4 used, 1 skipped" "$(has 'panel rounds found: 5 in 4 ticket dirs; used: 4; skipped (fewer than 2 valid reports): 1')"
check "3 invalid report files (IN_PROGRESS)" "$(has 'invalid report files (IN_PROGRESS or no status): 3')"
check "1 valid report with no readable AC line" "$(has 'valid report files with no readable AC line (format drift?): 1')"
check "9 AC verdicts examined" "$(has 'AC verdicts examined: 9')"
check "4 merged FAILs" "$(has 'merged FAIL: 4')"
check "1 caught by V1" "$(has 'caught by V1 (runtime lens): 1')"
check "1 panel-only, V1 having rendered PASS (V2+V3)" "$(has 'panel-only (V1 rendered PASS): 1  [V2 only 0, V3 only 0, V2+V3 1]')"
check "V1 silent counted apart from panel-only" "$(has 'V1 silent on the AC: 1')"
check "V1 invalid counted apart from panel-only" "$(has 'V1 report invalid: 1')"
check "1 of 4 dirs has a panel-only FAIL" "$(has 'ticket dirs with at least one panel-only FAIL: 1 of 4')"
check "refuted lone FAILs V1 1, V2 1, V3 1" "$(has 'lone FAILs the merge refuted: V1 1, V2 1, V3 1')"
check "1 V3 FAIL-CRITICAL round" "$(has 'rounds with a FAIL-CRITICAL lens status: V1 0, V2 0, V3 1')"
check "Size M row" "$(printf '%s\n' "$out" | grep -qE '^  M +1 / 3 / 1$' && echo true || echo false)"
check "Size L row" "$(printf '%s\n' "$out" | grep -qE '^  L +1 / 0 / 0$' && echo true || echo false)"
check "Size unknown row (ticket C round 3 + ticket D)" "$(printf '%s\n' "$out" | grep -qE '^  unknown +2 / 1 / 0$' && echo true || echo false)"

out="$(bash "$TOOL" --merge majority "$SUM_ROOT")"
check "majority merge: AC-4 lone FAIL demoted, 3 merged FAILs" "$(has 'merged FAIL: 3')"

tsv="$(bash "$TOOL" --tsv "$SUM_ROOT")"
check "--tsv header" "$(printf '%s\n' "$tsv" | head -n 1 | grep -qF "$(printf 'ticket_dir\tround\tsize\tac\tv1\tv2\tv3\tmerged\tclass')" && echo true || echo false)"
check "--tsv row for AC-4 (silent V1)" "$(printf '%s\n' "$tsv" | grep -qF "$(printf '\t1\tM\tAC-4\t-\tPASS\tFAIL\tFAIL\tv1-silent')" && echo true || echo false)"
check "--tsv row for AC-2 (panel-only V2+V3)" "$(printf '%s\n' "$tsv" | grep -qF "$(printf '\t1\tM\tAC-2\tPASS\tFAIL\tFAIL\tFAIL\tpanel-only-v2+v3')" && echo true || echo false)"
check "--tsv row for ticket D (invalid V1)" "$(printf '%s\n' "$tsv" | grep -qF "$(printf '\tunknown\tAC-1\tx\tFAIL\tFAIL\tFAIL\tv1-invalid')" && echo true || echo false)"
check "--tsv marks the invalid lens as x" "$(printf '%s\n' "$tsv" | grep -qF "$(printf '\tL\tAC-1\tPASS\tFAIL\tx\tPASS\trefuted-lone-v2')" && echo true || echo false)"

out="$(bash "$TOOL" "$WORK/sum/a/..")"
check "a path with .. resolves the same rounds" "$(has 'panel rounds found: 5 in 4 ticket dirs')"

mkdir -p "$WORK/empty"
out="$(bash "$TOOL" "$WORK/empty")"
check "no reports: says so and exits 0" "$(has 'no per-lens reports')"

# --- (3) Usage, --help, read-only ---------------------------------------------
echo "- usage and read-only"
set +e
bash "$TOOL" >/dev/null 2>&1; rc_none=$?
bash "$TOOL" --merge bogus "$SUM_ROOT" >/dev/null 2>&1; rc_merge=$?
bash "$TOOL" "$WORK/does-not-exist" >/dev/null 2>&1; rc_dir=$?
bash "$TOOL" --bogus "$SUM_ROOT" >/dev/null 2>&1; rc_opt=$?
help_out="$(bash "$TOOL" --help 2>&1)"; rc_help=$?
set -e
check "no directory: exit 2" "$([ "$rc_none" -eq 2 ] && echo true || echo false)"
check "unknown --merge value: exit 2" "$([ "$rc_merge" -eq 2 ] && echo true || echo false)"
check "missing directory: exit 2" "$([ "$rc_dir" -eq 2 ] && echo true || echo false)"
check "unknown option: exit 2" "$([ "$rc_opt" -eq 2 ] && echo true || echo false)"
check "--help: exit 0 and shows usage" "$([ "$rc_help" -eq 0 ] && printf '%s' "$help_out" | grep -qF 'Usage:' && echo true || echo false)"

snapshot() { find "$WORK/sum" "$WORK/diff" -type f -exec cksum {} + | LC_ALL=C sort; }
before="$(snapshot)"
bash "$TOOL" "$WORK/sum" "$WORK/diff" >/dev/null
bash "$TOOL" --tsv "$WORK/sum" >/dev/null
after="$(snapshot)"
check "the tool writes nothing under the scanned roots" "$([ "$before" = "$after" ] && echo true || echo false)"

print_summary
