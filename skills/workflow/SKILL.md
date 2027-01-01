---
name: workflow
description: Design and register a declarative User Workflow (workflow.json + SKILL.md) for agent-powers.nvim and link it across all detected CLI Agents.
---

# Guided User Workflow Authoring (`/workflow`)

You are helping the user design and register a clean, reusable **User Workflow** on top of `agent-powers.nvim` (compatible with aVim and standalone Neovim hosts).

## 1. Check Whether a Workflow Is Needed

Before creating a Workflow, briefly verify whether a plain Skill is simpler:
- **Plain Skill suffices**: a short one-off prompt with no dedicated layout, no `fresh = true` isolation, and no `preset` multi-Agent roles.
- **User Workflow adds value**: the user wants one-click launching in the Workflow list / Quick Open, `fresh = true` isolated context, `preset` / `simple` role modes, or a dedicated host layout (`agent` / `docs` / `tree`).

## 2. Clarify Requirements Concisely (One Round)

Ask or confirm only what is missing:
1. **Name & Label**: lowercase id (`^[a-z][a-z0-9_-]*$`, must NOT shadow reserved built-in workflows/skills: `sdd`, `audit`, `latchkey`, `wiki`, `workflow`, `engineering-principles`, `buffer`, or any installed host skill) and short display label.
2. **Goal & Inputs**: what problem it solves, what inputs/files it inspects, and what outputs it produces.
3. **Human Gates**: where the Agent must pause for human approval (keep Human-in-the-Loop).
4. **Execution Metadata**:
   - `role`: `"main"` (default) | `"worker"` | `"helper"` | `"auditor"` | `"wiki"`
   - `fresh`: `true` for unbiased isolated sessions (reviews/audits), else `false`
   - `supports_mode`: `true` if it benefits from both `preset` (multi-role team) and `simple` (solo), else `false`
   - `layout`: `"agent"` (Agent pane group) | `"docs"` (Agent + Live Docs preview, requires `docs` array) | `"tree"` (File Tree + Agent)

## 3. Resolve Target Directory (Neutral Canonical Source)

Determine `<USER_WORKFLOWS_DIR>` in this exact order:
1. `$AVIM_USER_WORKFLOWS_DIR` (exported automatically inside aVim sessions).
2. `$AVIM_ROOT/lua/user/workflows` (if `$AVIM_ROOT` is set).
3. `stdpath("config")/agent-powers/workflows` (standalone Neovim default: `~/.config/nvim/agent-powers/workflows` on Linux/macOS, `%LOCALAPPDATA%\nvim\agent-powers\workflows` on Windows; ask once if unsure).

**Hard Rules**:
- NEVER edit built-in skills (`sdd`, `audit`, `latchkey`, `wiki`, `workflow`, `engineering-principles`) or core plugin source.
- NEVER build custom DAGs, state machines, or layout DSLs — methodology stays in concise Markdown.
- NEVER auto-assign keymaps (tell the user they can bind one later via `/avim` or personal Neovim config).

## 4. Write Files & Link Across All CLIs

Create `<USER_WORKFLOWS_DIR>/<name>/`:

1. **`workflow.json`** (strict machine-validated metadata — only the 7 keys `label`, optional `description`, `role`, `fresh`, `supports_mode`, `layout`, and optional relative-path `docs` are allowed; unknown keys are rejected):
   ```json
   {
     "label": "Release Check",
     "description": "Pre-release changelog, version, and regression check",
     "role": "main",
     "fresh": false,
     "supports_mode": false,
     "layout": "agent"
   }
   ```
   *(Add `"docs": ["CHANGELOG.md", "README.md"]` only when `"layout": "docs"`.)*

2. **`SKILL.md`**: concise frontmatter (`name`, `description`) + clear step-by-step instructions scaled to the task's actual complexity (add `references/` only when genuinely needed).

3. **Link & Verify**:
   - Link the new skill across every detected CLI so switching CLIs never loses the workflow:
     - Inside aVim: run `nvim --headless -u NONE -l "$AVIM_ROOT/scripts/install-skills.lua"` (or advise `:AgentPowersLinkSkills`).
     - Validate if inside aVim: run `nvim --headless -u NONE -l "$AVIM_ROOT/scripts/verify-user.lua"`.
   - Report created file paths, linked CLI targets, and how to launch the new workflow (Workflow list, `:AgentPowersLaunch <name>`, or `<leader><space>` Quick Open).
