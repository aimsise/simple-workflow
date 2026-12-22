# simple-workflow

[![CI](https://github.com/aimsise/simple-workflow/actions/workflows/ci.yml/badge.svg)](https://github.com/aimsise/simple-workflow/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/aimsise/simple-workflow?sort=semver)](https://github.com/aimsise/simple-workflow/releases)
[![License: Apache 2.0](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](https://opensource.org/licenses/Apache-2.0)

The [Claude Code](https://docs.anthropic.com/en/docs/claude-code) plugin for **end-to-end AI development workflows**. From idea to pull request: structured interview, codebase investigation, multi-agent implementation, security audit, code review, and PR creation, all automated.

Built on a **Harness for long-running AI agents** that brings *loop engineering* to the development lifecycle — a rigorous, closed *inner loop* (act → verify → correct → continue) bounded by contract stopping conditions — with strict context management, information firewalls, and a cross-session knowledge base that improves accuracy with every completed ticket.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/brief-chain-overview-dark.png">
    <img src="docs/brief-chain-overview.png" alt="How /brief chain=on runs: /brief then /create-ticket then /autopilot, which executes each topological wave of non-blocked tickets concurrently — one ticket-executor subagent per ticket, each in its own git worktree running /scout, /impl (with an inner verify loop) and /ship — ending in one pull request per ticket" width="860">
  </picture>
  <br>
  <sub><i>The <code>/brief chain=on</code> full-automation flow (opt in with <code>chain=on</code>; no longer the default as of v10.0.0) at a glance: skills (blue) drive subagents (green); <code>/autopilot</code> runs each topological wave of non-blocked tickets concurrently — one <code>ticket-executor</code> per ticket, each in its own git worktree — and the per-wave loop and the in-<code>/impl</code> verify loop are red; lifecycle hooks drive and guard every step. With <code>parallel=off</code> the same <code>/scout</code> → <code>/impl</code> → <code>/ship</code> pipeline runs one ticket at a time in the main session. The full flow — agents · hooks · harness — is in the collapsible below.</i></sub>
</p>

<details>
<summary><b>Full flow — every skill, agent, hook &amp; harness mechanism</b></summary>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/brief-chain-flow-dark.png">
    <img src="docs/brief-chain-flow.png" alt="Detailed /brief chain=on execution flow: each phase's work, subagents and artifacts; the handoff and harness applied between phases; the lifecycle hooks; the wave scheduler running non-blocked tickets concurrently through ticket-executor subagents in isolated git worktrees; the per-wave loop, the in-/impl verify loop, and cross-wave branch integration; and a summary of the harness mechanisms" width="860">
  </picture>
</p>

<sub>Regenerate: <code>python3 docs/gen-brief-chain-overview.py</code> · <code>python3 docs/gen-brief-chain-flow.py</code></sub>

</details>

## Prerequisites

- [Claude Code](https://docs.anthropic.com/en/docs/claude-code) CLI **v2.1.232 or later**, installed and authenticated (the hooks and skills rely on hook-input fields, the `background:` skill field and the background-subagent default introduced up to that version; see Operational Notes)
- [GitHub CLI](https://cli.github.com/) (`gh`) — required for pull-request creation
- `git` and `jq`

simple-workflow runs entirely against your local filesystem and your existing GitHub remote — no external services, no database, no separate auth.

## Quick Start

Claude Code resolves plugin names only against marketplaces that have already been registered, so installing `simple-workflow` is a two-step flow: register the repository as a marketplace, then install the plugin by name from it.

```bash
# Step 1 — register aimsise/simple-workflow as a marketplace
claude plugin marketplace add aimsise/simple-workflow

# Step 2 — install the simple-workflow plugin from that marketplace
claude plugin install simple-workflow@aimsise-simple-workflow
```

Inside an active Claude Code session, the equivalent slash commands are `/plugin marketplace add aimsise/simple-workflow` and `/plugin install simple-workflow@aimsise-simple-workflow`. The `aimsise-simple-workflow` suffix is the `name` declared in [`.claude-plugin/marketplace.json`](.claude-plugin/marketplace.json) and is what disambiguates the plugin when more than one marketplace is registered.

### Installation scope

`claude plugin install` writes to your **user scope** (`~/.claude/settings.json`) by default, making the plugin available across every project on your machine. To pin the plugin to a single repository so collaborators inherit it on clone, install at **project scope** instead:

```bash
claude plugin install simple-workflow@aimsise-simple-workflow --scope project
```

Project scope writes the marketplace and plugin entry to `<repo>/.claude/settings.json` — commit that file to share the configuration with your team. To migrate an existing user-scope install to project scope, uninstall first so the two entries do not coexist:

```bash
claude plugin uninstall simple-workflow@aimsise-simple-workflow --scope user
claude plugin install   simple-workflow@aimsise-simple-workflow --scope project
```

`--scope local` is also accepted; it writes to `<repo>/.claude/settings.local.json`, which is gitignored, so the plugin stays installed for you on this clone but does not propagate to collaborators. Slash-command forms (`/plugin install ... --scope project`, `/plugin uninstall ... --scope user`) work identically from within an active Claude Code session.

## Usage

Inside an active Claude Code session, type `/brief <idea>` to produce a structured brief and decision policy and then stop for your review — or type `/brief <idea> chain=on` to hand the whole pipeline to the plugin end-to-end: codebase investigation, requirements interview, ticket creation, implementation, multi-agent review, and pull request.

Full argument signature: `/brief <what-to-build> [chain=on|off] [parallel=on|off|metric-only]` (default `chain=off`; a bare `/brief` writes the brief and stops — under `chain=on` the chained run defaults `parallel=on`). The `chain=on|off` form is canonical; `mode=auto|manual` is a deprecated legacy alias (`chain=on` ≡ `mode=auto`, `chain=off` ≡ `mode=manual`) — still accepted (with a deprecation warning); slated for removal in a future major (deferred from v9.0.0). `/autopilot <slug>` accepts the same `[parallel=on|off|metric-only]` token, plus `parallel_max=<N>` (the wave concurrency cap, default 4).

**Multi-verifier evaluation**: tickets that resolve the `thorough` or `exhaustive` verification depth (every M, L and XL ticket under the default depth matrix) run their AC evaluation as a 3-lens parallel multi-verifier panel, through Claude Code's Workflow tool when it is available and through ordinary subagents otherwise. The evaluator runs on Opus at every tier by default, at the session effort like the Generator and at `xhigh` effort for critical or `exhaustive` work; `SW_EVALUATOR_MODEL=tiered` restores Sonnet at `thorough`. To lower the cost, set `verification_depth: standard` in the brief's `autopilot-policy.yaml`, or set `SW_THOROUGH_MULTI_VERIFIER=off` to keep the `thorough` depth with a single evaluator. The `uc=` argument that switched this panel before v12.0.0 is retired: `/brief`, `/autopilot` and `/impl` strip it with a WARNING. Details: `skills/impl/references/verification-depth.md`.

**Wave-parallel ticket execution** is also **on by default** (v9.0.0): under `/autopilot` (and `/brief chain=on`) a multi-ticket run executes its `/scout`→`/impl`→`/ship` pipeline through one `ticket-executor` subagent per topologically-ready ticket / wave (each in an isolated git worktree, merged at wave boundaries), instead of the inline serial loop. Pass **`parallel=off`** to revert to the byte-identical v8.7.0 inline serial loop; the `SW_PARALLEL_TICKETS_MODE=off` / `SW_PARALLEL_HOOKS_MODE=off` environment kill switches force serial globally (the panic button when you cannot edit a `/brief`-chained invocation). A fat-fingered `parallel=<garbage>` value fails **safe to `off`** (the proven serial path), surfaced via `[PARALLEL-MODE] mode=off active=n reason=invocation-unknown-value-failsafe`. Default-on applies under `chain=on`; under `chain=off` (the bare-`/brief` default as of v10.0.0) there is no chained `/autopilot`, so `parallel` resolves `off`.

| Mode | Command | Result |
|------|---------|--------|
| Brief-assisted manual (default, `chain=off`) | `/brief <idea>` | Structured brief and decision policy are produced, then it stops with manual next-steps; you drive each subsequent step (legacy alias: `mode=manual`) |
| Full automation (`chain=on`) | `/brief <idea> chain=on` | Idea → PR with zero intervention; large scopes are auto-split into multiple tickets and executed in dependency order |
| Resume an interrupted run | `/autopilot <slug>` | Pick up where a previous automated run left off using state files under `.simple-workflow/backlog/` |

### Execution chains

Three typical execution patterns:

```text
# 1. Brief-assisted manual (type each command; repeat scout→impl→ship per ticket):
/brief <idea> chain=off
/create-ticket
/scout
/impl
/ship   # → PR

# 2. Brief manually, then switch to autopilot for the per-ticket loop:
/brief <idea> chain=off
# ...inspect the brief, then opt into autopilot: set `chain: on` in the brief file and
# re-run /create-ticket so each ticket dir receives autopilot-policy.yaml (re-propagation):
/create-ticket brief=.simple-workflow/backlog/briefs/active/<slug>/brief.md
/autopilot <slug>
# autopilot then runs tickets wave-parallel by default (one ticket-executor per non-blocked ticket): /scout → /impl → /ship → PR   ← loop engineering fires (the closed inner loop self-drives)
# (running /autopilot directly on a chain=off brief stops with a re-propagation directive)

# 3. Full automation (one command — opt in with chain=on):
/brief <idea> chain=on
# brief chains: /create-ticket → /autopilot → wave-parallel tickets (per ticket: /scout → /impl → /ship) → PR   ← loop engineering fires once /autopilot takes over
# (a bare /brief <idea> now defaults to chain=off: it writes the brief and stops — see pattern 1)
```

> **Caveat — full automation works best on focused, well-scoped ideas.** On overly broad or ambiguous input, the model can break output contracts, fabricate intermediate state, and continue past failures without surfacing them. Full automation has fewer human-in-the-loop checkpoints than the brief-assisted manual flow, so this kind of misbehaviour is easier to miss. For large or exploratory work, prefer `chain=off` (you inspect artifacts at each step) or split the work into smaller, focused briefs.

For phase-by-phase workflows on an existing backlog (skipping the brief), run `/help` inside Claude Code to discover the individual slash commands, or browse `skills/` in this repository.

Tickets carry a `### Capabilities` section that records which user Skills and MCP servers were available when the ticket was drafted and binds each runtime/visual acceptance criterion (live rendering, console-error count, keyboard focus/hover, WCAG contrast, network I/O, FS-state-dependent) to a concrete capability — so the downstream verifier (`/impl` -> `ac-evaluator`) picks evidence-gathering tools from the upstream-recorded mapping rather than re-deriving relevance per spawn.

## Why simple-workflow?

simple-workflow stands on three pillars — together they form the closed *inner loop* of *loop engineering* and the engineering around it that makes the loop trustworthy enough to run unattended:

- **Harness Engineering**: an asymmetric information firewall between code authors and code judges (the Generator-Evaluator pattern), ticket-confined artifacts, and safe-clear `[SW-CHECKPOINT]` markers are enforced *structurally* — by lifecycle hooks, fresh sub-agent contexts, and on-disk artifacts that hold regardless of model behavior. The bounded sub-agent return budget (< 500 tokens) is a *prompt-level contract* pinned by contract tests, not a runtime-truncation guarantee
- **Context Conservation**: the context window is treated as a consumable resource — sub-agents return < 500-token summaries, artifacts live on disk, and state survives compaction
- **Cross-session learning**: evaluation logs are distilled into reusable patterns that future implementations inject into their prompts, so the system gets better at your project the more tickets it completes

These pillars exist because Claude Code is powerful, but its context window is finite — and fragile. Long-running agent sessions face four structural threats:

| Threat | What happens | Structural countermeasure |
|--------|-------------|--------------------------|
| **Loss** | Session boundaries — compaction, exit — discard accumulated understanding | Automatic state snapshots, on-restart recovery, cross-session learning |
| **Exhaustion** | The window fills up, degrading instruction-following and response quality | Bounded sub-agent returns (< 500 tokens), phase-aware context release |
| **Contamination** | Biasing information leaks into contexts where it distorts judgment | Information firewall + ticket directory confinement (see [Harness Engineering](ARCHITECTURE.md#harness-engineering)) |
| **Bloat** | Unbounded intermediate output crowds out critical instructions | Artifacts written to files, structured summaries returned to orchestrator |

simple-workflow addresses the **structural** threats — Loss, Contamination, Bloat — with architectural constraints that hold regardless of model behavior: automatic snapshots, the information firewall + ticket confinement, and artifacts-to-disk. **Exhaustion** is mitigated by a mix of structural measures (fresh sub-agent contexts, phase-aware context release) and a prompt-level return-size contract (< 500 tokens) pinned by contract tests rather than enforced by runtime truncation. For a deeper walkthrough of each pillar — Context Conservation Protocol, Harness Engineering, Knowledge Base, and Ticket Management state machine — see [ARCHITECTURE.md](ARCHITECTURE.md).

## Setup & Configuration

The first time the plugin runs in a project, the target repository is prepared automatically: `git init -b main` if no repo exists (falls back to plain `git init` on git <2.28), an initial commit if HEAD is missing, and an idempotent append of `.simple-workflow/` and the slash-less `.simple-workflow` to `.gitignore` (the slash-less form also matches the `.simple-workflow` symlink that wave-parallel executors create in their worktrees; committed as `chore: add simple-workflow artifacts to .gitignore`). Once `.simple-workflow/.setup-done` is written, simple-workflow will **never** touch your `.gitignore` again — manual deletions are permanent.

### Sharing selected paths under `.simple-workflow/`

`.simple-workflow/` is gitignored by default, so the ticket counter (`.simple-workflow/.ticket-counter`) and every other artifact stay local — each developer starts independently at T-001. To share specific paths across a team (e.g. the counter for shared numbering, or project-wide spec docs), use the surgical opt-out below. The single-line `!.simple-workflow/.ticket-counter` does **not** work because git does not descend into an ignored parent directory; the structure must always be (1) un-ignore the directory, (2) re-ignore everything by default, (3) selectively un-ignore the path(s) you want tracked.

```gitignore
!.simple-workflow/                            # un-ignore the directory so git descends into it
.simple-workflow/*                            # re-ignore all contents by default
!.simple-workflow/.ticket-counter             # ...except the shared ticket counter
!.simple-workflow/docs/                       # ...and the docs/ directory
.simple-workflow/docs/*                       # re-ignore its contents
!.simple-workflow/docs/specs/                 # ...except specs/
!.simple-workflow/docs/specs/**               # ...including everything under specs/
```

Anything not explicitly un-ignored stays gitignored, so research notes, plans, eval logs, and the knowledge base remain private. Concurrent ticket creation by multiple developers will produce git conflicts on a shared counter — that is the expected trade-off. simple-workflow's behavior does not depend on whether files are tracked; these patterns are purely a per-team policy decision.

## Operational Notes

### Long idle gaps: start a new session before resuming

Claude Code's ephemeral prompt-cache entries have a roughly 1-hour TTL. If a session sits idle past that window — for example, an overnight pause — the next turn re-warms the cache from scratch and can rewrite **hundreds of thousands of cache_creation tokens** in a single turn.

**Recommendation**: if a simple-workflow session has been idle for more than ~1 hour, exit and start a fresh session. Phase-terminating workflows emit a `[SW-CHECKPOINT]` block precisely so that `/clear` or session exit is safe, and the plugin reconstructs the in-progress phase from `phase-state.yaml` on the next session.

### Resuming an interrupted automated run

If an automated run ends with a `partial` status before reaching the context-window cap, the model likely self-aborted before Claude Code's auto-Compaction had a chance to fire. Run `/autopilot <slug>` in a fresh session to pick up where it left off — state files in `.simple-workflow/backlog/` provide the resume point.

### Wave-parallel runs: worktree base, remote, and Claude Code version

Wave-parallel execution (`parallel=on`, the default under `chain=on`) spawns each `ticket-executor` with the Agent tool's `isolation:"worktree"`. Since Claude Code v2.1.133 the platform bases such a worktree on `origin/<default-branch>` (`worktree.baseRef: "fresh"`, the default) and on the orchestrator's current `HEAD` only when you set `worktree.baseRef: "head"` in your settings or the repository has no remote. The executor re-points its worktree branch onto the run's local `ap-integration/<parent>` integration branch before it starts the pipeline, so later waves build on earlier waves' commits in either configuration; setting `"worktree": { "baseRef": "head" }` in `~/.claude/settings.json` merely turns that re-point into a no-op. The plugin's Stop / SubagentStop / PostToolUse hooks rely on hook-input fields that exist in Claude Code v2.1.218 or later (`agent_transcript_path`, `last_assistant_message`, the `background:` skill field); older hosts degrade to the transcript-scanning paths but are not tested.

### Auto-`/compact` between autopilot tickets

Long-running `/autopilot` pipelines automatically run `/compact` at the **ticket boundary** so the conversation context does not fill up between tickets. `/compact` is injected via terminal-multiplexer keystroke from `hooks/post-ship-state-auto-compact.sh` (the de-facto primary: it fires when `/autopilot` writes `steps.ship: completed`, which in practice comes before the next `/scout`, and its `stop_reason` is still recorded as `safety_net`) and `hooks/pre-next-scout-auto-compact.sh` (a dedup-coordinated fallback before the next ticket's `/scout`, originally designed as the primary). After compaction `hooks/session-start.sh` re-injects `/autopilot <slug>` and the resume contract picks up the next ticket from `autopilot-state.yaml`.

- **Default**: ON inside an autopilot run, OFF outside.
- **Kill switch**: set `SW_AUTO_COMPACT_ON_SHIP_MODE=off` in your environment to disable (preserves the pre-v7 behaviour). `SW_AUTO_COMPACT_ON_SHIP_MODE=metric-only` logs the intent without injecting.

#### Terminal requirements for keystroke injection

`hooks/lib/inject-keys.sh` types `/compact` and the post-compact `/autopilot <slug>` back into the **originating** terminal surface — not whichever surface the user happens to focus when the hook fires. Support depends on what remote-control interface the host terminal exposes:

| Terminal | Supported | Notes |
|---|---|---|
| **tmux**, **GNU screen**, **WezTerm** | Yes | No extra setup |
| **kitty** | Yes | Requires `allow_remote_control yes` in `kitty.conf` |
| **iTerm2** | Single iTerm window only | Needs macOS Automation permission (`osascript` → iTerm). Multiple iTerm windows are unsolvable via AppleScript — refocus the originating window before each ticket boundary, or use tmux |
| Apple Terminal, Warp, Ghostty, Windows | No | Focus-leak risk (Apple Terminal) or no pane-targeted send-text CLI (others) |

**Recommendation: run `claude` inside tmux for any unattended autopilot run.** It is the only supported backend whose injection is provably correct under arbitrary focus changes during a multi-hour run, and it requires no OS configuration.

When injection cannot fire, the hook surfaces a one-line diagnostic via `inject_keys_failure_hint` as `additionalContext` in the next turn, and the autopilot continues — `/compact` is best-effort and never blocks `/scout` / `Edit` / `Write`.

## Limitations

- Designed for use with Claude Code CLI. IDE extensions (VS Code, JetBrains), the desktop app, and Claude Code on the web have no terminal multiplexer to receive the keystroke-injected `/compact`, so the auto-`/compact` between autopilot tickets is a silent no-op there (the run continues; context is bounded only by Claude Code's own auto-compaction), and hooks/plugin features may be limited.
- After an auto-compaction Claude Code re-attaches only the first ~5,000 tokens of each invoked skill (25,000 tokens across all skills). The long orchestrator skills (`/autopilot` ≈ 20k tokens, `/impl` ≈ 14k tokens) therefore rely on the `hooks/session-start.sh` re-injection of `/autopilot <slug>` to be re-read in full after a compaction; do not expect a compacted session to keep following the tail of a long skill without that re-injection.
- **Wave-parallel runs and the Write / Edit guards**: on a Claude Code version that keeps an agent under an isolation worktree from using the Write or Edit tool outside that worktree, a wave-parallel run writes each ticket's artifacts under `.simple-workflow/` through the shell. A file written through the shell does not pass the hooks that fire on Write or Edit, so the home-path and sensitive-file checks of `pre-write-safety.sh` / `pre-edit-safety.sh` do not run on those artifacts, and other hooks keyed on those tools (for example the phase-boundary metrics of `post-phase-checkpoint.sh`) can miss them as well. Files inside the worktree, the product source included, are not affected. The accept-set gate is not affected: `accept-set-verify.sh` also runs when the evaluator stops. Pass `parallel=off` (or set `SW_PARALLEL_TICKETS_MODE=off`) to run serially with every hook in place.
- Pull-request creation requires GitHub CLI (`gh`) with authentication. Other Git hosting services are not supported.
- Ticket management uses the local filesystem (`.simple-workflow/backlog/`). There is no sync with external issue trackers (Jira, Linear, etc.).
- Sub-agents consume API tokens independently. The Generator (implementer) always runs on the `opus` alias (the current Opus generation; the `fable` alias selects a higher tier above it and is selectable per agent with `model: fable`), and the AC evaluator also runs on `opus` at every tier by default, at the session effort like the Generator and at `xhigh` effort for critical/exhaustive work (set `SW_EVALUATOR_MODEL=tiered` to restore the prior routing: `sonnet`, the current Sonnet generation with 1M context on the API, for routine tickets and `opus` for critical/exhaustive work), so larger or higher-risk tickets may incur higher API costs. M+ tickets additionally run a 3-lens parallel evaluator panel (Opus by default; Sonnet at `thorough` under `tiered`), further increasing token cost; `SW_THOROUGH_MULTI_VERIFIER=off` or a policy `verification_depth: standard` lowers it.
- Built-in test/lint detection covers JS, Python, Rust, Go, JVM (Gradle/Maven/sbt), .NET, Ruby, Elixir, Swift, Flutter/Dart, PHP, and Make. For other ecosystems, wrap your test/lint commands in a Makefile (`make test` / `make lint`) or the evaluator falls back to static code analysis only.
- Some recovery paths require interactive mode; running in `claude -p` or CI may stop with an explanatory message rather than complete the recovery.
- **Operating system support**: macOS and Linux are verified (the hook layer is `bash` + `jq`, with optional `yq` / `python3`). Windows is **not** verified — the `bash`+`jq` hook layer requires a POSIX environment (Git Bash, WSL, or Cygwin); native Windows is unsupported.
- **Global command blocks (installation footprint)**: a `v8.0.0` defense-in-depth `Bash` pre-hook unconditionally blocks four command classes in **every** project and session where the plugin is active — network egress (`curl`, `wget`, `scp`, `rsync … ssh`), identity spoofing (`git config user.email|user.name|core.hooksPath`), privilege escalation (`sudo`, `chmod 777`, `chown root`), and commit subversion (`git commit --amend`, `git stash drop`, `git reflog expire`, `git push … --no-verify`). A blocked command exits 2 with a `Blocked: … (v8.0.0 defense-in-depth)` message; there is currently no per-project opt-out knob. Installing the plugin at **project scope** rather than user scope confines these hooks (and all others) to a single repository.
- **Automatic git setup at session start**: under a user-scope install the `SessionStart` setup (see [Setup & Configuration](#setup--configuration)) runs in **any** working directory the session opens — so opening a non-project directory (e.g. `$HOME`) once will `git init` it and add an initial commit. Install at project scope to confine setup to one repository.

## Contributing

Contributions are welcome! Please see [CONTRIBUTING.md](CONTRIBUTING.md) for guidelines.

## License

[Apache License 2.0](LICENSE)
