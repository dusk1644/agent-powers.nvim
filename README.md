# agent-powers.nvim

**Native CLI Skill workflows for Neovim 0.13+ — built-in SDD, Fresh-Context Audit, Latchkey Relay, and Git-Backed LLM Wiki.**

Built strictly on top of [agent-buffer.nvim](https://github.com/dusk1644/agent-buffer.nvim).

> **Specify deeply. Implement continuously. Audit independently.**

[简体中文](./README.zh-CN.md)

---

**`agent-powers.nvim`** packages battle-tested engineering methodology as short-name CLI Agent **Skills** (`sdd`, `audit`, `latchkey`, `wiki`, `workflow`, `engineering-principles`) paired with a lightweight Neovim launcher, declarative User Workflows (`workflow.json` + `SKILL.md`), a 3-pane floating Role Composer, and physical fresh-context isolation via `agent-buffer.nvim`.

- **Host launches cleanly; Skills carry the methodology; the CLI Agent does the work.**
- **Human-in-the-loop by default**: `:AgentPowersLaunch` always prefills the shortest native Skill invocation (`/sdd [preset] `, `$audit [simple] `, `/latchkey [auto] `, `/wiki `) with `submit = false` so you inspect or refine the request before pressing Enter, and the skills stop at truth docs / findings / approval redlines for human review.

## Built-in Native-Skill Workflows

| Workflow | Invocation | Modes / Policy | Context & Isolation Model | Designed For |
|---|---|---|---|---|
| **`sdd`** *(default)* | `/sdd [preset\|simple]` (`$sdd` on Codex) | `preset` (4-role team via `$AGENT_BUFFER_CLI`) / `simple` (solo) | Continuous `main` session + optional spawned `worker`/`helper`/`auditor` | End-to-end feature delivery & architectural refactors |
| **`audit`** | `/audit [preset\|simple]` (`$audit` on Codex) | `preset` (Auditor + Helper cross-check) / `simple` (solo) | Forced `fresh = true` isolated session, heterogeneous CLI when 2+ CLIs installed, state-isolated report (`AVIM_AUDIT_PATH`) | Whole-project blind audits & hardening |
| **`latchkey`** | `/latchkey [auto\|allow_all\|conservative]` (`$latchkey` on Codex) | Policy: `auto` *(default)* / `allow_all` / `conservative` | On-duty `watcher` supervises `doer` (defaults to `helper` + `main`), step verification + dialog approval + state-isolated handoff log (`AVIM_LATCHKEY_LOG`) | Unattended multi-step relay & AFK dialog supervision |
| **`wiki`** | `/wiki` (`$wiki` on Codex) | Single continuous Agent | Immutable `raw/` → cross-linked `wiki/` + `INDEX.md`, using Git history/diff for change tracking | Vim-as-Obsidian personal vaults & RAG-replacing project knowledge bases |

## Installation (lazy.nvim)

```lua
{
  "dusk1644/agent-powers.nvim",
  dependencies = { "dusk1644/agent-buffer.nvim" },
  opts = {
    default_workflow = "sdd",    -- "sdd" | "audit" | "latchkey" | "wiki"
    mode = "preset",             -- "preset" (multi-role team) | "simple" (single Agent solo)
    profile = "collaborative",   -- "solo" | "collaborative" | "audit_focused"
    audit_storage = "state",     -- "state" (outside repo under stdpath("state")/agent-powers/audits/) or "project"
    latchkey = {
      doer = nil,       -- executor CLI profile (nil -> falls back to roles.main)
      watcher = nil,    -- on-duty supervisor CLI profile (nil -> falls back to roles.helper)
      policy = "auto",  -- "auto" | "allow_all" | "conservative"
      max_steps = 10,
    },
    roles = {
      main = nil,    -- planner & orchestrator (defaults to agent-buffer default_profile)
      worker = nil,  -- primary executor & code builder
      helper = nil,  -- read-only assistant (codebase / docs / research)
      auditor = nil, -- independent blind auditor (auto-picks heterogeneous CLI)
    },
    role_notes = {
      worker = "Execute & code",
      helper = "Search & assist",
      auditor = "Review & guard",
    },
    user_workflows_dir = nil,    -- optional dir of <name>/workflow.json + SKILL.md (defaults to stdpath("config")/agent-powers/workflows)
    extra_skill_dirs = {},       -- optional extra parent dirs of <name>/SKILL.md to link alongside bundled skills
  },
}
```

## Declarative User Workflows (`workflow.json` + `SKILL.md`)

Place `<name>/workflow.json` + `<name>/SKILL.md` under `user_workflows_dir` (or author interactively via `/workflow`). Allowed `workflow.json` keys (unknown keys are rejected; reserved names `sdd`, `audit`, `latchkey`, `wiki`, `workflow`, `engineering-principles`, `buffer`, and skills in `extra_skill_dirs` cannot be shadowed):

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
| `:AgentPowersPresets` | Open the 3-pane floating Workflow Role Composer (`SDD`, `Audit`, `Latchkey` & `Wiki`: pick Workflow, Mode/Policy, assign CLI roles, edit role notes, `Prepare`) |
| `:AgentPowersLaunch <wf> [mode\|policy] [args]` | Prepare `sdd`, `audit`, `latchkey`, or `wiki` by prefilling the native CLI Skill invocation (`/sdd [preset] `, `/audit [simple] `, `/latchkey [auto] `, `/wiki `) without auto-submitting |
| `:AgentPowersLinkSkills[!] [scope]` | Live-link bundled skills (`sdd`, `audit`, `latchkey`, `wiki`, `workflow`, `engineering-principles`, `buffer`, plus any User Workflows) via Junction/Symlink (`detected` default, `all`, `agents`, `claude`, `gemini`, `project`; `!` backs up & replaces conflicts) |
| `:AgentPowersSyncSkills[!] [scope]` | Copy-sync bundled skills safely (`detected` default, `all`, `agents`, `claude`, `gemini`, `project`; `!` backs up & overwrites modified files) |
| `:checkhealth agent-powers` | Verify runtime, role resolution, heterogeneous auditor pairing, resume-flag hygiene, bundled skills, and audit storage |

---

## Core Engineering Principles

1. **Physical Fresh-Context Blind Audits (`Fresh Context ≠ Blind Context`)** — Every `/audit` launch forces `fresh = true` in `agent-buffer.nvim` (stripping session-resume flags like `-c` / `--continue` / `resume`), prefers a heterogeneous CLI profile when 2+ CLIs are installed, and defaults report output (`AVIM_AUDIT_PATH`) outside the repository (`stdpath("state")/agent-powers/audits/<hash>/`) so prior rounds never anchor future blind audits.
2. **Pragmatic Materiality & 4-Bucket Triage** — Bundled `engineering-principles`, `sdd`, and `audit` skills enforce concrete evidence-backed findings on real user paths and prohibit over-engineered defensive code whose maintenance cost outweighs the real risk.
3. **Zero Runtime Reimplementation** — All CLI Agent processes, Terminal Buffers, profile metadata, and inter-agent RPC (`$AGENT_BUFFER_CLI`) live strictly in `agent-buffer.nvim` via its public API.
4. **Standardized Skill Env Contract** — Native Skill launches export `AVIM_AGENT_ROLE`, `AVIM_WORKFLOW`, `AVIM_WORKFLOW_MODE`, `AVIM_PROFILE`, and `AVIM_AUDIT_PATH` (for `/audit`); hosts like aVim additionally export `AVIM_ROLES_FILE` and `AVIM_ROLE_{MAIN,WORKER,HELPER,AUDITOR}` via `agent-buffer.set_env` (skills fall back gracefully to `AGENT_BUFFER_PROFILE` when running standalone).

## License

MIT
