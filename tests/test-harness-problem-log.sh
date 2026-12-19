#!/usr/bin/env bash
# Behaviour tests for hooks/harness-problem-log.sh -- the SubagentStop hook
# that appends one JSON row per bullet of a subagent's `## Harness problems`
# section to <root>/.simple-workflow/metrics/harness-problems.jsonl (schema:
# docs/state-schema.md `## Harness problem log`).
#
# Every case asserts exit 0 AND an empty stdout: exit 2 on SubagentStop would
# keep the subagent from stopping, and stdout JSON would be read as a decision.
#
# Matrix: recording (fields, kind normalisation, the 200-character cut, the
# home-path replacement, the five-bullet cap), section scoping (no section,
# the LAST section wins, a following heading ends it, bullets outside the
# section, fenced lines skipped unless nothing unfenced was found, case and
# heading level, CRLF, placeholder / none bullets), the transcript fallback for
# a payload without last_assistant_message, agent scoping (namespaced
# and bare plugin agents, a foreign agent, an absent or path-like agent_type),
# duplicates (the same stop twice, a different agent_id), the log root, the
# kill-switch tri-state plus an unknown value, the fail-open paths (jq absent,
# empty and unparsable stdin, unwritable directory, a stale lock), the no-path
# guarantee on rows and stderr, and concurrent appends.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/test-helper.sh"

REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
HOOK="$HOOK_DIR/harness-problem-log.sh"
PLUGIN_VERSION=$(jq -r '.version' "$REPO_DIR/.claude-plugin/plugin.json")
BASH_BIN=$(command -v bash)

FIXROOT=$(mktemp -d)
cleanup() {
  chmod -R u+w "$FIXROOT" 2>/dev/null || true
  rm -rf "$FIXROOT"
}
trap cleanup EXIT

# The hook raises its log root to the nearest ancestor holding
# .simple-workflow/backlog/; with such an ancestor above the fixtures every row
# would land there, so fail legibly instead.
_anc="$(dirname "$FIXROOT")"
while [ "$_anc" != "/" ] && [ -n "$_anc" ]; do
  if [ -d "$_anc/.simple-workflow/backlog" ]; then
    echo "test-harness-problem-log.sh: a fixture ancestor holds .simple-workflow/backlog/; point TMPDIR outside any project" >&2
    exit 1
  fi
  _anc="$(dirname "$_anc")"
done

echo "=== harness-problem-log.sh Tests ==="
echo ""

pass_local() { echo -e "  ${GREEN}PASS${NC} $1"; TESTS_PASSED=$((TESTS_PASSED + 1)); TESTS_TOTAL=$((TESTS_TOTAL + 1)); }
fail_local() {
  echo -e "  ${RED}FAIL${NC} $1"
  echo -e "       RC=$LAST_EXIT_CODE OUT=[$LAST_STDOUT] ERR=[$LAST_STDERR]"
  TESTS_FAILED=$((TESTS_FAILED + 1)); TESTS_TOTAL=$((TESTS_TOTAL + 1))
}

# check <description> <true|false>: passes only when the hook also exited 0
# with an empty stdout.
check() {
  if [ "$LAST_EXIT_CODE" -eq 0 ] && [ -z "$LAST_STDOUT" ] && [ "$2" = "true" ]; then
    pass_local "$1"
  else
    fail_local "$1"
  fi
}
cond() { if "$@"; then echo true; else echo false; fi; }

newproj() { mktemp -d "$FIXROOT/proj.XXXXXX"; }
lfile() { printf '%s/.simple-workflow/metrics/harness-problems.jsonl' "$1"; }
line_count() {
  if [ -f "$1" ]; then wc -l < "$1" | tr -d '[:space:]'; else printf '0'; fi
}
row_field() { sed -n "${2}p" "$1" | jq -r "$3" 2>/dev/null; }

# payload <cwd> <session_id> <agent_type|__absent__> <message> [agent_id]
payload() {
  jq -n --arg cwd "$1" --arg sid "$2" --arg at "$3" --arg msg "$4" --arg aid "${5:-agent-1}" \
    '{session_id: $sid,
      transcript_path: ($cwd + "/.claude/projects/p/" + $sid + ".jsonl"),
      cwd: $cwd, hook_event_name: "SubagentStop", stop_hook_active: false, agent_id: $aid,
      agent_transcript_path: ($cwd + "/.claude/projects/p/subagents/agent-" + $aid + ".jsonl"),
      last_assistant_message: $msg}
     + (if $at == "__absent__" then {} else {agent_type: $at} end)'
}

RUN_DIR="$FIXROOT"
run_hpl() {
  local p="$1" so se
  shift
  so=$(mktemp); se=$(mktemp)
  printf '%s' "$p" | (cd "$RUN_DIR" && env -u SW_HARNESS_PROBLEM_LOG_MODE "$@" bash "$HOOK") >"$so" 2>"$se"
  LAST_EXIT_CODE=$?
  LAST_STDOUT=$(cat "$so"); LAST_STDERR=$(cat "$se"); rm -f "$so" "$se"
}

SEC=$'## Result\n**Status**: partial\n**Output**: notes.md\n\n## Harness problems\n- kind=missing-input; what=the plan file named in the prompt is empty\n- kind=tool-failure; what=the search returned nothing and no error'

# ---- recording --------------------------------------------------------------
echo "--- recording ---"
P1=$(newproj); F1=$(lfile "$P1")
run_hpl "$(payload "$P1" sess-1 simple-workflow:implementer "$SEC")"
check "two bullets -> two rows" "$(cond [ "$(line_count "$F1")" = "2" ])"
check "row 1 fields" "$(cond [ "$(row_field "$F1" 1 '[.event,.session_id,.agent_id,.agent_type,.kind,.what,.plugin_version] | join("|")')" = "harness_problem|sess-1|agent-1|implementer|missing-input|the plan file named in the prompt is empty|$PLUGIN_VERSION" ])"
check "row 2 kind" "$(cond [ "$(row_field "$F1" 2 '.kind')" = "tool-failure" ])"
check "ts is UTC ISO-8601" "$(cond [ "$(row_field "$F1" 1 '.ts | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")')" = "true" ])"
check "row keys are exactly the schema" "$(cond [ "$(row_field "$F1" 1 'keys | join(",")')" = "agent_id,agent_type,event,kind,plugin_version,session_id,ts,what" ])"
check "stderr reports the counts" "$(cond [ "$LAST_STDERR" = "[HARNESS-PROBLEM-LOG] agent=implementer appended=2 duplicate=0" ])"

P2=$(newproj); F2=$(lfile "$P2")
# Built from parts so this file itself holds no absolute home path.
HOME_MAC="/Us""ers/someone"; HOME_LINUX="/ho""me/other"
LONG=$(printf 'x%.0s' $(seq 1 260))
run_hpl "$(payload "$P2" sess-2 researcher $'## Harness problems\n- kind=Weird-Kind; what=unknown kind\n- KIND=ENVIRONMENT; what=upper case key and kind\n- kind=other; what=file at '"$HOME_MAC"$'/proj/a.md and '"$HOME_LINUX"$'/b is gone\n- kind=other; what='"$LONG")"
check "unknown kind -> other" "$(cond [ "$(row_field "$F2" 1 '.kind')" = "other" ])"
check "kind and key are case-insensitive" "$(cond [ "$(row_field "$F2" 2 '.kind')" = "environment" ])"
check "home path prefixes replaced by ~" "$(cond [ "$(row_field "$F2" 3 '.what')" = "file at ~/proj/a.md and ~/b is gone" ])"
check "what cut to 200 characters" "$(cond [ "$(row_field "$F2" 4 '.what | length')" = "200" ])"

P3=$(newproj); F3=$(lfile "$P3")
SEVEN=$'## Harness problems'
for i in 1 2 3 4 5 6 7; do SEVEN+=$'\n'"- kind=other; what=problem $i"; done
run_hpl "$(payload "$P3" sess-3 planner "$SEVEN")"
check "at most five bullets per stop" "$(cond [ "$(line_count "$F3")" = "5" ])"

# ---- section scoping --------------------------------------------------------
echo "--- section scoping ---"
P4=$(newproj); F4=$(lfile "$P4")
run_hpl "$(payload "$P4" sess-4 implementer $'## Result\n**Status**: success\n- kind=other; what=a bullet outside any section')"
check "no section -> no file, silent" "$([ ! -e "$P4/.simple-workflow" ] && [ -z "$LAST_STDERR" ] && echo true || echo false)"

run_hpl "$(payload "$P4" sess-4 implementer $'## Harness problems\n- kind=other; what=first section\n\n## Notes\n- kind=other; what=after the next heading\n\n### harness PROBLEMS:\n- kind=other; what=last section wins')"
check "the last section wins; a heading ends a section; level and case are free" "$([ "$(line_count "$F4")" = "1" ] && [ "$(row_field "$F4" 1 '.what')" = "last section wins" ] && echo true || echo false)"

P5=$(newproj); F5=$(lfile "$P5")
run_hpl "$(payload "$P5" sess-5 implementer $'## Harness problems\n- kind=other; what=unfenced\n```\n- kind=other; what=fenced\n```')"
check "a fenced bullet is skipped when an unfenced one exists" "$([ "$(line_count "$F5")" = "1" ] && [ "$(row_field "$F5" 1 '.what')" = "unfenced" ] && echo true || echo false)"

P6=$(newproj); F6=$(lfile "$P6")
run_hpl "$(payload "$P6" sess-6 implementer $'Done.\n```\n## Harness problems\n- kind=environment; what=whole section fenced\n```')"
check "a fully fenced section is read as a fallback" "$(cond [ "$(row_field "$F6" 1 '.what')" = "whole section fenced" ])"

P7=$(newproj); F7=$(lfile "$P7")
run_hpl "$(payload "$P7" sess-7 implementer $'## Harness problems\r\n- kind=other; what=crlf line\r\n- kind=other; what=none\n- kind=other; what=<one sentence naming what is broken>\n- kind=other; what=\n- not a bullet of the form')"
check "CRLF handled; none / placeholder / empty / malformed bullets skipped" "$([ "$(line_count "$F7")" = "1" ] && [ "$(row_field "$F7" 1 '.what')" = "crlf line" ] && echo true || echo false)"

P8=$(newproj)
run_hpl "$(payload "$P8" sess-8 implementer $'## Harness problems\n- kind=other; what=none')"
check "a section with nothing recordable -> no file" "$(cond [ ! -e "$P8/.simple-workflow" ])"

# ---- report handed back through a tool call ----------------------------------
# Some CLI releases send no last_assistant_message on SubagentStop: the report
# is the `message` argument of the subagent's last tool call, in its transcript.
echo "--- transcript fallback ---"
# tpayload <cwd> <session_id> <agent_type> <transcript-path>: no last_assistant_message.
tpayload() {
  jq -n --arg cwd "$1" --arg sid "$2" --arg at "$3" --arg tp "$4" \
    '{session_id: $sid, cwd: $cwd, hook_event_name: "SubagentStop", stop_hook_active: false,
      agent_id: "agent-t", agent_type: $at, agent_transcript_path: $tp}'
}
PT=$(newproj); FT=$(lfile "$PT"); TR="$PT/agent-t.jsonl"
{
  jq -c -n '{type: "assistant", message: {content: [{type: "text", text: "## Harness problems\n- kind=other; what=an earlier text block"}]}}'
  echo 'not json'
  jq -c -n --arg m "$SEC" '{type: "assistant", message: {content: [{type: "thinking"}, {type: "tool_use", name: "Handback", input: {message: $m}}]}}'
  jq -c -n '{type: "user", message: {content: "ok"}}'
} > "$TR"
run_hpl "$(tpayload "$PT" sess-t implementer "$TR")"
check "no last_assistant_message: the last tool-call message in the agent transcript is read" "$([ "$(line_count "$FT")" = "2" ] && [ "$(row_field "$FT" 1 '.kind')" = "missing-input" ] && echo true || echo false)"
check "the transcript path is not written into a row" "$(cond [ "$(grep -cF "$TR" "$FT" || true)" = "0" ])"
PT2=$(newproj); TR2="$PT2/agent-t.jsonl"
jq -c -n '{type: "assistant", message: {content: [{type: "text", text: "## Harness problems\n- kind=environment; what=final text block"}]}}' > "$TR2"
run_hpl "$(tpayload "$PT2" sess-t2 implementer "$TR2")"
check "no last_assistant_message: a final text block in the transcript is read" "$(cond [ "$(row_field "$(lfile "$PT2")" 1 '.what')" = "final text block" ])"
PT3=$(newproj)
run_hpl "$(tpayload "$PT3" sess-t3 implementer "$PT3/missing.jsonl")"
check "a missing transcript -> nothing written, silent" "$([ ! -e "$PT3/.simple-workflow" ] && [ -z "$LAST_STDERR" ] && echo true || echo false)"
run_hpl "$(tpayload "$PT3" sess-t3 implementer "relative/agent.jsonl")"
check "a relative transcript path is not read" "$([ ! -e "$PT3/.simple-workflow" ] && [ -z "$LAST_STDERR" ] && echo true || echo false)"
PT4=$(newproj); TR4="$PT4/agent-t.jsonl"
jq -c -n '{type: "assistant", message: {content: [{type: "tool_use", name: "Handback", input: {message: "## Harness problems\n- kind=other; what=from the transcript"}}]}}' > "$TR4"
run_hpl "$(payload "$PT4" sess-t4 implementer "$SEC" | jq --arg tp "$TR4" '.agent_transcript_path = $tp')"
check "a present last_assistant_message wins over the transcript" "$(cond [ "$(row_field "$(lfile "$PT4")" 1 '.kind')" = "missing-input" ])"

# ---- agent scoping ----------------------------------------------------------
echo "--- agent scoping ---"
P9=$(newproj); F9=$(lfile "$P9")
for at in general-purpose simple-workflow:no-such-agent __absent__ '../agents/implementer' 'implementer.md' ''; do
  run_hpl "$(payload "$P9" sess-9 "$at" "$SEC")"
  check "agent_type [$at] is ignored" "$([ ! -e "$P9/.simple-workflow" ] && [ -z "$LAST_STDERR" ] && echo true || echo false)"
done
for f in "$REPO_DIR"/agents/*.md; do
  n=$(basename "$f" .md)
  run_hpl "$(payload "$P9" "sess-9-$n" "simple-workflow:$n" "$SEC" "agent-$n")"
done
check "every plugin agent file name is accepted" "$(cond [ "$(jq -r '.agent_type' "$F9" | sort -u | wc -l | tr -d '[:space:]')" = "$(find "$REPO_DIR/agents" -maxdepth 1 -name '*.md' | wc -l | tr -d '[:space:]')" ])"

# ---- duplicates -------------------------------------------------------------
echo "--- duplicates ---"
P10=$(newproj); F10=$(lfile "$P10")
PAY=$(payload "$P10" sess-10 implementer "$SEC")
run_hpl "$PAY"; run_hpl "$PAY"
check "the same stop twice appends once" "$([ "$(line_count "$F10")" = "2" ] && [ "$LAST_STDERR" = "[HARNESS-PROBLEM-LOG] agent=implementer appended=0 duplicate=2" ] && echo true || echo false)"
run_hpl "$(payload "$P10" sess-10 implementer "$SEC" agent-2)"
check "another agent_id with the same text is recorded" "$(cond [ "$(line_count "$F10")" = "4" ])"
printf 'not json\n' >> "$F10"
run_hpl "$(payload "$P10" sess-10 implementer $'## Harness problems\n- kind=other; what=after a corrupt line' agent-3)"
check "a corrupt line does not stop later appends" "$(cond [ "$(line_count "$F10")" = "6" ])"

# ---- log root ---------------------------------------------------------------
echo "--- log root ---"
P11=$(newproj); mkdir -p "$P11/.simple-workflow/backlog" "$P11/sub/dir"
run_hpl "$(payload "$P11/sub/dir" sess-11 implementer "$SEC")"
check "a subdirectory cwd is raised to the backlog anchor" "$([ "$(line_count "$(lfile "$P11")")" = "2" ] && [ ! -e "$P11/sub/dir/.simple-workflow" ] && echo true || echo false)"
# An isolation worktree reaches the state directory through a symlink to the
# main checkout: the rows must land in the main checkout, where they survive
# the removal of the worktree.
P11M=$(newproj); mkdir -p "$P11M/.simple-workflow/backlog"
P11W=$(newproj); ln -s "$P11M/.simple-workflow" "$P11W/.simple-workflow"
run_hpl "$(payload "$P11W" sess-11w implementer "$SEC")"
rm -rf "$P11W"
check "a worktree whose .simple-workflow is a symlink writes into the main checkout" "$(cond [ "$(line_count "$(lfile "$P11M")")" = "2" ])"
P12=$(newproj)
RUN_DIR="$P12"
run_hpl "$(payload "relative/dir" sess-12 implementer "$SEC")"
RUN_DIR="$FIXROOT"
check "a relative cwd falls back to the hook's working directory" "$(cond [ "$(line_count "$(lfile "$P12")")" = "2" ])"

# ---- kill switch ------------------------------------------------------------
echo "--- kill switch ---"
P13=$(newproj)
run_hpl "$(payload "$P13" sess-13 implementer "$SEC")" SW_HARNESS_PROBLEM_LOG_MODE=off
check "off -> nothing written, silent" "$([ ! -e "$P13/.simple-workflow" ] && [ -z "$LAST_STDERR" ] && echo true || echo false)"
run_hpl "$(payload "$P13" sess-13 implementer "$SEC")" SW_HARNESS_PROBLEM_LOG_MODE=metric-only
check "metric-only -> nothing written, one stderr line" "$([ ! -e "$P13/.simple-workflow" ] && [ "$LAST_STDERR" = "[HARNESS-PROBLEM-LOG] metric-only: would append 2 row(s) agent=implementer" ] && echo true || echo false)"
run_hpl "$(payload "$P13" sess-13 implementer "$SEC")" SW_HARNESS_PROBLEM_LOG_MODE=bogus
check "unknown value -> on, with a WARNING" "$([ "$(line_count "$(lfile "$P13")")" = "2" ] && [[ "$LAST_STDERR" == *"WARNING unknown SW_HARNESS_PROBLEM_LOG_MODE=bogus; using on"* ]] && echo true || echo false)"
run_hpl "$(payload "$P13" sess-13 implementer "no section here")" SW_HARNESS_PROBLEM_LOG_MODE=bogus
check "unknown value without a section stays silent" "$(cond [ -z "$LAST_STDERR" ])"

# ---- fail-open --------------------------------------------------------------
echo "--- fail-open ---"
P14=$(newproj)
RBIN="$FIXROOT/rbin"; mkdir -p "$RBIN"
for t in tr cat sed grep date mkdir rm rmdir sleep dirname wc env; do
  src=$(command -v "$t" 2>/dev/null) && ln -sf "$src" "$RBIN/$t"
done
so=$(mktemp); se=$(mktemp)
printf '%s' "$(payload "$P14" sess-14 implementer "$SEC")" | PATH="$RBIN" "$BASH_BIN" "$HOOK" >"$so" 2>"$se"
LAST_EXIT_CODE=$?; LAST_STDOUT=$(cat "$so"); LAST_STDERR=$(cat "$se"); rm -f "$so" "$se"
check "jq absent (PATH-restricted) -> exit 0, no file, silent" "$([ ! -e "$P14/.simple-workflow" ] && [ -z "$LAST_STDERR" ] && echo true || echo false)"

run_hpl ""
check "empty stdin -> exit 0, silent" "$(cond [ -z "$LAST_STDERR" ])"
run_hpl "{not json"
check "unparsable stdin -> exit 0, silent" "$(cond [ -z "$LAST_STDERR" ])"
run_hpl "$(jq -n '{agent_type:"implementer", last_assistant_message: 42}')"
check "non-string message -> exit 0, silent" "$(cond [ -z "$LAST_STDERR" ])"

if [ "$(id -u)" != "0" ]; then
  P15=$(newproj); mkdir -p "$P15/.simple-workflow"; chmod a-w "$P15/.simple-workflow"
  run_hpl "$(payload "$P15" sess-15 implementer "$SEC")"
  check "unwritable directory -> WARN, nothing written" "$([ ! -e "$P15/.simple-workflow/metrics" ] && [[ "$LAST_STDERR" == *"log directory is not writable; 2 problem(s) not recorded"* ]] && echo true || echo false)"
  chmod u+w "$P15/.simple-workflow"
else
  echo -e "  ${YELLOW}SKIP${NC} unwritable directory (running as root)"
fi

P16=$(newproj); F16=$(lfile "$P16"); mkdir -p "$F16.lock"; : > "$F16.lock/held"
run_hpl "$(payload "$P16" sess-16 implementer "$SEC")"
check "a stale lock is taken over and the rows are appended" "$([ "$(line_count "$F16")" = "2" ] && [ ! -e "$F16.lock" ] && echo true || echo false)"

# ---- no path in rows or stderr ----------------------------------------------
echo "--- no path leaks ---"
P17=$(newproj); F17=$(lfile "$P17")
run_hpl "$(payload "$P17" sess-17 implementer "$SEC")"
check "no payload path in the rows" "$(cond [ "$(grep -cF "$P17" "$F17" || true)" = "0" ])"
check "no path and no problem text on stderr" "$(cond [ "$(printf '%s' "$LAST_STDERR" | grep -cE "$P17|plan file|/" || true)" = "0" ])"

# ---- concurrency ------------------------------------------------------------
echo "--- concurrency ---"
P18=$(newproj); F18=$(lfile "$P18")
for i in 1 2 3 4 5 6 7 8; do
  ( printf '%s' "$(payload "$P18" sess-18 implementer $'## Harness problems\n- kind=other; what=writer '"$i" "agent-$i")" \
      | env -u SW_HARNESS_PROBLEM_LOG_MODE bash "$HOOK" >/dev/null 2>&1 ) &
done
wait
LAST_EXIT_CODE=0; LAST_STDOUT=""; LAST_STDERR=""
check "8 concurrent stops -> 8 valid JSON lines" "$([ "$(line_count "$F18")" = "8" ] && [ "$(jq -c . "$F18" 2>/dev/null | wc -l | tr -d '[:space:]')" = "8" ] && echo true || echo false)"
check "the lock directory is gone afterwards" "$(cond [ ! -e "$F18.lock" ])"

echo ""
print_summary
