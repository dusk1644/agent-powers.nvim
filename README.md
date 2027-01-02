# agent-powers.nvim

**Native CLI Skill workflows for Neovim 0.13+ — built-in SDD, Fresh-Context Audit, Git-Backed LLM Wiki, and 1-to-1 Dialog Watch.**

Built strictly on top of [agent-buffer.nvim](https://github.com/dusk1644/agent-buffer.nvim).

> **Specify deeply. Implement continuously. Audit independently.**

[简体中文](./README.zh-CN.md)

---

**`agent-powers.nvim`** packages battle-tested engineering methodology as short-name CLI Agent **Skills** (`sdd`, `audit`, `wiki`, `workflow`, `engineering-principles`) paired with a lightweight Neovim launcher, declarative User Workflows (`workflow.json` + `SKILL.md`), a 3-pane floating Role Composer, 1-to-1 per-Agent dialog Watch (`:AgentPowersWatch`), and physical fresh-context isolation via `agent-buffer.nvim`.

- **Host launches cleanly; Skills carry the methodology; the CLI Agent does the work.**
- **Human-in-the-loop by default**: `:AgentPowersLaunch` always prefills the shortest native Skill invocation (`/sdd [preset] `, `$audit [simple] `, `/wiki `) with `submit = false` so you inspect or refine the request before pressing Enter, and the skills stop at truth docs / findings / approval redlines for human review.

## Built-in Native-Skill Workflows

| Workflow | Invocation | Modes | Context & Isolation Model | Designed For |
|---|---|---|---|---|
| **`sdd`** *(default)* | `/sdd [preset\|simple]` (`$sdd` on Codex) | `preset` (4-role team via `$AGENT_BUFFER_CLI`) / `simple` (solo) | Continuous `main` session + optional spawned `worker`/`helper`/`auditor` | End-to-end feature delivery & architectural refactors |
| **`audit`** | `/audit [preset\|simple]` (`$audit` on Codex) | `preset` (Auditor + Helper cross-check) / `simple` (solo) | Forced `fresh = true` isolated session, heterogeneous CLI when 2+ CLIs installed, state-isolated report (`AVIM_AUDIT_PATH`) | Whole-project blind audits & hardening |
| **`wiki`** | `/wiki` (`$wiki` on Codex) | Single continuous Agent | Immutable `raw/` → cross-linked `wiki/` + `INDEX.md` (silent idempotent auto-init on first use), Git history/diff for change tracking | Vim-as-Obsidian personal vaults & RAG-replacing project knowledge bases |

## Installation (lazy.nvim)

```lua
{
  "dusk1644/agent-powers.nvim",
  dependencies = { "dusk1644/agent-buffer.nvim" },
  opts = {
    default_workflow = "sdd",    -- "sdd" | "audit" | "wiki"
    mode = "preset",             -- "preset" (multi-role team) | "simple" (single Agent solo)
    profile = "collaborative",   -- "solo" | "collaborative" | "audit_focused"
    audit_storage = "state",     -- "state" (outside repo under stdpath("state")/agent-powers/audits/) or "project"
    watch = {
      watcher = nil,    -- background dialog Watcher CLI (nil -> roles.helper -> alternate runnable CLI)
      policy = "auto",  -- default policy: "auto" | "allow_all"
    },
    roles = {
      main = nil,    -- planner & orchestrator (defaults to agent-buffer default_profile)
      worker = nil,  -- primary executor & code builder
      helper = nil,  -- read-only assistant (codebase / docs / research)
      auditor = nil, -- independent blind auditor (auto-picks heterogeneous CLI)
      wiki = nil,    -- knowledge-vault curator (defaults to roles.main)
    },
    role_notes = {
      worker = "Execute & code",
      helper = "Search & assist",
      auditor = "Review & guard",
      wiki = "Wiki vault & sync",
    },
    user_workflows_dir = nil,    -- optional dir of <name>/workflow.json + SKILL.md (defaults to stdpath("config")/agent-powers/workflows)
    extra_skill_dirs = {},       -- optional extra parent dirs of <name>/SKILL.md to link alongside bundled skills
  },
}
```

## Speak New Workflows into Existence (`/workflow`)

Most multi-agent frameworks trap you in brittle YAML state machines or custom Python DAG boilerplate. **`agent-powers.nvim` keeps the host thin and lets your CLI Agent author new workflows in plain language via `/workflow`:**

- **Describe the routine, get a first-class workflow**: ask `/workflow` to build e.g. a release gate, migration checklist, or PR triage workflow — the Agent writes a clean 2-file bundle (`<name>/workflow.json` + `<name>/SKILL.md`) under `user_workflows_dir`.
- **Markdown carries the methodology; 7-key JSON handles host routing**: no DSL to learn — `workflow.json` only declares role, fresh-context isolation, mode toggle, and host layout (`agent` / `docs` / `tree`), with strict schema validation and reserved-name protection (`sdd`, `audit`, `wiki`, `workflow`, `engineering-principles`, `buffer`, and `extra_skill_dirs`).
- **Instant cross-CLI availability**: once created, the new workflow is live-linked across every detected CLI Agent and shows up immediately in `:AgentPowersLaunch`, `:AgentPowersPresets`, and host UIs like aVim.

| Key | Type | Default | Description |
|---|---|---|---|
| `label` *(required)* | `string` | — | Short display name |
| `description` | `string` | `"User workflow (<layout>)"` | Optional one-line summary |
| `role` | `string` | `"main"` | `"main"` \| `"worker"` \| `"helper"` \| `"auditor"` \| `"wiki"` |
| `fresh` | `boolean` | `false` | Launch in a fresh isolated session (`fresh = true`) |
| `supports_mode` | `boolean` | `false` | Enable `preset` / `simple` mode selection |
| `layout` | `string` | `"agent"` | Host layout hint: `"agent"` \| `"docs"` \| `"tree"` |
| `docs` | `string[]` | `nil` | Required non-empty list of project-relative paths when `layout == "docs"` |

Lua helper: `require("agent-powers").wiki_init({ root = ... })` deterministically scaffolds `raw/`, `wiki/`, `INDEX.md`, and initializes Git for a Wiki vault.

## Commands

| Command | Behavior |
|---|---|
| `:AgentPowersPresets` | Open the 3-pane floating Workflow Role Composer (`SDD`, `Audit`, `Wiki` & User Workflows: pick Workflow, Mode, assign CLI roles, edit role notes, `Prepare`) |
| `:AgentPowersLaunch <wf> [mode] [args]` | Prepare `sdd`, `audit`, `wiki`, or a User Workflow by prefilling the native CLI Skill invocation (`/sdd [preset] `, `/audit [simple] `, `/wiki `) without auto-submitting |
| `:AgentPowersWatch [auto\|allow_all]` | Toggle a 1-to-1 background Dialog Watcher bound strictly to the current running Agent buffer (auto-stops when the target Agent exits) |
| `:AgentPowersLinkSkills[!] [scope]` | Live-link bundled skills (`sdd`, `audit`, `wiki`, `workflow`, `engineering-principles`, `buffer`, plus any User Workflows) via Junction/Symlink (`detected` default, `all`, `agents`, `claude`, `gemini`, `project`; `!` backs up & replaces conflicts) |
| `:AgentPowersSyncSkills[!] [scope]` | Copy-sync bundled skills safely (`detected` default, `all`, `agents`, `claude`, `gemini`, `project`; `!` backs up & overwrites modified files) |
| `:checkhealth agent-powers` | Verify runtime, role resolution, heterogeneous auditor pairing, resume-flag hygiene, bundled skills, and audit storage |

---

## Core Engineering Principles

1. **Physical Fresh-Context Blind Audits (`Fresh Context ≠ Blind Context`)** — Every `/audit` launch forces `fresh = true` in `agent-buffer.nvim` (stripping session-resume flags via `ab.resume_flags`), prefers a heterogeneous CLI profile when 2+ CLIs are installed, and defaults report output (`AVIM_AUDIT_PATH`) outside the repository (`stdpath("state")/agent-powers/audits/<hash>/`) so prior rounds never anchor future blind audits.
2. **1-to-1 Policy-Gated Dialog Watch (`:AgentPowersWatch`)** — Blind `--dangerously-skip-permissions` flags trade away all safety, while project-wide auto-approval blurs which Agent you actually want supervised. `:AgentPowersWatch` (and `ap.watch(bufnr, { policy })`) pairs one explicitly chosen running Agent with a dedicated hidden background **Watcher** whose responsibility is strictly narrowed to that Agent's interactive permission / tool-approval dialogs (`wait "<target>" --stop-on-dialog`):
   - **Strict 1-to-1 Lifecycle & Zero Temp Files**: Each watched Agent owns at most one hidden Watcher (`visible = false`), automatically terminated when the target Agent exits. Watch activity prints concise `[watch] allowed once: ...` / `[watch] HOLD: ...` lines to the Watcher's own buffer (inspectable on demand) with zero temp files or exit dialogs.
   - **Heterogeneous Default & Explicit Policy**: When `watch.watcher` and `roles.helper` are unset, a runnable CLI distinct from the target Agent is auto-selected. Under `auto`, Watcher strictly picks **Allow once / Yes** (never permanent "Always allow" rules) and holds for human review on destructive redlines (`rm -rf`, `git push`, secrets, writes outside `cwd`, or ambiguous design forks). Under `allow_all`, Watcher approves all tool permission dialogs while still never replying to normal conversation prompts.
   - *Tip*: Assigning a CLI that runs shell commands without interactive tool prompts (e.g. `pi` on a fast model) as `watch.watcher` avoids nested approval dialogs and keeps dialog turnaround crisp.
3. **Battle-Tested Audit Craft (Scoped Audits, Layer Discipline & Dual Circuit Breakers)** — Good auditing is a craft accumulated through continuous real-world practice; claiming mastery of auditing from a single "iron law" is naive. Bundled `engineering-principles`, `sdd`, and `audit` skills encode hard-won lessons rather than slogans:
   - **Scoped by Default (`Fresh Context ≠ No-Scope Audit`)**: Isolate conversation bias, never audit goals or scope — default to diff/module-scoped audits for everyday iterations and reserve full-repo sweeps for milestone architectural checkups.
   - **Logic/Contracts vs Live UX Feel**: Use static audit and contract tests for business logic, state machines, boundaries, and mechanical UI invariants; leave visual aesthetics and interactive UX feel to live human testing and screenshots instead of burning tokens on text speculation.
   - **Disciplined Fixes & Dual Circuit Breakers**: Touch only what is broken (no speculative micro-optimizations or over-engineered defensive bloat), trigger a *module-level* circuit breaker when one feature keeps surfacing defects across rounds (simplify, redesign, or cut it), and enforce a *loop-level* 3-round diff-shrinking cap (`high = 0`, zero new regressions, zero core-path real `medium`, tests green) so audits never spin infinitely chasing an artificial "0 findings".
4. **Zero Runtime Reimplementation & CLI-Agnostic Skill Metadata** — All CLI Agent processes, Terminal Buffers, `skill_prefix` / `skill_dir` metadata, and inter-agent RPC (`$AGENT_BUFFER_CLI`) live strictly in `agent-buffer.nvim` via its public API.
5. **Standardized Skill Env Contract** — Native Skill launches export `AVIM_AGENT_ROLE`, `AVIM_WORKFLOW`, `AVIM_WORKFLOW_MODE`, `AVIM_PROFILE`, `AVIM_ROLE_{MAIN,WORKER,HELPER,AUDITOR,WIKI}`, `AVIM_USER_WORKFLOWS_DIR`, and `AVIM_AUDIT_PATH` (for `/audit`); 1-to-1 Watch exports `AVIM_AGENT_ROLE=watcher` and `AVIM_WATCH_{TARGET,POLICY}`; hosts like aVim additionally export `AVIM_ROLES_FILE` via `agent-buffer.set_env` (skills fall back gracefully to `AGENT_BUFFER_PROFILE` when running standalone).

## License

MIT
