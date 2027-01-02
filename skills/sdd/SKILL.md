---
name: sdd
description: Spec-Driven Collaborative Engineering (/sdd). Multi-Agent preset orchestration via agent-buffer (Main planner + Worker executor + Helper researcher + Auditor gatekeeper) converging into spec.md, AGENTS.md, and README.md.
---

# Spec-Driven Collaborative Engineering (`/sdd`)

## Turn-1 Speed Contract

- **Reply immediately on Turn 1** (0–1 lightweight read strictly inside `cwd`).
- **NEVER** run `Bash(echo $AVIM_*)`, invoke `Skill(engineering-principles)`, or scan `..` / `~/.claude/skills/`.
- If `cwd` is empty, skip file scanning and respond right away.

## Team Roles & Boundaries

- **`main` (`$AVIM_ROLE_MAIN`) — Planner & Orchestrator**: Leads discussion, synthesizes trade-offs, owns formal truth docs (`spec.md`, `AGENTS.md`, `README.md`), and dispatches the team.
- **`worker` (`$AVIM_ROLE_WORKER`) — Executor**: Primary code builder once `spec.md` is approved (or focused technical spike on request). **Single-writer rule**: never let `main` and `worker` edit the same source files concurrently.
- **`helper` (`$AVIM_ROLE_HELPER`) — Read-Only Assistant**: Codebase search, dependency checks, docs/web lookup with `file:line` or source citations. Strictly read-only.
- **`auditor` (`$AVIM_ROLE_AUDITOR`) — Quality Gatekeeper**: Independent-context challenger during design and blind quality verifier after implementation. Strictly read-only.

## Mode (`[preset]` vs `[simple]`)

- **`[preset]` (or omitted)**: Multi-Agent orchestration — `main` dispatches `helper`, `auditor`, and (after spec approval) `worker` via `$AGENT_BUFFER_CLI`. Explicit user intent in chat always wins.
- **`[simple]`**: Fast solo SDD — work directly with the user without spawning other Agents.

## Multi-Agent Preset Orchestration (`$AGENT_BUFFER_CLI`)

Every spawned Agent automatically starts in a **fresh isolated session** (even on a single-CLI machine). Always strip `spawned ` from stdout (`T="${T#spawned }"`) and never write the literal `--match` token inside the prompt text:

```sh
# 1. Helper — read-only codebase / docs / external research
HLP="${AVIM_ROLE_HELPER:-${AGENT_BUFFER_PROFILE:-claude}}"
T1=$("$AGENT_BUFFER_CLI" spawn "$HLP" "Strictly READ-ONLY Helper. Do not edit files or spawn agents. Research: <focused question>. Cite file:line or sources. On your final line, output the word HELPER and the word READY joined by an underscore.")
T1="${T1#spawned }"
"$AGENT_BUFFER_CLI" wait "$T1" --match "HELPER_READY" --timeout 180000
"$AGENT_BUFFER_CLI" read "$T1" --lines 80

# 2. Auditor — independent design challenge (pass ONLY goal + spec draft, NEVER your reasoning chain)
AUD="${AVIM_ROLE_AUDITOR:-${AGENT_BUFFER_PROFILE:-claude}}"
T2=$("$AGENT_BUFFER_CLI" spawn "$AUD" "Strictly READ-ONLY Auditor. Do not edit files or spawn agents. Critique this proposal independently — find blind spots, contradictions, over-engineering, and simpler alternatives. On your final line, output the word AUDITOR and the word READY joined by an underscore.

<goal + spec draft>")
T2="${T2#spawned }"
"$AGENT_BUFFER_CLI" wait "$T2" --match "AUDITOR_READY" --timeout 180000
"$AGENT_BUFFER_CLI" read "$T2" --lines 80
```

### Post-Approval Execution Handoff (`Worker` → `Auditor`)

Once the human approves `spec.md` and asks you in chat to implement:
- In **`[preset]`** mode (when `$AVIM_ROLE_WORKER` is set and differs from `main`, or when delegating heavy coding), dispatch **`worker`** as the sole code writer, then optionally run a fresh read-only **`auditor`** check before reporting back:

```sh
# 3. Worker — sole code writer implementing approved spec.md
WRK="${AVIM_ROLE_WORKER:-${AGENT_BUFFER_PROFILE:-claude}}"
TW=$("$AGENT_BUFFER_CLI" spawn "$WRK" "You are the Worker executor. Read spec.md and AGENTS.md in cwd, implement the approved scope cleanly, run the verification commands, and report changed files + exact test outputs. Do not spawn sub-agents. On your final line, output the word WORKER and the word READY joined by an underscore.")
TW="${TW#spawned }"
"$AGENT_BUFFER_CLI" wait "$TW" --match "WORKER_READY" --timeout 600000
"$AGENT_BUFFER_CLI" read "$TW" --lines 100
```

- Always spawn helpers/workers in the background (**do NOT pass `--visible`** unless the user explicitly asks to open a split) — hidden background Agents stay inspectable via `$AGENT_BUFFER_CLI read` and any host UI that tracks them.
- Keep every role bounded (1 focused round per step, zero recursive spawning, zero endless auto-chat; pass explicit scope — changed files/diff + target risk areas — to post-implementation `auditor` runs instead of unscoped whole-repo sweeps, cap audit-fix cycles at **3 rounds max** with progressively narrowed diff scope, and stop for human decision once `high = 0`, new regressions = `0`, and core-path `medium = 0`, or when the Round 3 cap / recurring-module circuit breaker trips; hand visual/interactive UX feel to live human testing).

## Clarify → Specify → Confirm

1. **Clarify**: Never ask the human facts you can verify in `cwd` (or via `helper`). Resolve key decision branches 2–3 questions at a time, always stating your recommended choice so the user can steer quickly (skip ceremony for tiny tasks).
2. **Research & Challenge** *(`[preset]`)*: Dispatch `helper` for missing facts and `auditor` for independent critique; synthesize consensus, disagreements, and **rejected alternatives (and why)**.
3. **Write Truth Docs** in `cwd` (live-reloaded in Neovim via native `autoread`; do **not** edit production code until the user approves):
   - **`spec.md`**: Goal & Non-Goals · Requirements & Verifiable Acceptance Criteria · Architecture, Affected Files & Rejected Alternatives · Vertical-Slice Implementation Checklist (each slice independently runnable & verifiable) & Verification Commands.
   - **`AGENTS.md`**: Module boundaries, layering contracts, conventions, plus two permanent coding rules: *(a) sweep the whole repo for stale callers after any rename/move/removal and keep code/docs/tests aligned; (b) never make the cure worse than the disease — triage audit findings pragmatically instead of piling on defensive bloat, touch only what is broken during bugfixes (never bundle speculative micro-optimizations or drive-by refactors without a real bottleneck), and if the same feature/module keeps surfacing defects across consecutive audit rounds, stop patching and ask the human to simplify, redesign, or cut it*.
   - **`README.md`** *(only when `cwd/.git` exists)*: Real user-facing behavior and usage.
   - **`decisions/*.md`** *(optional)*: Settled architectural trade-offs.
4. **Confirm**: Stop after writing truth docs and ask the user to review before coding starts.
