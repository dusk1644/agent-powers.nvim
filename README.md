# agent-powers.nvim

A lightweight, fixed multi-agent workflow plugin for Neovim **0.13+**, built on top of
[agent-buffer.nvim](https://github.com/pyman666/agent-buffer.nvim).

Instead of a complex generic DAG workflow engine, `agent-powers.nvim` focuses on one clear,
human-in-the-loop software engineering loop:

```text
Plan  →  Implement  →  Cross-Review  →  Verify (Test / UAT)
```

## Design Principles

- **100% Runtime reuse** — All CLI Agent processes, Terminal Buffers, and RPC messaging stay in `agent-buffer.nvim`.
- **Role ↔ Profile decoupling** — Map `planner`, `coder`, `reviewer`, and `tester` to any CLI Agent profile; when multiple CLI Agents are installed, `reviewer` automatically prefers a different profile from `coder` for independent cross-review.
- **Human-in-the-Loop gates** — Every stage writes plain Markdown artifacts (`plan.md`, `review.md`, `uat.md`) that you edit directly with native Vim keybindings and explicitly approve before advancing.
- **Safe takeover** — Unexpected Agent exits flag the stage for human attention rather than blindly pushing forward.
- **Built-in Skills** — Ships four lifecycle skills (`agent-powers-plan`, `agent-powers-implement`, `agent-powers-review`, `agent-powers-verify`) with one-command sync (`:AgentPowersSyncSkills`).

## Installation (lazy.nvim)

```lua
{
  "pyman666/agent-powers.nvim",
  dependencies = { "pyman666/agent-buffer.nvim" },
  opts = {
    roles = {
      planner = nil,  -- defaults to agent-buffer default_profile
      coder = nil,
      reviewer = nil, -- auto-picks another runnable profile when available
      tester = nil,
    },
  },
}
```

## Commands

| Command | Behavior |
|---|---|
| `:AgentPowersStart [goal]` | Start a workflow for the current project and open the status panel |
| `:AgentPowersStatus` | Open the visual workflow status board |
| `:AgentPowersRun[!] [stage]` | Run current stage (`!` restarts a running stage) |
| `:AgentPowersMarkReady` | Mark the active stage ready to enter the human approval gate |
| `:AgentPowersApprove[!]` | Approve the current human gate (`!` also launches the next stage) |
| `:AgentPowersFocus [stage]` | Focus the Agent buffer for the given (or current) stage |
| `:AgentPowersStop[!]` | Pause (`!` abort) the workflow for human takeover |
| `:AgentPowersResume` | Resume a paused workflow |
| `:AgentPowersSyncSkills[!] [scope]` | Sync built-in skills (`all`, `agents`, `claude`, `project`; `!` backs up & overwrites conflicts) |
| `:checkhealth agent-powers` | Verify runtime, role resolution, synced skills, and active runs |

## License

MIT
