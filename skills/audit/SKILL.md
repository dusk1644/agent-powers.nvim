---
name: audit
description: Independent Fresh-Context Full Project Audit (/audit). Supports Fast single-agent blind audit and Preset multi-role orchestration (Auditor + Helper cross-check), writing concrete evidence-backed findings without nitpicking.
---

# Independent Fresh-Context Audit (`/audit`)

## Context Hygiene & Scope (`Fresh Context != No-Scope Audit`)

- Stay strictly inside `cwd`; never run `Bash(echo $AVIM_*)`, invoke `Skill(engineering-principles)`, or scan `..` / `~/.claude/skills/`.
- Treat this session as **zero-history** and **strictly read-only** — never edit repository code or commit changes.
- **Isolate chat bias, NOT scope or goals**: Unscoped whole-repo blind sweeps waste tokens re-reading untouched stable code and invite low-value nitpicking. Default to a **Scoped Audit** anchored on the user's stated focus, current Git diff, touched modules, and adjacent call-sites; run a **Full-Repo Audit** only when the user explicitly asks for a milestone/pre-release architectural checkup.
- **Read**: project truth docs (`README.md`, `spec.md`/`product.md`, `AGENTS.md`, `architecture.md`, `decisions/*.md`), target scope (or full codebase for milestone sweeps), runnable tests, and Git state. Ignore scratch planning notes (`plan.md`, `roadmap.md`).
- **Exclude**: earlier `audit-*.md` reports, audit logs, or author self-explanations.
- Write the complete raw Markdown report to `$AVIM_AUDIT_PATH` (check once when saving) or a standalone report path, and print the exact file path so the user can open it directly.

## Mode (`[preset]` vs `[simple]`)

- **`[simple]` (Fast Audit)**: Single isolated **Auditor** runs a focused audit (scoped to user goal/diff by default, or whole-project on explicit milestone request). Do not spawn other Agents.
- **`[preset]` (Preset Multi-Role Audit)**: As lead **Auditor**, orchestrate bounded read-only evidence gathering via `$AGENT_BUFFER_CLI` with explicit scope & focus per pass, verify every returned claim directly against real files, deduplicate, and write ONE authoritative raw report.

## Preset Multi-Role Audit Orchestration (`$AGENT_BUFFER_CLI`)

In **`[preset]`** mode (when the codebase is non-trivial or the user wants multi-Agent audit), spawn read-only **`Helper`** (`$AVIM_ROLE_HELPER`) passes (and optionally a heterogeneous second-opinion pass using a different CLI) in fresh isolated sessions. Always strip `spawned ` from stdout and never put the exact `--match` marker verbatim in the prompt:

```sh
# Pass A — Helper: run automated tests, check doc-vs-code truth loop, sweep for stale callers
HLP="${AVIM_ROLE_HELPER:-${AGENT_BUFFER_PROFILE:-claude}}"
T1=$("$AGENT_BUFFER_CLI" spawn "$HLP" "Strictly READ-ONLY Audit Helper. Do not edit files or spawn agents. In cwd: (1) locate & run existing automated tests and report exact pass/fail output; (2) check README/spec/AGENTS promises vs real code for concrete contradictions or dead callers. Cite file:line. On your final line, output the word AUDIT_A and the word READY joined by an underscore.")
T1="${T1#spawned }"

# Pass B (optional on multi-module repos) — independent architecture / edge-case / security scan
ALT="${AVIM_ROLE_MAIN:-$HLP}"
T2=$("$AGENT_BUFFER_CLI" spawn "$ALT" "Strictly READ-ONLY Audit Reviewer. Do not edit files or spawn agents. Inspect cwd for real architecture coupling bugs, broken realistic user paths, Windows/cross-platform bugs, or state/persistence bugs. Ignore style taste and obscure theoretical edge cases. Cite file:line. On your final line, output the word AUDIT_B and the word READY joined by an underscore.")
T2="${T2#spawned }"

"$AGENT_BUFFER_CLI" wait "$T1" --match "AUDIT_A_READY" --timeout 240000
"$AGENT_BUFFER_CLI" read "$T1" --lines 100
"$AGENT_BUFFER_CLI" wait "$T2" --match "AUDIT_B_READY" --timeout 240000
"$AGENT_BUFFER_CLI" read "$T2" --lines 100
```

- Always spawn audit helper passes in the background (**do NOT pass `--visible`** unless the user explicitly asks to open a split) — hidden background passes stay inspectable via `$AGENT_BUFFER_CLI read` and any host UI that tracks them.
- **Auditor Verification Gate**: Never blindly copy helper findings into the final report — confirm each `file:line` claim yourself and drop false positives or pedantic nitpicks. Helpers never edit files or spawn sub-agents.

## Three Observation Layers

Leave clean areas empty — **never invent findings to pad sections**:

1. **Product Direction**: Positioning, boundaries, UX/DX coherence, and justified complexity.
2. **Architecture & Structure**: Deep vs shallow modules (apply the deletion test to pass-through wrappers), change locality, module boundaries, hidden coupling, and defensive patch bloat (when one feature clusters multiple defects or layered workarounds, recommend questioning/replacing the design rather than adding another patch).
3. **Simplicity, Consistency & Implementation Quality**: Doc-vs-code Truth Loop, concrete bugs on realistic user paths, error paths, cross-platform behavior, and test coverage.

## Finding Contract

For each concrete finding, state:
- **Severity** (`high` / `medium` / `low`) and **location** (`file:line`)
- **Problem & project-level impact**
- **Concrete evidence** (observed code, probe, or executed test output — never speculation)
- **Recommended direction** and **benefits / costs / risks**

## Multi-Round Convergence & Loop Circuit Breaker

Whole-project blind audit is a **discovery tool**, not an infinite exit condition. Repeatedly carpet-bombing a large codebase chasing an artificial "0 findings" drives scope creep and manufactures regressions. Enforce progressive scope shrinking and a hard round cap:

1. **Round 1 (Full Blind Discovery)**: Audit the whole target codebase across all three observation layers.
2. **Round 2 (Diff + Adjacent Surfaces)**: Audit Round 1 fixes and their directly affected callers/modules — verify zero regressions and immediate ripple effects without re-sweeping unrelated legacy files.
3. **Round 3 (Final Verification Cap)**: Verify Round 2 fix diffs and automated test suites only. **Hard circuit breaker after Round 3**: if real `high`/`medium` defects still remain, **stop the audit-fix loop** and escalate to the human to re-scope, redesign, or accept trade-offs.
4. **Separate Accounting**: Tag every finding as **new regression** (introduced by current changes/fixes) vs **pre-existing legacy**. Never let unrelated legacy `low` items expand Round 2–3 fix scope.
5. **Ship Gate**: Mark **Converged** once `high = 0`, new regressions = `0`, core-path real `medium` defects = `0`, and automated tests pass. Keep pre-existing `low` polish and settled trade-offs in `Remaining items` for human triage — after static convergence, hand off to real interactive testing rather than further static sweeps.

## Convergence & Fix Triage Footer

Close every report with:
- **High/Medium real defects**: count & summary (`0` if clean), explicitly separating **new regressions** vs **pre-existing legacy**
- **Remaining items**: pre-existing `low` polish or formally settled trade-offs (do not block convergence)
- **Verified tests & gaps**: exact executed suites (and recommend interactive live testing once static checks converge)
- **Recommendation**: `[x] Rework (Round N/3)` · `[x] Converged (ready for human approval)` · `[x] Escalate to human (Round 3 cap or recurring-module circuit breaker)`
- **Triage reminder for fixer**: Bucket findings before coding — *(1) structural fix, (2) minimal local bugfix, (3) align docs/boundaries instead of heavy defensive bloat, (4) reject with evidence*. **Touch only what is broken**: never bundle speculative micro-optimizations or drive-by refactors into a bugfix pass — optimizing without a real bottleneck mostly manufactures new regressions. **Two circuit breakers**: *(a) Module-level* — if the same feature or module keeps surfacing defects across consecutive audit rounds (or already carries layered defensive patches), **STOP patching symptoms** and ask the human whether to simplify, replace the design, or cut it; *(b) Loop-level* — never exceed 3 audit-fix rounds without human intervention.

## Rules

- Be rigorous, never pedantic (*never make the cure worse than the disease*).
- **Right tool for the layer**: Static code audit is strong on business logic, state machines, lifecycle invariants, repo boundaries, and mechanical UI contracts — it is **unreliable** for visual aesthetics, layout proportions, and multi-step interactive UX feel. Never burn tokens speculating on look-and-feel from raw code; explicitly mark visual/interactive UX flows for human live testing and screenshot review.
- Never recommend speculative micro-optimizations without a concrete, measured bottleneck.
- Respect settled trade-offs in `decisions/*.md` unless concrete new evidence invalidates them.
