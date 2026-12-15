#!/usr/bin/env bash
# session-cost.sh — read-only token and turn totals per agent type for one
# Claude Code session, taken from the session's transcript files.
#
# Usage:
#   tools/session-cost.sh [--tsv] <session-dir>
#
# <session-dir> is the directory Claude Code keeps beside a session transcript
# (`<projects-dir>/<project>/<session-id>/`). The script reads
#   <session-dir>/subagents/**/*.jsonl      one transcript per subagent, at any
#                                           depth (agents a workflow started sit
#                                           in a subdirectory)
#   <session-dir>/subagents/**/*.meta.json  its agent type
#   <session-dir>.jsonl                    the main thread, when present
# and prints one row per agent type plus a `(main)` row and a total:
#
#   agents         subagent transcripts of that type
#   turns          model responses (distinct message ids)
#   max_turns      the most responses any one transcript of that type made
#   input          uncached input tokens
#   cache_write    cache_creation_input_tokens
#   cache_read     cache_read_input_tokens
#   output         output tokens
#   seconds        first to last response, summed over the transcripts
#
# It exists to compare the cost of a run before and after a change to the
# plugin (which agent types the tokens go to, how close an agent runs to its
# turn limit). `turns` counts API responses, which is close to but not defined
# as the unit of an agent's `maxTurns`, so read max_turns as an approximation.
# It prints token counts only, no prices.
#
# The agent type is whatever the meta file records: agents started by a
# workflow script are recorded under one generic type, not under the agent
# definition they ran, so they appear as a single row.
#
# The transcript layout is an internal format of the Claude Code CLI, not a
# documented interface: a CLI release can change it. The script therefore
# counts only what it recognises (lines with `.type == "assistant"` and a
# `.message.usage` object), skips every line that does not parse, and reports
# how many transcripts it read so an empty result is visible as such. A
# response is logged once per content block with the same usage, so rows are
# de-duplicated by `.message.id`.
#
# Nothing is written anywhere. Requires jq. Exit codes: 0 a table was printed;
# 1 usage error, jq missing, or no transcript found under <session-dir>.

set -uo pipefail

TSV=0
DIR=""
while [ $# -gt 0 ]; do
  case "$1" in
    --tsv) TSV=1 ;;
    -h|--help)
      sed -n '2,46p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    --) shift; [ $# -gt 0 ] && DIR="$1"; break ;;
    -*) echo "session-cost.sh: unknown option: $1" >&2; exit 1 ;;
    *) [ -z "$DIR" ] || { echo "session-cost.sh: one session directory only" >&2; exit 1; }; DIR="$1" ;;
  esac
  shift
done

[ -n "$DIR" ] || { echo "usage: session-cost.sh [--tsv] <session-dir>" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "session-cost.sh: jq is required" >&2; exit 1; }
DIR="${DIR%/}"
[ -d "$DIR" ] || { echo "session-cost.sh: not a directory: $DIR" >&2; exit 1; }

# Prints `turns<TAB>input<TAB>cache_write<TAB>cache_read<TAB>output<TAB>seconds`
# for one transcript file.
_sc_file_totals() {
  jq -R -r -s '
    def num: if type == "number" then . else 0 end;
    def epoch: (try (sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) catch null);
    [split("\n")[] | (fromjson? // empty)
     | select(type == "object" and .type == "assistant")
     | select((.message | type) == "object" and (.message.usage | type) == "object")
     | {id: (.message.id // ""), u: .message.usage, t: ((.timestamp // "") | if type == "string" then epoch else null end)}]
    | (map(.t) | map(select(. != null))) as $ts
    | (group_by(.id) | map(.[-1])) as $msgs
    | [($msgs | length),
       ($msgs | map(.u.input_tokens | num) | add // 0),
       ($msgs | map(.u.cache_creation_input_tokens | num) | add // 0),
       ($msgs | map(.u.cache_read_input_tokens | num) | add // 0),
       ($msgs | map(.u.output_tokens | num) | add // 0),
       (if ($ts | length) > 0 then (($ts | max) - ($ts | min)) else 0 end)]
    | @tsv' "$1" 2>/dev/null
}

ROWS=""
FILES=0
while IFS= read -r f; do
  [ -n "$f" ] || continue
  meta="${f%.jsonl}.meta.json"
  type=""
  if [ -f "$meta" ]; then
    type=$(jq -r '.agentType | if type == "string" then . else empty end' "$meta" 2>/dev/null || true)
  fi
  [ -n "$type" ] || type="(unknown)"
  type=$(printf '%s' "$type" | tr -d '\t\n')
  totals=$(_sc_file_totals "$f")
  # A file with no model response is not an agent transcript (a workflow
  # keeps other .jsonl files beside its agents).
  case "$totals" in ''|0$'\t'*) continue ;; esac
  ROWS="${ROWS}${type}"$'\t'"${totals}"$'\n'
  FILES=$((FILES + 1))
done < <(if [ -d "$DIR/subagents" ]; then find "$DIR/subagents" -type f -name '*.jsonl' 2>/dev/null | LC_ALL=C sort; fi)
if [ -f "$DIR.jsonl" ]; then
  totals=$(_sc_file_totals "$DIR.jsonl")
  if [ -n "$totals" ]; then
    ROWS="${ROWS}(main)"$'\t'"${totals}"$'\n'
    FILES=$((FILES + 1))
  fi
fi

if [ "$FILES" -eq 0 ]; then
  echo "session-cost.sh: no transcript found under the given directory (expected subagents/*.jsonl or a sibling <session-dir>.jsonl)" >&2
  exit 1
fi

TABLE=$(printf '%s' "$ROWS" | awk -F'\t' '
  {
    n[$1]++; turns[$1]+=$2; if ($2 > mx[$1]) mx[$1]=$2
    inp[$1]+=$3; cw[$1]+=$4; cr[$1]+=$5; out[$1]+=$6; sec[$1]+=$7
  }
  END {
    for (k in n) {
      printf "%s\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\n", k, n[k], turns[k], mx[k], inp[k], cw[k], cr[k], out[k], sec[k]
      tn+=n[k]; tt+=turns[k]; ti+=inp[k]; tw+=cw[k]; tr+=cr[k]; to+=out[k]; ts+=sec[k]
    }
    printf "~total\t%d\t%d\t\t%d\t%d\t%d\t%d\t%d\n", tn, tt, ti, tw, tr, to, ts
  }' | LC_ALL=C sort -t "$(printf '\t')" -k1,1 | sed 's/^~total/total/')

HEADER=$'agent_type\tagents\tturns\tmax_turns\tinput\tcache_write\tcache_read\toutput\tseconds'
if [ "$TSV" = "1" ]; then
  printf '%s\n%s\n' "$HEADER" "$TABLE"
else
  printf '%s\n%s\n' "$HEADER" "$TABLE" | awk -F'\t' '
    { for (i = 1; i <= NF; i++) { c[NR, i] = $i; if (length($i) > w[i]) w[i] = length($i) } nf = NF; nr = NR }
    END {
      for (r = 1; r <= nr; r++) {
        line = sprintf("%-" w[1] "s", c[r, 1])
        for (i = 2; i <= nf; i++) line = line sprintf("  %" w[i] "s", c[r, i])
        print line
      }
    }'
  printf '\n%s transcript(s) read. Token counts only; the transcript layout is an internal CLI format.\n' "$FILES"
fi
exit 0
