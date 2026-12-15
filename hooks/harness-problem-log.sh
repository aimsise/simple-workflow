#!/usr/bin/env bash
# harness-problem-log.sh — SubagentStop hook: record what a plugin subagent
# reports as broken in its task or environment.
#
# An unattended run (/autopilot, a chained /brief) has nobody watching when an
# input file is missing, a tool fails without saying why, or two instructions
# contradict each other. Each plugin agent is told (its own `## Harness
# problems` body section) to end its final message with
#
#   ## Harness problems
#   - kind=<kind>; what=<one sentence>
#
# when it met such a problem. This hook reads that section from the payload's
# `last_assistant_message` (or, when the CLI sends none, from the last report
# in the subagent's own transcript, `agent_transcript_path`) and appends one
# JSON line per bullet to
#
#   <root>/.simple-workflow/metrics/harness-problems.jsonl
#
# where <root> is the nearest ancestor of the payload `cwd` that holds
# `.simple-workflow/backlog/` (the `_psf_repo_root` anchor), else the `cwd`.
# `/tune` reads the file. Row schema: docs/state-schema.md
# `## Harness problem log`.
#
# The hook writes the file, never the agent: several agents have no Bash, and
# a hook-owned append keeps one schema. It is a prose contract parsed by a
# hook, so it is built to be harmless when the contract is not met: a missing
# or malformed section records nothing, and nothing else reads the section.
#
# Hook contract (SubagentStop): prints nothing to stdout, never emits a
# `decision`, exits 0 on every path (exit 2 would keep the subagent from
# stopping). Design as if every sibling SubagentStop hook starts at the same
# time: this hook reads only its own payload and its own log file.
#
# Scope: a stop whose `agent_type` (with the `simple-workflow:` prefix
# stripped) names a file `agents/<name>.md` of this plugin. Any other agent,
# and the main thread (Stop is not registered), is ignored.
#
# Parsing. Lines outside ``` fences are tried first; only when they hold no
# recorded bullet are fenced lines read too (an agent that wrapped the whole
# section in a fence). The section starts at the
# LAST heading line whose text is `Harness problems` (any level, any case) and
# ends at the next heading. Inside it a bullet `- kind=<k>; what=<text>` is one
# problem; `kind` outside the known set is recorded as `other`; a bullet with
# an empty `what`, or with `what` equal to none / n/a, is skipped. At most 5
# bullets are recorded per stop.
#
# Recorded: ts, event, session_id, agent_id, agent_type, kind, what,
# plugin_version. `what` is cut to 200 characters, control characters are
# dropped, and an absolute home directory prefix (the macOS and the Linux
# form) is replaced by `~`. NOT recorded: cwd, transcript paths (the subagent's
# transcript may be read, its path is never written), the rest of the message. The hook's stderr lines carry no path and no `what` text.
#
# Duplicates: a subagent can stop twice with the same final message (a sibling
# hook blocked the first stop). A row whose session_id, agent_id, kind and
# what all equal an existing row is not appended again.
#
# Lock: check + append is serialised by `<file>.lock/held`, created with the
# noclobber redirect (an O_EXCL open), the same scheme as
# hooks/create-ticket-metrics.sh. When the lock cannot be taken the rows are
# still appended (small O_APPEND writes); only the duplicate check may miss.
#
# jq is required to parse the payload and to serialise a row; without it the
# hook exits 0 silently (no pure-shell JSON fallback).
#
# Kill switch SW_HARNESS_PROBLEM_LOG_MODE:
#   on (DEFAULT)  -> append the rows.
#   metric-only   -> log `would append <n> row(s)` to stderr, write nothing.
#   off           -> silent exit 0.
#   unknown       -> `on`, with a one-line WARNING printed only when a section
#                    was found. The hook can never block or alter a run, so the
#                    fail-safe direction is to keep recording.

set -uo pipefail

INPUT=$(tr -d '\000' 2>/dev/null || true)

MODE_RAW="${SW_HARNESS_PROBLEM_LOG_MODE:-on}"
MODE_WARN=""
case "$MODE_RAW" in
  on|metric-only|off) MODE="$MODE_RAW" ;;
  *)
    MODE="on"
    MODE_WARN="$MODE_RAW"
    ;;
esac
[ "$MODE" = "off" ] && exit 0

command -v jq >/dev/null 2>&1 || exit 0

_hpl_warn() {
  printf '[HARNESS-PROBLEM-LOG] WARN: %s\n' "$*" >&2
}

_hpl_jq_str() {
  printf '%s' "$INPUT" | jq -r "($1) | if type == \"string\" then . else empty end" 2>/dev/null | tr -d '\000' || true
}

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)"

# --- agent_type guard ---------------------------------------------------------
AGENT_TYPE=$(_hpl_jq_str '.agent_type')
AGENT_TYPE="${AGENT_TYPE#simple-workflow:}"
case "$AGENT_TYPE" in
  ''|*[!a-z0-9-]*) exit 0 ;;
esac
[ -n "$SCRIPT_DIR" ] && [ -f "$SCRIPT_DIR/../agents/$AGENT_TYPE.md" ] || exit 0

# --- section ------------------------------------------------------------------
LAST_MSG=$(printf '%s' "$INPUT" | jq -r '.last_assistant_message | if type == "string" then . else "" end' 2>/dev/null | tr -d '\000' || true)

# A CLI whose subagents hand their report back through a tool call sends no
# `last_assistant_message` on SubagentStop (observed on CLI 2.1.347). The
# report is then the `message` argument of the last tool call in the
# subagent's own transcript, so read it from the tail of that file. The
# transcript layout is an internal CLI format: take the last assistant block
# that is either text or a tool call with a string `message` argument, and
# treat anything unreadable as "no report".
if [ -z "$LAST_MSG" ]; then
  AGENT_TRANSCRIPT=$(_hpl_jq_str '.agent_transcript_path')
  case "$AGENT_TRANSCRIPT" in
    /*)
      if [ -f "$AGENT_TRANSCRIPT" ] && [ -r "$AGENT_TRANSCRIPT" ]; then
        LAST_MSG=$(tail -n 200 "$AGENT_TRANSCRIPT" 2>/dev/null | jq -R -r -s '
          [split("\n")[] | (fromjson? // empty)
           | select(type == "object" and .type == "assistant")
           | (.message.content | if type == "array" then .[] else empty end)
           | select(type == "object")
           | if .type == "text" and (.text | type) == "string" then .text
             elif .type == "tool_use" and (.input | type) == "object" and (.input.message | type) == "string" then .input.message
             else empty end]
          | last // ""' 2>/dev/null | tr -d '\000' || true)
      fi
      ;;
  esac
fi
[ -n "$LAST_MSG" ] || exit 0

# Prints one `kind<TAB>what` line per recorded bullet of the last section.
_hpl_scan() {
  local include_fenced="$1" msg="$2" line fenced=0 in_sec=0 out="" kind what n=0
  local fence_re='^[[:space:]]{0,3}```'
  local head_re='^[[:space:]]{0,3}#{1,6}[[:space:]]+Harness[[:space:]]+problems[[:space:]]*:?[[:space:]]*$'
  local any_head_re='^[[:space:]]{0,3}#{1,6}[[:space:]]'
  local bullet_re='^[[:space:]]*[-*][[:space:]]+`?kind`?[[:space:]]*=[[:space:]]*`?([A-Za-z-]+)`?[[:space:]]*;[[:space:]]*`?what`?[[:space:]]*=[[:space:]]*(.*)$'
  local tab=$'\t'
  shopt -s nocasematch
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"
    if [[ "$line" =~ $fence_re ]]; then
      fenced=$((1 - fenced))
      continue
    fi
    [ "$fenced" = "1" ] && [ "$include_fenced" = "0" ] && continue
    if [[ "$line" =~ $head_re ]]; then
      # A later section replaces an earlier one.
      in_sec=1; out=""; n=0
      continue
    fi
    if [[ "$line" =~ $any_head_re ]]; then
      in_sec=0
      continue
    fi
    [ "$in_sec" = "1" ] || continue
    [ "$n" -lt 5 ] || continue
    if [[ "$line" =~ $bullet_re ]]; then
      kind=$(printf '%s' "${BASH_REMATCH[1]}" | tr '[:upper:]' '[:lower:]')
      what="${BASH_REMATCH[2]}"
      case "$kind" in
        missing-input|tool-failure|contradictory-instruction|permission-denied|environment|other) ;;
        *) kind="other" ;;
      esac
      # One line, no control characters, home path prefixes collapsed.
      what=$(printf '%s' "$what" | tr -d '\000-\010\013-\037\177' | tr '\t' ' ' \
        | sed -E 's#/(Users|home)/[^/[:space:]"'"'"'`)]+#~#g; s/^[[:space:]]+//; s/[[:space:]]+$//' 2>/dev/null || true)
      what="${what:0:200}"
      case "$what" in
        ''|none|n/a|-|'<'*'>') continue ;;
      esac
      out="${out}${kind}${tab}${what}"$'\n'
      n=$((n + 1))
    fi
  done <<< "$msg"
  printf '%s' "$out"
  return 0
}

PROBLEMS=$(_hpl_scan 0 "$LAST_MSG" 2>/dev/null || true)
[ -n "$PROBLEMS" ] || PROBLEMS=$(_hpl_scan 1 "$LAST_MSG" 2>/dev/null || true)
[ -n "$PROBLEMS" ] || exit 0

if [ -n "$MODE_WARN" ]; then
  printf '[HARNESS-PROBLEM-LOG] WARNING unknown SW_HARNESS_PROBLEM_LOG_MODE=%s; using on\n' "$MODE_WARN" >&2
fi

# --- remaining row fields -----------------------------------------------------
SESSION_ID=$(_hpl_jq_str '.session_id')
AGENT_ID=$(_hpl_jq_str '.agent_id')

PLUGIN_VERSION=""
if [ -f "$SCRIPT_DIR/../.claude-plugin/plugin.json" ]; then
  PLUGIN_VERSION=$(jq -r '.version | if type == "string" then . else empty end' "$SCRIPT_DIR/../.claude-plugin/plugin.json" 2>/dev/null || true)
fi
case "$PLUGIN_VERSION" in
  *[!0-9A-Za-z.+-]*) PLUGIN_VERSION="" ;;
esac

TS=$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || true)

COUNT=$(printf '%s' "$PROBLEMS" | grep -c . 2>/dev/null || true)
case "$COUNT" in ''|*[!0-9]*) COUNT=0 ;; esac

if [ "$MODE" = "metric-only" ]; then
  printf '[HARNESS-PROBLEM-LOG] metric-only: would append %s row(s) agent=%s\n' "$COUNT" "$AGENT_TYPE" >&2
  exit 0
fi

# --- target file (the path is used, never written into a row) ------------------
CWD=$(_hpl_jq_str '.cwd')
case "$CWD" in
  /*) [ -d "$CWD" ] || CWD="$PWD" ;;
  *) CWD="$PWD" ;;
esac
ROOT="$CWD"
if [ -f "$SCRIPT_DIR/lib/parse-state-file.sh" ]; then
  # shellcheck source=lib/parse-state-file.sh
  . "$SCRIPT_DIR/lib/parse-state-file.sh" 2>/dev/null || true
fi
if declare -F _psf_repo_root >/dev/null 2>&1; then
  ROOT=$(_psf_repo_root "$CWD" 2>/dev/null || true)
  if [ -z "$ROOT" ] || [ ! -d "$ROOT" ]; then ROOT="$CWD"; fi
fi
LOG_DIR="$ROOT/.simple-workflow/metrics"
LOG_FILE="$LOG_DIR/harness-problems.jsonl"

if ! mkdir -p "$LOG_DIR" 2>/dev/null || [ ! -d "$LOG_DIR" ] || [ ! -w "$LOG_DIR" ]; then
  _hpl_warn "log directory is not writable; $COUNT problem(s) not recorded"
  exit 0
fi

LOCK_DIR="$LOG_FILE.lock"
LOCK_HELD=0
_hpl_lock_remove() {
  rm -f "$LOCK_DIR/held" 2>/dev/null || true
  rmdir "$LOCK_DIR" 2>/dev/null || true
  return 0
}
_hpl_release() {
  if [ "$LOCK_HELD" = "1" ]; then
    _hpl_lock_remove
    LOCK_HELD=0
  fi
}
trap _hpl_release EXIT

_hpl_lock_try() {
  mkdir "$LOCK_DIR" 2>/dev/null || true
  ( set -C; : > "$LOCK_DIR/held" ) 2>/dev/null
}

_hpl_lock_acquire() {
  local i=0
  while ! _hpl_lock_try; do
    i=$((i + 1))
    if [ "$i" -ge 100 ]; then
      _hpl_lock_remove
      _hpl_lock_try && return 0
      return 1
    fi
    sleep 0.02
  done
  return 0
}

if _hpl_lock_acquire; then
  LOCK_HELD=1
else
  _hpl_warn "lock not acquired after the bounded wait; appending unlocked (a duplicate may be recorded)"
fi

# 0 when an identical row (session, agent, kind, what) is already in the file.
_hpl_is_duplicate() {
  [ -f "$LOG_FILE" ] || return 1
  jq -R -e -s --arg sid "$SESSION_ID" --arg aid "$AGENT_ID" --arg k "$1" --arg w "$2" \
    'def nz: if . == "" then null else . end;
     [split("\n")[] | (fromjson? // empty) | select(type == "object")
      | select(.session_id == ($sid | nz) and .agent_id == ($aid | nz) and .kind == $k and .what == $w)]
     | length > 0' "$LOG_FILE" >/dev/null 2>&1
}

APPENDED=0
SKIPPED=0
FAILED=0
while IFS=$'\t' read -r KIND WHAT; do
  [ -n "$KIND" ] && [ -n "$WHAT" ] || continue
  if _hpl_is_duplicate "$KIND" "$WHAT"; then
    SKIPPED=$((SKIPPED + 1))
    continue
  fi
  ROW=$(jq -c -n \
    --arg ts "$TS" --arg sid "$SESSION_ID" --arg aid "$AGENT_ID" --arg at "$AGENT_TYPE" \
    --arg k "$KIND" --arg w "$WHAT" --arg pv "$PLUGIN_VERSION" \
    'def nz: if . == "" then null else . end;
     {ts: ($ts | nz), event: "harness_problem", session_id: ($sid | nz),
      agent_id: ($aid | nz), agent_type: $at, kind: $k, what: $w,
      plugin_version: ($pv | nz)}' 2>/dev/null || true)
  if [ -z "$ROW" ]; then
    FAILED=$((FAILED + 1))
    continue
  fi
  # The group's 2>/dev/null also covers a failed `>>`, which would otherwise
  # print the log path on the hook's stderr.
  if { printf '%s\n' "$ROW" >> "$LOG_FILE"; } 2>/dev/null; then
    APPENDED=$((APPENDED + 1))
  else
    FAILED=$((FAILED + 1))
  fi
done <<< "$PROBLEMS"

if [ "$FAILED" -gt 0 ]; then
  _hpl_warn "$FAILED problem(s) not recorded (serialise or append failed)"
fi
printf '[HARNESS-PROBLEM-LOG] agent=%s appended=%s duplicate=%s\n' "$AGENT_TYPE" "$APPENDED" "$SKIPPED" >&2

exit 0
