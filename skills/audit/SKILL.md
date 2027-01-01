---
name: audit
description: Independent Fresh-Context Full Project Audit (/audit). Supports Fast single-agent blind audit and Preset multi-role orchestration (Auditor + Helper cross-check), writing concrete evidence-backed findings without nitpicking.
---

# Independent Fresh-Context Audit (`/audit`)

## Context Hygiene (`Fresh Context != Blind Context`)

- Stay strictly inside `cwd`; never run `Bash(echo $AVIM_*)`, invoke `Skill(engineering-principles)`, or scan `..` / `~/.claude/skills/`.
- Treat this session as **zero-history** and **strictly read-only** — never edit repository code or commit changes.
- **Read**: project truth docs (`README.md`, `spec.md`/`product.md`, `AGENTS.md`, `architecture.md`, `decisions/*.md`), current codebase, runnable tests, and Git state. Ignore scratch planning notes (`plan.md`, `roadmap.md`).
- **Exclude**: earlier `audit-round-*.md` reports, audit logs, or author self-explanations.
- Write the complete raw Markdown report to `$AVIM_AUDIT_PATH` (check once when saving) or a standalone report path, and print the exact file path so the user can open it directly.

## Mode (`[preset]` vs `[simple]`)

- **`[simple]` (Fast Audit)**: Single isolated **Auditor** runs a thorough whole-project blind audit (supports multi-round fresh-context re-audits). Do not spawn other Agents.
- **`[preset]` (Preset Multi-Role Audit)**: As lead **Auditor**, orchestrate bounded read-only evidence gathering via `$AGENT_BUFFER_CLI`, verify every returned claim directly against real files, deduplicate, and write ONE authoritative raw report.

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

- Always spawn audit helper passes in the background (**do NOT pass `--visible`** unless the user explicitly asks to open a split) — background passes automatically appear in the Agent Pane Group Winbar with live status indicators.
- **Auditor Verification Gate**: Never blindly copy helper findings into the final report — confirm each `file:line` claim yourself and drop false positives or pedantic nitpicks. Helpers never edit files or spawn sub-agents.

## Three Observation Layers

Leave clean areas empty — **never invent findings to pad sections**:

1. **Product Direction**: Positioning, boundaries, UX/DX coherence, and justified complexity.
2. **Architecture & Structure**: Deep vs shallow modules (apply the deletion test to pass-through wrappers), change locality, module boundaries, hidden coupling, and defensive patch bloat.
3. **Simplicity, Consistency & Implementation Quality**: Doc-vs-code Truth Loop, concrete bugs on realistic user paths, error paths, cross-platform behavior, and test coverage.

## Finding Contract

For each concrete finding, state:
- **Severity** (`high` / `medium` / `low`) and **location** (`file:line`)
- **Problem & project-level impact**
- **Concrete evidence** (observed code, probe, or executed test output — never speculation)
- **Recommended direction** and **benefits / costs / risks**

## Convergence & Fix Triage Footer

Close every report with:
- **High/Medium real defects**: count & summary (`0` if clean)
- **Remaining items**: low-ROI polish or formally settled trade-offs
- **Verified tests & gaps**: exact executed suites
- **Recommendation**: `[x] Rework` or `[x] Converged (ready for human approval)`
- **Triage reminder for fixer**: Bucket findings before coding — *(1) structural fix, (2) minimal local bugfix, (3) align docs/boundaries instead of heavy defensive bloat, (4) reject with evidence*.

## Rules

- Be rigorous, never pedantic (*never make the cure worse than the disease*).
- Respect settled trade-offs in `decisions/*.md` unless concrete new evidence invalidates them.
