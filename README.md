# agent-powers.nvim

**Production-grade AI agent workflows for Neovim 0.13+ — with built-in SDD, Fresh-Context Audit, and LLM Wiki.**

Built on top of [agent-buffer.nvim](https://github.com/dusk1644/agent-buffer.nvim).

> **Specify deeply. Implement continuously. Audit independently.**

[简体中文](./README.zh-CN.md)

---

Most AI workflow tools try to be autonomous multi-agent DAG orchestrators — and quietly collapse in real codebases under context fragmentation, confirmation bias, audit contamination, and defensive code bloat.

**`agent-powers.nvim` takes the opposite bet.** Forged in real multi-round production engineering loops, it is a **verifiable, traceable, convergent Workflow Toolkit** that turns raw CLI coding Agents into a disciplined engineering quality loop — making Agent-written code and knowledge genuinely **easier to verify, review, and trust**.

## Production Engineering Doctrines Built Into the Core

Every mechanism in `agent-powers.nvim` exists because naive AI loops fail in predictable, measurable ways on real projects:

### 1. Green Tests Are Necessary — Never Sufficient
A refactoring pass can keep 100% of existing automated tests green while silently leaving stale cross-module callers, broken default/`nil`-argument fallbacks, or eroded architectural boundaries on real user paths.
- `agent-powers.nvim` separates **fast deterministic tests** (locking mechanical invariants in seconds) from **whole-project blind audits** (catching static-reasoning bugs, architectural drift, and doc-vs-code Product Truth gaps that unit tests structurally miss).

### 2. `Fresh Context ≠ Blind Context` — Physical Three-Tier Context Hygiene
Clearing chat history alone does **not** produce an unbiased audit. Autonomous CLI Agents aggressively inspect the workspace and will read old audit reports or tracking logs left in the repository, immediately anchoring on prior conclusions and inheriting earlier blind spots.

`agent-powers.nvim` enforces strict **Three-Tier Context Separation** by construction:

| Context Tier | Provided to Auditor? | Why |
|---|---|---|
| **Project Truth & Settled Decisions** (`README.md`, `spec.md`/`product.md`, `architecture.md`, `checklist.md`, `decisions/*.md`, `wiki/schema.md`) | **Yes** | Defines product intent, boundaries, and formally settled architectural trade-offs so blind rounds don't re-litigate closed decisions |
| **Current Code, Vault Files & Runnable Tests** | **Yes** | Objective ground truth and verifiable evidence |
| **Prior Audit Reports, Audit Logs & Cross-Session Memory** | **Physically Excluded** | Stored outside the repo by default (`audit_storage = "state"` under `stdpath("state")/agent-powers/audits/<hash>/`) and stripped from truth-doc discovery & Git snapshots |

### 3. One Continuous Implementation Agent > Fragmented Orchestrator Handoffs
Slicing implementation across Planner / Coder / Subagent hops destroys architectural coherence and creates telephone-game bugs.
- **Continuous `main` Agent**: `spec → implement → rework` (or `ingest → query → rework`) reuses the exact live terminal buffer via `agent-buffer.nvim` — zero copy-paste, zero context amnesia.
- **Physically Isolated `auditor` Agent**: Every `:AgentPowersAudit` (or `wiki` `lint`) spawns a brand-new, zero-history session — read-only by instruction and backed by automatic working-tree mutation detection (pair with your CLI's read-only permission mode when available) — automatically selecting a **heterogeneous CLI profile** (e.g. `claude` builds, `codex` audits) whenever 2+ CLIs are installed, breaking author confirmation bias.

### 4. Philosophy-Driven 4-Bucket Triage & Pragmatic Materiality (The Cure Must Not Be Worse Than the Disease)
Naive AI audit loops fail in a notorious real-world trap: an overzealous AI auditor hunts down hyper-obscure theoretical edge cases, and the implementer dutifully piles on heavy defensive machinery to plug them — **introducing far more code complexity and brand-new bug surface than the microscopic edge case ever posed**.
- **Pragmatic Materiality on Audit**: Auditors evaluate three layers — *Product Direction*, *Architecture & Structure*, and *Simplicity, Consistency & Implementation Quality* — leaving clean areas empty, explicitly banning hyper-obscure theoretical nitpicking whose defensive fix outweighs the real-world risk, and requiring concrete evidence, impact, and benefits/costs/risks for every finding.
- **4-Bucket Triage on Rework**: Before touching a line of code, the `main` Agent classifies every finding into one of four buckets:
  1. **Structural fix / simplification** (solve the root cause cleanly)
  2. **Minimal local bugfix** (fix real bugs on realistic user paths)
  3. **De-scope / align promise** (*Complexity Must Pay Rent* — make docs/contracts honest instead of piling on defensive code whose complexity and new bug surface outweigh the real risk)
  4. **Reject with proof** (false positive, theoretical over-engineering, or harms product differentiation — record lasting trade-offs in `decisions/*.md`)
- **Mandatory Pre-Gate Self-Audit**: Before handing off to a human gate, the `main` Agent audits its own `git diff` — running a repo-wide symbol sweep after any rename/move/removal, testing default/`nil`-argument fallback paths, and verifying Truth Loop across code, docs, and prompts.

### 5. Convergence Is an Engineering Decision, Not an Unattended Auto-Loop
"Zero High/Medium findings" is a strong signal, never a mathematical proof — models vary in severity calibration, and unattended auto-loops burn tokens oscillating between stylistic preferences.
- Every audit round is stamped with a **content-level Git working-tree snapshot**, tracks live elapsed runtime, and parses `## Convergence Assessment` tags (`[H/M:0 · converged]`) straight onto the visual status board (`:AgentPowersStatus`).
- **Evidence-Verified Human Gates**: `mark_ready` / `approve` reject untouched templates and zero-diff runs; any working-tree mutation during a read-only audit automatically demotes the stage to `needs_attention`; even explicit forced overrides (`:AgentPowersMarkReady! [note]`) leave a permanent, inspectable trail on the board. Humans own the final convergence call.

### 6. Beyond Code — Native Compounding LLM Wiki Without RAG Bloat
The exact same **Compile → Synthesize → Blind Audit** architecture solves knowledge management. Instead of brittle vector databases, MCP servers, or stateless chunk retrieval that forgets synthesis after every chat, the built-in `wiki` preset turns immutable `raw/` sources into a cross-linked Markdown `wiki/` routed by `wiki/index.md` and `wiki/log.md` — audited by a fresh-context blind `lint` Agent. Use it as a **Vim-as-Obsidian personal knowledge vault** or a **project/research knowledge base that replaces stateless RAG**.

---

## Built-in Production Workflows

| Preset | Linear Stage Chain | Context & Isolation Model | Designed For |
|---|---|---|---|
| **`sdd`** *(default)* | `spec` → `implement` → `audit` *(repeatable + rework loop)* | Continuous `main` for `spec`/`implement`/rework; isolated zero-history `auditor` per round | End-to-end feature delivery & architectural refactors |
| **`audit`** | `audit` → `fix` → `reaudit` *(repeatable + rework loop)* | Isolated blind `auditor` → continuous `main` triage & fix → fresh-context `reaudit` | Hardening existing codebases & deep architecture audits |
| **`wiki`** | `ingest` → `query` → `lint` *(repeatable + rework to `ingest`)* | Immutable `raw/` → two-step source-grounded `wiki/` (`sources/`, `entities/`, `concepts/`, `synthesis/`, `index.md`, `log.md`) → isolated blind read-only `lint` | Personal Vim-as-Obsidian vaults & RAG-replacing knowledge bases |
| **Custom** | Declarative `workflows = { ... }` | Any custom linear stage chain with per-stage `role`, `artifact`, `evidence`, `fresh_context`, and `rework_stage` | Team-specific release, migration, security, or research pipelines |

### Code Review vs Full Project Audit

| Dimension | Code Review (Editor / Diff UI) | Full Project Audit (`agent-powers.nvim`) |
|---|---|---|
| Focus | Local `git diff`, changed files, hunk sanity | Whole project: **Product Direction → Architecture & Structure → Implementation Quality** |
| Context | Human architect checking recent changes | Independent **fresh-context** read-only Agent with zero prior history |
| Output | Quick accept / stage / revert / comment to Agent | Snapshot-stamped `audit-round-N.md` with evidence, impact, benefits, costs, and risks |

## Engineering Foundations

- **100% Runtime Reuse** — All CLI Agent processes, Terminal Buffers, profile metadata, and RPC messaging stay in `agent-buffer.nvim` via its public API.
- **Zero Git UI / Diff Engine Bloat** — Computes only bounded, read-only working-tree snapshots (asynchronously on `AgentBufferExit`, with short timeouts on launch/gates) for audit provenance and change detection. Snapshots are derived from Git: in non-Git projects no snapshot is recorded (`nogit`) and change detection is skipped rather than faked; untracked-file content hashing is capped at the first 20 files, and diff input at 1 MiB.
- **Session Honesty & Hygiene Checks** — `:checkhealth agent-powers` and audit launch detect session-resume flags (`-c` / `--continue` / `resume`) on auditor profiles and warn immediately so blind rounds stay truly clean.
- **Atomic, Repo-Clean State** — Per-project state lives strictly under `stdpath("state")/agent-powers/runs/<hash>.json` (atomic temp+rename writes, optimistic revision checks that reject stale writes from another Neovim instance, corruption backup, live-PID crash reconciliation) and audit reports default to `stdpath("state")/agent-powers/audits/<hash>/`, so no internal state or audit reports are written into your Git repository by default (only intentional stage deliverables such as `spec.md` or `wiki/`, or opt-in `audit_storage = "project"`, write inside the repo).
- **Four Built-in Methodology Skills** — Ships `agent-powers-spec`, `agent-powers-implement`, `agent-powers-audit`, and `agent-powers-wiki` with conflict-safe sync (`:AgentPowersSyncSkills`).

## Installation (lazy.nvim)

```lua
{
  "dusk1644/agent-powers.nvim",
  dependencies = { "dusk1644/agent-buffer.nvim" },
  opts = {
    default_workflow = "sdd", -- "sdd", "audit", "wiki", or any custom workflow name
    default_audit_angle = "full", -- "full" (blind whole-project audit; optional targeted angles also supported)
    audit_storage = "state", -- "state" (isolated outside repo under stdpath("state")/agent-powers/audits/) or "project"
    -- Optional plain Markdown artifact paths:
    -- artifacts = { spec = "spec.md", audit = "audit-round-{round}.md", wiki_log = "wiki/log.md", wiki_index = "wiki/index.md" },
    -- Optional explicit list of project truth docs (nil = auto-discover Markdown docs in root, .avim/, decisions/, .avim/decisions/):
    -- docs = { "README.md", "spec.md", "AGENTS.md", "checklist.md" },
    -- Optional exclusions & bounds for auto-discovery:
    -- exclude_docs = {},
    -- max_docs = 20,
    -- max_doc_bytes = 65536,
    -- Optional project north-star brief injected into every blind full-audit round:
    -- audit_brief = "Prioritize elegance, simplicity, and architectural restraint. Be objective and critical.",
    roles = {
      main = nil,    -- defaults to agent-buffer default_profile
      auditor = nil, -- auto-picks another runnable CLI profile when available
    },
    -- Optional declarative custom linear workflows:
    workflows = {
      -- bugfix = {
      --   description = "Reproduce -> Fix -> Blind Full Audit",
      --   stages = {
      --     { name = "reproduce", role = "main", artifact = "repro.md" },
      --     { name = "fix", role = "main", artifact = "repro.md" },
      --     { name = "audit", role = "auditor", artifact_key = "audit", avoid_role = "main", fresh_context = true, repeatable = true, rework_stage = "fix" },
      --   },
      -- },
    },
  },
}
```

## Commands

| Command | Behavior |
|---|---|
| `:AgentPowersStart[!] [goal]` | Start the default `sdd` workflow (`!` opens the workflow picker) |
| `:AgentPowersWorkflow [name] [goal]` | Pick or launch `sdd`, `audit`, `wiki`, or any custom linear workflow |
| `:AgentPowersStatus` | Open the visual workflow board (stages, live elapsed timers, audit history & convergence tags) |
| `:AgentPowersRun[!]` | Run current stage (`!` restarts a running stage in a fresh buffer) |
| `:AgentPowersAudit [angle]` | Launch a new **Fresh-Context Audit** round (`audit-round-N.md`) with optional focus angle |
| `:AgentPowersRework[!]` | Send audit/lint findings back to `implement`/`fix`/`ingest` (`!` launches Agent immediately) |
| `:AgentPowersMarkReady[!] [note]` | Verify stage evidence and open the human gate (`!` records an explicit forced override on the board) |
| `:AgentPowersApprove[!]` | Approve the current human gate (`!` also launches the next stage) |
| `:AgentPowersFocus [stage]` | Focus the Agent buffer for the given (or current) stage |
| `:AgentPowersStop[!]` | Pause (`!` abort) the workflow for human takeover |
| `:AgentPowersResume` | Resume a paused workflow |
| `:AgentPowersSyncSkills[!] [scope]` | Sync built-in skills (`all`, `agents`, `claude`, `project`; `!` backs up & overwrites conflicts) |
| `:checkhealth agent-powers` | Verify runtime, role resolution, resume-flag hygiene, synced skills, and active runs |

## License

MIT
