#!/usr/bin/env bash
# eval-panel-yield.sh — measure what the three-lens multi-verifier adds over a
# single lens, from the per-lens evaluator reports a run already wrote.
#
# /impl Step 15 runs three lens-diverse ac-evaluator verifiers at the
# `thorough` and `exhaustive` verification depths (V1 runtime / public
# boundary, V2 differential or property, V3 oracle or targeted fuzz) and
# each one persists `eval-round-{n}-v{i}.md` in the ticket dir. This tool
# reads those reports, rebuilds the per-AC merge the panel applied, and
# counts the merged FAILs on ACs that V1 rendered PASS: the defects the
# panel caught that one lens passed. Merged FAILs on which V1 was silent, or
# whose V1 report was invalid, are counted separately, never as panel-only. It is the data behind a decision to keep, narrow
# or drop the panel for a Size or tier; re-run it after a model change.
#
# Read-only: it writes nothing and runs no agent. It never runs on its own;
# a maintainer runs it by hand over finished tickets.
#
# Usage:
#   bash tools/eval-panel-yield.sh [--merge refute|majority] [--tsv] <dir>...
#   bash tools/eval-panel-yield.sh --help
#
#   <dir>      a directory to scan recursively, typically
#              .simple-workflow/backlog/ (done/ and active/ ticket dirs)
#   --merge    the merge rule to rebuild: `refute` (default; the panel's
#              default since v8.4.0) or `majority` (constraints.refute_merge: off)
#   --tsv      print one row per AC verdict instead of the summary
#
# Report format read (agents/ac-evaluator.md, Persistence-First Protocol):
#   the first `## Status: <STATUS>` line, and one checklist line per AC:
#   `- [x] AC-N ...` (PASS), `- [ ] AC-N — FAILED: ...` (FAIL); an unchecked
#   line without FAILED is an AC the lens did not render (silence). A report
#   whose status is IN_PROGRESS or missing is invalid and is dropped from the
#   merge exactly as the panel drops a dead verifier; a round with fewer than
#   two valid reports is skipped. A valid report in which no AC line could be
#   read still counts as a valid, silent verifier (as in the panel), and is
#   reported separately because it usually means the report format drifted.
#   An AC that no valid report rendered is left out, as the panel leaves it out.
#
# Limits: V1 stands in for "a single evaluator". A single evaluator outside
# the panel is not restricted to V1's runtime lens, so the panel-only count
# is an upper bound on the panel's yield over a single evaluator, not an
# exact one. Defects no lens found are invisible here. Per-AC CRITICAL is
# not in the persisted report; a lens's FAIL-CRITICAL status is counted per
# round instead.
#
# Exit codes: 0 report printed (also when no reports are found), 2 usage error.

set -u

usage() {
  sed -n '2,/^# Exit codes/p' "$0" | sed 's/^# \{0,1\}//'
}

MERGE="refute"
TSV=0
ROOTS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --help|-h) usage; exit 0 ;;
    --tsv) TSV=1; shift ;;
    --merge)
      if [ $# -lt 2 ]; then echo "eval-panel-yield: --merge needs refute or majority" >&2; exit 2; fi
      MERGE="$2"; shift 2 ;;
    --merge=*) MERGE="${1#--merge=}"; shift ;;
    -*) echo "eval-panel-yield: unknown option: $1" >&2; exit 2 ;;
    *) ROOTS+=("$1"); shift ;;
  esac
done
case "$MERGE" in
  refute|majority) ;;
  *) echo "eval-panel-yield: --merge must be refute or majority, not: $MERGE" >&2; exit 2 ;;
esac
if [ "${#ROOTS[@]}" -eq 0 ]; then
  echo "eval-panel-yield: give at least one directory to scan (see --help)" >&2
  exit 2
fi
for r in "${ROOTS[@]}"; do
  if [ ! -d "$r" ]; then echo "eval-panel-yield: not a directory: $r" >&2; exit 2; fi
done

# One group per (ticket dir, round): the report path without its -v<i>.md suffix.
GROUPS_LIST="$(find "${ROOTS[@]}" -type f -name 'eval-round-*-v[123].md' 2>/dev/null \
  | sed -E 's/-v[123]\.md$//' | LC_ALL=C sort -u)"

ticket_size() {
  # The `| Size | X |` row of the ticket's ticket.md, else "unknown".
  local t="$1/ticket.md" s=""
  if [ -f "$t" ]; then
    s="$(sed -n -E 's/^\|[[:space:]]*Size[[:space:]]*\|[[:space:]]*(XL|S|M|L)[[:space:]]*(\||$).*/\1/p' "$t" | head -n 1)"
  fi
  printf '%s' "${s:-unknown}"
}

# Stage 1: one awk pass per group emits ROUND / AC / BAD records.
records() {
  local g dir round size files i
  while IFS= read -r g; do
    [ -n "$g" ] || continue
    dir="$(dirname "$g")"
    round="$(basename "$g")"; round="${round#eval-round-}"
    size="$(ticket_size "$dir")"
    files=()
    for i in 1 2 3; do
      if [ -f "$g-v$i.md" ]; then files+=("$g-v$i.md"); fi
    done
    awk -v merge="$MERGE" -v dir="$dir" -v round="$round" -v size="$size" '
      function lensof(f,   m) { m = f; sub(/^.*-v/, "", m); sub(/\.md$/, "", m); return m + 0 }
      FNR == 1 { lens = lensof(FILENAME); seen[lens] = 1; fname[lens] = FILENAME; st[lens] = ""; rendered[lens] = 0 }
      st[lens] == "" && /^##[[:space:]]*Status:/ {
        s = $0; sub(/^##[[:space:]]*Status:[[:space:]]*/, "", s); sub(/[[:space:]].*$/, "", s)
        s = toupper(s); gsub(/_/, "-", s); st[lens] = s
      }
      /^[[:space:]]*[-*][[:space:]]+\[[ xX]\][[:space:]]+AC[- ]?[0-9]+/ {
        line = $0
        id = line; sub(/^[[:space:]]*[-*][[:space:]]+\[[ xX]\][[:space:]]+AC[- ]?/, "", id); sub(/[^0-9].*$/, "", id)
        key = "AC-" (id + 0)
        if (!(key in known)) { known[key] = 1; order[++nkeys] = key }
        if (line ~ /\[[xX]\]/) v = "PASS"; else if (line ~ /FAILED/) v = "FAIL"; else v = "-"
        k = lens SUBSEP key
        # FAIL outranks PASS, which outranks silence, when an AC is listed twice.
        if (v == "FAIL" || !(k in ver) || (ver[k] == "-" && v == "PASS")) ver[k] = v
        if (v != "-") rendered[lens]++
      }
      END {
        valid = 0
        for (l = 1; l <= 3; l++) {
          ok[l] = 0
          if (!(l in seen)) { stv[l] = "absent"; continue }
          stv[l] = (st[l] == "" ? "none" : st[l])
          if (st[l] == "PASS" || st[l] == "PASS-WITH-CAVEATS" || st[l] == "FAIL" || st[l] == "FAIL-CRITICAL") {
            ok[l] = 1; valid++
            if (rendered[l] == 0) printf "EMPTY\t%s\n", fname[l]
          } else {
            printf "BAD\t%s\t%s\n", fname[l], stv[l]
          }
        }
        printf "ROUND\t%s\t%s\t%s\t%d\t%s\t%s\t%s\n", dir, round, size, valid, stv[1], stv[2], stv[3]
        if (valid < 2) exit
        for (n = 1; n <= nkeys; n++) {
          key = order[n]; failers = 0; refuters = 0
          for (l = 1; l <= 3; l++) {
            vv[l] = "-"
            if (!ok[l]) { vv[l] = "x"; continue }
            if ((l SUBSEP key) in ver) vv[l] = ver[l SUBSEP key]
            if (vv[l] == "FAIL") failers++
            if (vv[l] == "PASS") refuters++
          }
          # No valid lens rendered this AC: the panel merge never sees it either.
          if (failers == 0 && refuters == 0) continue
          if (failers == 0) merged = "PASS"
          else if (merge == "majority") merged = (failers >= 2 ? "FAIL" : "PASS")
          else merged = ((failers == 1 && refuters == valid - 1) ? "PASS" : "FAIL")
          cls = "pass"
          if (merged == "FAIL") {
            if (vv[1] == "FAIL") cls = "caught-by-v1"
            else if (vv[1] == "x") cls = "v1-invalid"
            else if (vv[1] == "-") cls = "v1-silent"
            else if (vv[2] == "FAIL" && vv[3] == "FAIL") cls = "panel-only-v2+v3"
            else if (vv[2] == "FAIL") cls = "panel-only-v2"
            else cls = "panel-only-v3"
          } else if (failers == 1) {
            for (l = 1; l <= 3; l++) if (vv[l] == "FAIL") cls = "refuted-lone-v" l
          }
          printf "AC\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n", dir, round, size, key, vv[1], vv[2], vv[3], merged, cls
        }
      }
    ' "${files[@]}"
  done <<EOF
$GROUPS_LIST
EOF
}

if [ "$TSV" -eq 1 ]; then
  printf 'ticket_dir\tround\tsize\tac\tv1\tv2\tv3\tmerged\tclass\n'
  records | awk -F '\t' '$1 == "AC" { OFS = "\t"; print $2, $3, $4, $5, $6, $7, $8, $9, $10 }'
  exit 0
fi

records | awk -F '\t' -v merge="$MERGE" '
  $1 == "BAD" { bad++ }
  $1 == "EMPTY" { empty++ }
  $1 == "ROUND" {
    rounds++; dirs[$2] = 1
    if ($5 < 2) { skipped++; next }
    used++; sz[$4] = 1; szr[$4]++
    for (l = 1; l <= 3; l++) if ($(5 + l) == "FAIL-CRITICAL") crit[l]++
  }
  $1 == "AC" {
    acs++; c = $10; s = $4
    if ($9 == "FAIL") { mf++; szf[s]++ }
    if (c == "caught-by-v1") v1++
    else if (c ~ /^panel-only/) { po++; szp[s]++; pod[$2] = 1; split(c, p, "panel-only-"); pk[p[2]]++ }
    else if (c == "v1-silent") v1s++
    else if (c == "v1-invalid") v1x++
    else if (c ~ /^refuted-lone-v/) { split(c, p, "refuted-lone-v"); ref[p[2]]++ }
  }
  END {
    nd = 0; for (d in dirs) nd++
    npd = 0; for (d in pod) npd++
    printf "eval-panel-yield (merge=%s)\n", merge
    if (rounds == 0) { print "no per-lens reports (eval-round-*-v[123].md) found"; exit }
    printf "panel rounds found: %d in %d ticket dirs; used: %d; skipped (fewer than 2 valid reports): %d\n", rounds, nd, used, skipped + 0
    printf "invalid report files (IN_PROGRESS or no status): %d\n", bad + 0
    printf "valid report files with no readable AC line (format drift?): %d\n", empty + 0
    printf "AC verdicts examined: %d\n", acs + 0
    printf "merged FAIL: %d\n", mf + 0
    printf "  caught by V1 (runtime lens): %d\n", v1 + 0
    printf "  panel-only (V1 rendered PASS): %d  [V2 only %d, V3 only %d, V2+V3 %d]\n", po + 0, pk["v2"] + 0, pk["v3"] + 0, pk["v2+v3"] + 0
    printf "  V1 silent on the AC: %d\n", v1s + 0
    printf "  V1 report invalid: %d\n", v1x + 0
    printf "ticket dirs with at least one panel-only FAIL: %d of %d\n", npd, nd
    printf "lone FAILs the merge refuted: V1 %d, V2 %d, V3 %d\n", ref[1] + 0, ref[2] + 0, ref[3] + 0
    printf "rounds with a FAIL-CRITICAL lens status: V1 %d, V2 %d, V3 %d\n", crit[1] + 0, crit[2] + 0, crit[3] + 0
    print "by Size (rounds / merged FAIL / panel-only):"
    n = split("S M L XL unknown", order, " ")
    for (i = 1; i <= n; i++) { s = order[i]; if (s in sz) printf "  %-7s %d / %d / %d\n", s, szr[s], szf[s] + 0, szp[s] + 0 }
    print "note: V1 stands in for a single evaluator, so panel-only is an upper bound on the panel yield (see --help)"
  }
'
