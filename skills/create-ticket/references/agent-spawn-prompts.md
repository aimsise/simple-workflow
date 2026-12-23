# `/create-ticket` Agent Spawn Prompts

Verbose Phase 1 / 2 / 3 / 4 spawn-prompt construction details, the retry-with-feedback loop, the autopilot-policy gate lookup, and the retry-planner filesystem-search ban. `skills/create-ticket/SKILL.md` retains the headings, binding rules, AC marker pair, and pinned literals; this reference file expands each phase so SKILL.md can stay within the BP token budget.

## Phase 1: Investigation (researcher agent)

The orchestrator MUST invoke the `simple-workflow:researcher` via the Agent tool. NEVER bypass via direct `Grep`/`Read`/`Glob` — independent findings are required for Phase 3. Fail the task immediately if the researcher cannot be invoked.

**Return value cap**: per the Context Conservation Protocol in `agents/researcher.md`, the researcher's return value MUST stay under 500 tokens (status, executive summary, output path). The full investigation content lives at the canonical artifact path; the orchestrator reads it when it builds the decomposer spawn (Step B-5 / D-4, `## Investigation Summary`) and when a planner spawn needs it.

Researcher scope:

1. Source code related to the ticket description.
2. Affected files and line ranges.
3. Existing test coverage.
4. Related documentation.
5. Dependencies (relationships with other tickets).

In **findings mode**, Phase 1 is already satisfied by the findings document itself — the decomposer consumes the prior investigation directly. The researcher is only invoked again if the decomposer's Rationale flags missing context.

In **brief mode**, Phase 1 is reused (researcher invocation skipped) when a `{ticket-dir}/investigation.md` already exists in the same ticket directory the brief is bound to **AND** that file satisfies the freshness criterion defined below. The reuse is strictly scoped to `{ticket-dir}/investigation.md` inside the resolved ticket directory; an `investigation.md` from any other directory MUST NOT be reused (no remote-directory borrowing).

**Freshness criterion** (mechanically checkable; presence alone is NOT sufficient). An existing `{ticket-dir}/investigation.md` is considered fresh and reusable iff at least ONE of the following signals holds, and the chosen signal is recorded in the Phase 1 trace:

1. **`phase-state.yaml` provenance (preferred)** — `{ticket-dir}/phase-state.yaml` exists and `phases.scout.artifacts.investigation` resolves to the same `{ticket-dir}/investigation.md` path with `phases.scout.status` ∈ {`in-progress`, `completed`} and a `started_at` (or `completed_at`) timestamp not earlier than the file's `mtime`. This is the canonical signal because `/scout` (and `/investigate` via `/scout`) is the only legitimate writer of that artifact slot per `references/phase-state-schema.md` §2.
2. **mtime freshness threshold** — when `phase-state.yaml` has no `phases.scout.artifacts.investigation` entry, the file's `mtime` MUST be within the last 24 hours (≤ 86400 s before the current `/create-ticket` invocation start time). Files older than this threshold are treated as stale.
3. **Content-hash signature** — when the brief's YAML frontmatter records an `investigation_sha256:` field, the SHA-256 of `{ticket-dir}/investigation.md` MUST match that value byte-for-byte. A mismatch is treated as stale.

When `{ticket-dir}/investigation.md` is absent, OR is present but fails ALL of the freshness signals above (e.g., a leftover file from an aborted earlier run with no matching `phase-state.yaml` provenance, an mtime older than 24 h, and no matching `investigation_sha256:`), the reuse path MUST NOT fire: brief mode falls through to the default behavior and the researcher is invoked exactly as in the no-file case. Phase 1 is mandatory whenever the reuse condition is not met — there is no third path that drafts a ticket without either a researcher invocation or a freshness-validated reused file.

When the reuse path fires, Phase 1 still emits the same downstream contract as a researcher invocation: an executive summary plus the output file path. The schema of this Phase 1 output is identical to the researcher-invoked schema. **Bare-description mode does NOT participate in this reuse path** — bare mode always runs the researcher.

For fresh bare and brief runs (no reuse), the orchestrator passes a transient output path under `.simple-workflow/.tmp/create-ticket-{parent-slug}/investigation.md` to the researcher. The transient location keeps Common Write Path atomicity intact (the canonical product_backlog ticket directories are created only at Step W-4 after every evaluation passes); the orchestrator reads the transient file when constructing the `scope_context` decomposer prompt in Step B-5 / D-4.

## Phase 2: Socratic Refinement

**Brief mode with `interview_complete: true`**: SKIP Phase 2 entirely — the brief already contains structured-interview context. Proceed to Phase 3 immediately. When `brief=<path>` is provided and the brief's YAML frontmatter contains the literal line `interview_complete: true`, the skill MUST NOT invoke `AskUserQuestion` and MUST NOT block on stdin; a ticket file is expected to appear under `.simple-workflow/backlog/` within 10 seconds even with closed stdin.

**Brief mode with `interview_complete: false` or absent**: run the capped Socratic interview below. Absence of the `interview_complete` key is treated as `false` (safe default — run the interview when capability is available).

**Findings mode**: SKIP Phase 2 if the upstream brief (if any) had `interview_complete: true`. Otherwise run the capped interview.

**Bare description mode**: always run the capped interview (unless non-interactive fallback fires).

**`interview=off` (every mode)**: wherever the rules above run the capped interview, use `#### Assumed answers` below instead and ask nothing. Where they skip Phase 2 (`interview_complete: true`), the token changes nothing.

#### args-aware shrinkage (suppress re-asking what the input already answers)

**Scope**: this rule applies to **bare mode** (input is `$ARGUMENTS`) AND **brief mode with `interview_complete: false`** (input is the brief body, principally the `## Vision` / `## Business Context` / `## Technical Requirements` / `## Scope` sections of `brief.md`). The brief-mode `interview_complete: true` path skips Phase 2 entirely, so args-aware shrinkage does NOT run there. Findings mode follows the upstream brief's `interview_complete` value; when Phase 2 runs there, the input is the findings document body.

Before issuing any `AskUserQuestion` call in Phase 2, perform a one-shot scan of the active input (`$ARGUMENTS` in bare mode; brief body in brief mode with `interview_complete: false`) against the seven interview categories listed in `skills/brief/references/interview-templates.md`. For each candidate question, classify it as either:

- `args-resolved` — the answer is already stated or unambiguously implied by the input. Examples: input contains "Next.js App Router" → "Which framework?" is `args-resolved`. Input contains "/api/login endpoint" → "What endpoint name?" is `args-resolved`. Input contains "rollback via feature flag" → rollback-criticality questions are `args-resolved`.
- `needs-question` — the answer is not stated in the input AND not derivable from the researcher's findings.

Construction rule for every `AskUserQuestion` call in Phase 2:

1. A single call carries ONE item by default and MUST NOT carry more than 3. A round carries **one question** unless every question in it is independent of the others: no answer to one of them could remove, reword or re-prioritise another in the same call. Up to **3 independent questions** may share a round; a question whose answer could change the next question is always asked alone. Never add an item only to fill a round.
2. Items MUST be drawn only from the `needs-question` set. `args-resolved` candidates MUST NOT appear in any `AskUserQuestion` payload, including paraphrased or "to confirm" variants.
3. Ask the `needs-question` item of the highest-priority category first; move to the next category only when the current one has no `needs-question` item left.
4. If zero `needs-question` items remain across all seven categories, end Phase 2 (convergence). This is an additional convergence trigger on top of the existing ones (user says "sufficient", scope is clear, 30 rounds reached).
5. The shrinkage decision MUST be applied on every round, not only on round 1 — newly arrived user answers can convert `needs-question` items to `args-resolved` mid-interview.

Output a single line at the top of the round-1 console trace listing the `args-resolved` categories so the user can audit the suppression decision: `[args-aware shrinkage] args-resolved categories: <list>; needs-question categories: <list>`. The line is informational; do NOT block on it. The shrinkage decision MUST NOT widen the round / question caps stated above (it can only shorten the interview, never lengthen it).

Confidence rule: when classification is ambiguous (the input partially answers a question), default to `needs-question`. This bias keeps Phase 2's quality-first design intact: when in doubt, ask. This rule mirrors `skills/brief/SKILL.md` Phase 2 `#### args-aware shrinkage` so the `/brief` → `/create-ticket` chain never re-asks `$ARGUMENTS`-resolved questions on either side.


**Interview caps** (load-bearing for contract):
- **One question per round** by default (a single `AskUserQuestion` call carries one item; up to 3 items only when they are independent, see the construction rule above).
- At most **30 rounds** total across the interview.
- Therefore at most **30 questions total** before a ticket file appears under `.simple-workflow/backlog/`.

These caps apply uniformly. Implementations MUST NOT exceed 3 items per `AskUserQuestion` call, MUST NOT issue more than 30 rounds and MUST NOT ask more than 30 questions.

Refine scope through targeted questions:

1. Analyze the researcher's findings (or the findings / brief document in the respective modes).
2. Identify unclear points across scope boundaries, priority, edge cases, constraints.
3. Use `AskUserQuestion` for one targeted question per round, or up to 3 independent ones (single call; at most 30 rounds and at most 30 questions total). **Non-interactive fallback**: If `AskUserQuestion` is unavailable / denied / errors (typical in `claude -p` / CI where stdin is not a TTY), stop asking and continue under `#### Assumed answers` below; the answers already received in earlier rounds stay as they are. Do NOT hang.
4. Save the answers for the Phase 3 planner prompt.
5. **Convergence**: stop the interview once the user indicates sufficiency, scope is clear, or 30 rounds or 30 questions have been reached.

If investigation yields sufficient clarity (e.g., simple S-size with obvious scope), skip questioning and proceed to Phase 3.

#### Assumed answers

Assumed answers replace the questions of Phase 2 with the orchestrator's own answers. They apply when the run carries `interview=off`, and when the non-interactive fallback above fires. They never apply where Phase 2 is skipped by `interview_complete: true`: that input already answers the interview, so nothing is assumed.

1. Classify the candidate questions exactly as the args-aware shrinkage rule above does. An `args-resolved` item needs no answer.
2. For every `needs-question` item (the 30-question cap does not apply, since nothing is asked), choose the most likely answer: the one the input and the researcher's findings support best, consistent with the conventions the investigation found. When two answers are about equally likely, choose the one with the narrower scope (fewer behaviours or files changed), so that no ticket commits to work the user did not ask for.
3. Ask nothing during Phase 2, in any form: no `AskUserQuestion` call and no plain-text question that ends the turn. Only the questions of Phase 2 are removed; the Phase 4 question about tickets still failing after their last round, and every `ERROR:` stop, behave exactly as without assumed answers.
4. Write each choice as one line: `<what was assumed> (alternatives: <the other plausible answers>; reason: <why this one>)`. Keep it one flat line, with no nested list and no line break.
5. Pass the lines to the decomposer as its `## Socratic Answers` section, each bullet prefixed `Assumed: ` (`references/spec-decomposer-input.md`), since the partition is fixed before Phase 3. Pass them to every planner spawn as well, initial and retry; the planner copies the lines that bear on its ticket, verbatim and without the `Assumed: ` prefix, to the end of the ticket's `### Implementation Notes` as the line `Assumptions:` followed by one `- <line>` bullet per assumption. An assumption that bears on every ticket, or on no ticket in particular, goes to every ticket, so that each assumption appears in at least one ticket; a ticket that no assumption bears on gets no `Assumptions:` list.
6. Note it in the final summary with two lines: first `Phase 2 skipped (interview=off)` when the run carried `interview=off`, else `Phase 2 ended early (non-interactive mode)` when the fallback fired after some rounds were answered (those answers are passed as usual and only the remaining items are assumed), else `Phase 2 skipped (non-interactive mode)`; then `Assumptions: <n>`, where `<n>` is the number of lines written in step 4 (`0` when every candidate was `args-resolved`).

## Phase 3: Ticket Draft (planner agent)

The orchestrator MUST invoke the `simple-workflow:planner` via the Agent tool. NEVER draft inline — the planner's structured output (Background / Scope / Acceptance Criteria / Implementation Notes + category/size/workflow) is the canonical draft for Phase 4. Fail the task immediately if the planner cannot be invoked.

**Return value cap**: per the Context Conservation Protocol in `agents/planner.md`, the planner's return value MUST stay under 500 tokens (status, output path, 1-2 line summary). The full draft is persisted to the artifact; the orchestrator and the Phase 4 evaluator read it from disk.

Planner scope:

1. Ticket structure (Background, Scope, Acceptance Criteria, Implementation Notes).
2. Category (Security / CodeQuality / Doc / DevOps / Community), size (S/M/L/XL) and priority on an illustrative property scale: `P1` = blocks other work, or is a user-facing defect in shipped behaviour; `P2` = planned work that another ticket depends on; `P3` = everything else. A priority the Phase 2 answers or the brief state explicitly wins over the derived one. The `Priority` cell always carries exactly one of `P1`, `P2`, `P3`.
3. Workflow recommendations based on category × size, using workflow patterns in `references/workflow-patterns.md`.

Additional context for the planner:
- Phase 2 answers (scope, priority, edge cases, constraints), and the assumed answers with the instruction to list those that bear on the ticket under `Assumptions:` (Phase 2 `#### Assumed answers`, step 5).
- If brief was provided: full brief content, plus the Phase 2 answers or assumed answers when Phase 2 ran (it does not with `interview_complete: true`).
- If findings mode: decomposer-returned skeleton (title, scope_summary, size, depends_on) plus the findings file content, so the planner can lift affected files and observable outcomes verbatim.
- **Available capabilities** (verbatim copy of the orchestrator's Pre-computed Context probes): the `Available user skills:` line AND the `Available MCP servers:` line MUST be inlined into the spawn prompt as-is. **MCP inheritance under v8.0.0.** The productive subagents (`implementer`, `planner`, `researcher`, `test-writer`) omit their `tools:` field and therefore inherit the parent session's full tool inventory — including every MCP server configured in `.mcp.json` (project scope) and `~/.claude.json` (user scope), regardless of server name. The orchestrator MUST still serialise the `Available user skills:` and `Available MCP servers:` probes verbatim into the spawn prompt and bind each runtime / visual AC to a concrete capability in the planner's `### Capabilities` table — relevance remains upstream-authoritative. The subagent treats unbound `mcp__*` tools as off-limits even though they appear in its tool inventory (per the agent body's `## Bound Capabilities (Handoff from Orchestrator)` section). The verdict / read-only agents (`ac-evaluator`, `code-reviewer`, `decomposer`, `security-scanner`, `ticket-evaluator`, `tune-analyzer`) retain explicit `tools:` allowlists and do NOT inherit MCP. Empty probe outputs (`(none)`) are passed through unchanged — the planner needs to know whether the gap is "no capability found" vs "not yet probed".
- The literal instruction: "Each AC will be evaluated by an independent evaluator against the canonical AC Quality Criteria at `skills/create-ticket/references/ac-quality-criteria.md` (absolute path: `{rubric_path}`). The planner MUST `Read` that file and follow it as the sole source of truth for Gates 1-10 (including Gate 6.5), including the Gate 4 observation-point carve-out, the Gate 5 size-mismatch rationale rule, the Gate 7 oracle-independence requirement for computational ACs, the Gate 8 independent-evidence requirement for behavioral ACs, the Gate 9 failure-class-coverage requirement for Scope-touched external boundaries, and the Gate 10 peer-set-uniformity requirement. The decomposer's `peer_set:` / `shared_conventions:` hint for this ticket is forwarded below as the upstream peer-set signal, AND — when this ticket is a member of a cross-ticket `shared_input_boundary` family (the same external input class is consumed by sibling tickets too) — that membership (the shared input class + the sibling ticket ids) is forwarded as the upstream signal for the rubric's Gate 7 sibling-guard requirement, which states what each member, including one that delegates to a shared parser, owes in its Gate 9 R2 row. ACs that fail any gate will be rejected." Substitute `{rubric_path}` with the absolute path of the rubric's rules file the orchestrator resolves (the first of the two files it `Read`s for the Phase 4 evaluator, and the only one the planner receives); the plugin-relative path does not exist in the user's repository.
- The literal instruction: "Emit a `### Capabilities` section in the ticket between `### Implementation Notes` and `### Claude Code Workflow`. Each row carries `Name | Type | Purpose | Used by | Bound AC(s)`."
- The literal instruction: "Apply Gate 6 of the canonical AC Quality Criteria — every runtime/visual AC (live rendering, console-error count, keyboard focus/hover, WCAG contrast, network I/O, FS-state-dependent) MUST appear in at least one row's `Bound AC(s)` column OR be rewritten as a static AC. If the available capabilities probe returned `(none)` and an AC is runtime/visual, list the gap under `#### Capability Gaps` and rewrite the AC to be static-verifiable."

Planner behaviour: draft every AC to satisfy Gates 1-10 on first pass; when the file-count axis and AC-count axis of Gate 5 disagree, include a short rationale in the ticket so the evaluator can apply the single-axis tiebreak rule. When the decomposer-returned skeleton carries `peer_set: true` (forwarded with `title, scope_summary, size, depends_on`), treat it as the upstream Gate 10 signal and assert the unified-convention AC over that peer set (re-deriving the peer set from the final Scope; the hint is advisory).

### Partition is owned by the decomposer (all modes)

Partition (the decision of how many ticket skeletons to produce) is performed by the `decomposer` agent in every mode (bare / brief / findings). The planner receives N skeletons one at a time from the decomposer and never re-partitions its own draft. The legacy planner-side partition mechanisms (the per-mode partition heuristic, the per-tier dynamic shrinkage tied to `runtime_metrics:`, and the confidence-based loop skip) were removed in v6.2.0 when bare and brief modes were unified onto the decomposer-led partition path. See `references/spec-decomposer-input.md` for the input forms the orchestrator constructs.

## Phase 4: Ticket Evaluation

The orchestrator MUST invoke the `simple-workflow:ticket-evaluator` via the Agent tool. NEVER self-assess — the ticket-evaluator is the independent gate verifying AC Testability/Unambiguity. Fail immediately if it cannot be invoked.

**Return value cap**: per the Context Conservation Protocol in `agents/ticket-evaluator.md`, the evaluator's return value MUST stay under 500 tokens (PASS/FAIL verdict + per-AC findings). The full Feedback transcript is consumed by Phase 4's retry-with-feedback loop on FAIL; the orchestrator does not re-echo it.

### Canonical AC Quality Criteria injection

For every `ticket-evaluator` spawn (both the initial evaluation and any retry re-spawn), the orchestrator MUST `Read` both canonical files, `skills/create-ticket/references/ac-quality-criteria.md` (the gate rules) and `skills/create-ticket/references/ac-quality-grading.md` (the evaluator-only grading procedure), and inline-inject their full content, the rules file first and the grading file second, inside the one literal marker pair `<canonical_ac_criteria>` and `</canonical_ac_criteria>`. Both resolve under the plugin root, as `${CLAUDE_PLUGIN_ROOT}/skills/create-ticket/references/ac-quality-criteria.md` and `${CLAUDE_PLUGIN_ROOT}/skills/create-ticket/references/ac-quality-grading.md` with the variable expanded (the directory of `{rubric_path}`); the plugin-relative paths do not exist in the user's repository. The evaluator does NOT read either canonical file itself — it consumes only the marker block in its spawn prompt, so failure to inject is a contract violation that will cause the evaluator to fail-fast with ERROR. If either `Read` cannot resolve its canonical file, stop with an ERROR rather than spawning the evaluator without the full rubric. The planner receives only the rules file's path (Phase 3), never the grading file.

**Probe lines (Gate 6.5)**: every `ticket-evaluator` spawn prompt (initial AND retry) MUST also carry the `Available user skills:` line AND the `Available MCP servers:` line verbatim — the same Pre-computed Context probe lines inlined into the planner spawn for this ticket, `(none)` passed through unchanged. The evaluator has no Bash and grades Gate 6.5 only against these draft-time lines, so omitting them is a contract violation that silently degrades Gate 6.5 to `n/a`.

**When split (N > 1, any mode)**: Run the evaluation process below **independently per sub-ticket**. If any sub-ticket FAILs after exhausting retry/escalation, the entire create-ticket stops (all sub-tickets affected; no directories created; counter untouched).

**When not split (N = 1)**: Run the evaluation for the single ticket.

### Per-ticket evaluation process

1. Read the ticket content from Phase 3.
2. Spawn the **simple-workflow:ticket-evaluator** with the ticket content. Include the canonical AC Quality Criteria inline in the spawn prompt, delimited by `<canonical_ac_criteria>` ... `</canonical_ac_criteria>` (the rules text just `Read` from `references/ac-quality-criteria.md`, followed by the grading text just `Read` from `references/ac-quality-grading.md`, both inside the one block), plus the two probe lines above. Pass no per-spawn `effort` at any Size (SKILL.md Phase 4 **Effort**): the evaluator, whose agent file carries no `effort:` key, grades at the session effort the planner drafted at.
3. Output envelope: the evaluator returns a `Status: PASS|FAIL` line plus a per-AC findings list. Treat any other shape as ERROR.
4. Decision:
   - **PASS** → proceed to Common Write Path.
   - **FAIL** → enter the retry-with-feedback loop below.

### After a PASS: the written text is the graded text

A PASS covers the exact text the evaluator graded, and Common Write Path writes that text. Between a ticket's PASS and Step W-4 the only changes allowed are mechanical ones that Common Write Path makes itself: filling the placeholders that only the write path can resolve (`{NNN}`, and the ticket directory path where a draft holds a placeholder for it), adding the `Brief Slug` / `Brief Part` rows of W-9, and removing the `Change rationale:` comments a retry round added, which are notes to the evaluator and not ticket content.

Any other change to a ticket's text after its PASS voids that PASS, whoever makes the change and however small it is. The usual case is a split: a sibling ticket is revised in its retry round, and a ticket that already passed quotes the wording that changed. When this happens:

- Spawn a new ticket-evaluator on the changed ticket before Common Write Path, exactly as in step c below: a new agent, given the same spawn prompt contents as any other round. Comparing the changed text with the graded text, by the orchestrator or by any other agent, is not a grading and does not restore the PASS.
- This grading is a round like any other. It counts toward the limit of step d and toward the retry count of the escalation below, and a FAIL enters the retry-with-feedback loop, or the escalation once the limit is reached.
- In a split nothing is written until the current text of every sub-ticket holds a PASS; the atomic stop above is unchanged.

### Retry-with-feedback loop (FAIL path)

a. Save the evaluator's Feedback transcript.

b. Resume the **simple-workflow:planner** that wrote the draft instead of starting a new one: send a message to its agent id (the SendMessage tool, loaded through ToolSearch when it is deferred). It still holds the brief, the investigation and its own draft, so the message carries only the evaluator Feedback (all FAIL items + improvement suggestions), the instruction to revise its draft, the rubric's absolute path, and the 'Change rationale' instruction quoted at the end of this step. The resumed planner runs in the background and its reply arrives as a notification; wait for it before step c. Where the session offers no way to resume a finished agent, or the resume fails, re-spawn the **simple-workflow:planner** with: original ticket content (inlined verbatim into the spawn prompt); the assumed answers of Phase 2, if any, with the instruction to keep the draft's `Assumptions:` list verbatim; evaluator Feedback (all FAIL items + improvement suggestions); the rubric's absolute path, as in the Phase 3 literal instruction (Reading the rubric is not a ticket search, so the FS-search ban below does not cover it); instruction "For each FAIL item you revise, prepend a 'Change rationale: [why this addresses the feedback]' comment above the revised section. The evaluator reviews the rationale to verify intent."

#### Retry planner FS-search ban (token-efficiency contract)

The planner MUST honor the retry-spawn FS-search ban. Under v8.0.0 the planner's frontmatter omits the `tools:` field, so the agent inherits the parent session's full `Bash(*)` and MCP inventory; the FS-search ban is therefore a **prompt-level hard contract enforced solely by this spawn prompt and the agent body's `Note on subagent permission model` paragraph**, NOT by the permission system. The retry-planner agent body's `## Side-effect ban` section provides additional defense.

- The retry planner works **solely from the inlined prior draft** (on a resume, its own draft, already in its context) and the evaluator Feedback supplied in the resume message or the spawn prompt (plus the rubric at the absolute path step b passes; reading it is not a ticket search).
- The retry planner MUST NOT search the filesystem for the prior `ticket.md` (no `Bash(find:*)`, no `Bash(grep:*)`, no `Bash(ls:*)`, no `Read` of any `ticket.md` path on disk, no `Grep`/`Glob` over the repository looking for ticket files). The prior draft is already inline; re-discovering it from disk is forbidden and wastes cache.
- The retry planner MUST NOT shell out to look for ticket directories, `.simple-workflow/backlog/...`, or any `ticket.md` artifact under any path; the canonical input is the inlined draft text only.
- These suppressions are **intentional** even when the underlying tool permission would allow the call. Treat the constraint as a hard contract: if the inlined draft is malformed or missing, fail-fast with `ERROR: retry spawn missing inlined prior draft` rather than reaching for the filesystem (a resumed planner that no longer holds its draft fails the same way, and the orchestrator then re-spawns it).

c. Re-spawn the **simple-workflow:ticket-evaluator** on the revised ticket. Every round's evaluator is a new agent: NEVER resume, or send a message to, the evaluator of an earlier round, because an evaluator that still holds its earlier verdict checks whether its own findings were answered instead of grading the draft. Again include the canonical AC Quality Criteria inline in this retry spawn prompt, delimited by the same `<canonical_ac_criteria>` ... `</canonical_ac_criteria>` marker pair and carrying the same two files in the same order (`references/ac-quality-criteria.md`, then `references/ac-quality-grading.md`), re-`Read` for this spawn. Missing the marker block causes the evaluator to fail-fast with ERROR. Also carry the same two probe lines (verbatim, `(none)` passed through; see **Probe lines (Gate 6.5)** above) and, as in step 2, pass no per-spawn `effort`.

d. Max 2 rounds (initial + 1 revision). If still FAIL, run the autopilot-policy escalation below.

### Autopilot-policy escalation (gates.ticket_quality_fail)

After 2 rounds of FAIL (the initial grading plus 1 revision), look for a policy file. Check `{ticket-dir}/autopilot-policy.yaml` at `.simple-workflow/backlog/product_backlog/{parent-slug}/{ticket-dir}/` first; note that Step W-8 writes this per-ticket copy only after the ticket passes and its directory is created, so on the normal path it does not exist yet here and the brief-parent file below is the one that applies. If missing **and** `brief=<path>` was given **AND** `brief_mode == auto` (resolved per the canonical precedence rule **chain: precedes mode:** introduced in vX.Y.0: `chain: on` → `brief_mode == auto`, `chain: off` → `brief_mode == manual`; when `chain:` is absent the legacy `mode:` field is read for backward compatibility; super-legacy briefs lacking both keys are treated as `auto` ≡ `chain=on`. The deprecated `mode=` argument supplied to `/brief` is mirrored into the brief frontmatter's `mode:` field, so this fallback path continues to honour pre-vX.Y.0 briefs unchanged. The `mode:` field will be removed in a future major (deferred from v9.0.0); the precedence rule converges on the `chain:` reader at that point.), also check `{brief-parent-dir}/autopilot-policy.yaml` (e.g. `.simple-workflow/backlog/briefs/active/{slug}/`). When `brief_mode == manual` (≡ `chain: off`), the brief-parent `autopilot-policy.yaml` fallback is **skipped** — manual-mode runs do not pull retry-strategy from autopilot policy and proceed directly to the interactive flow below.

- If a policy file is present, read `gates.ticket_quality_fail`:
  - `retry_with_feedback` + retry count < `max_retries` → continue retrying: run one more revision round (steps a-c above), then re-check this condition after each further FAIL. The retry count is the number of revision rounds already run, so it is 1 on the first arrival here; with the template default `max_retries: 3` this allows up to 3 revisions, 4 gradings in all. Print `[AUTOPILOT-POLICY] gate=ticket_quality_fail action=retry_with_feedback round={n}` before each added round.
  - else (any other action, or the retry count has reached `max_retries`) → stop. Print `[AUTOPILOT-POLICY] gate=ticket_quality_fail action=stop`.
- Else interactive flow:
  - `AskUserQuestion`: "The ticket has unresolved quality issues: [list]. Proceed anyway or stop to revise manually?"
  - Proceed → Common Write Path with issues noted.
  - Stop → print ticket path + issues.
- **Non-interactive fallback**: If `AskUserQuestion` unavailable / errors, default to **stop**. Print "Stopped: /create-ticket cannot resolve FAIL gates non-interactively. Ticket saved at <path>. Re-run interactively." and exit. Do NOT hang.
