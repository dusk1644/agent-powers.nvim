-- Public facade for agent-powers.nvim.
-- Native CLI Skill Workflow Toolkit (SDD, Fresh-Context Audit, Git-Backed LLM Wiki)
-- built strictly on top of agent-buffer.nvim's public API.

local commands = require("agent-powers.commands")
local config = require("agent-powers.config")
local launcher = require("agent-powers.launcher")
local skills = require("agent-powers.skills")

local M = {}

local function notify(msg, level)
  vim.notify("agent-powers: " .. msg, level or vim.log.levels.INFO)
end

---List available built-in native-Skill workflows with metadata.
---@return { name: string, label: string, skill: string, role: string, fresh: boolean, supports_mode: boolean, description: string }[]
function M.workflows()
  local out = {}
  for _, name in ipairs(config.list_workflows()) do
    local wf = config.get_workflow(name)
    if wf then
      out[#out + 1] = wf
    end
  end
  return out
end

local function prune_vim_nil(tbl)
  for k, v in pairs(tbl) do
    if v == vim.NIL then
      tbl[k] = nil
    elseif type(v) == "table" then
      prune_vim_nil(v)
    end
  end
end

---Inspect or update runtime workflow options (e.g. `roles`, `mode`, `profile`, `role_notes`, `audit_storage`).
---Pass `vim.NIL` for any key inside `patch` (such as `roles.auditor = vim.NIL`) to clear a previously set value.
---@param patch? table
---@return table
function M.configure(patch)
  if type(patch) == "table" then
    config.options = vim.tbl_deep_extend("force", config.options, patch)
    prune_vim_nil(config.options)
  end
  return vim.deepcopy(config.options)
end

---Open the 3-pane floating Workflow Role Composer (`SDD`, `Audit` & `Wiki`, configuration only).
---@param opts? { on_change?: fun(kind: string, key: string, value: any), on_prepare?: fun(wf: string, mode: string), root?: string, workflow?: string }
---@return integer bufnr, integer winid
function M.presets_panel(opts)
  opts = vim.tbl_extend("force", {}, opts or {}, { api = M })
  return require("agent-powers.presets_ui").open(opts)
end

---Launch a workflow (`sdd` | `audit` | `wiki`) using its shortest CLI-native Skill invocation.
---@param workflow "sdd"|"audit"|"wiki"
---@param opts? { root?: string, mode?: "simple"|"preset", profile?: string, roles?: table, cli?: string, args?: string, fresh?: boolean, reuse?: boolean, submit?: boolean, dry_run?: boolean, win?: integer }
---@return integer|nil bufnr, string|nil err, table|nil plan
function M.launch(workflow, opts)
  return launcher.launch(workflow, opts)
end

M.format_invoke = launcher.format_invoke
M.effective_mode = launcher.effective_mode

---Sync bundled SKILL.md files to CLI Agent skill directories safely.
---@param opts? { scope?: string, target_dirs?: string[], project_root?: string, force?: boolean, include_runtime?: boolean }
---@return table
function M.sync_skills(opts)
  local res = skills.sync(opts)
  if type(res.failed) == "table" and #res.failed > 0 then
    notify(
      ("synced %d file(s), failed to write %d file(s): %s"):format(
        res.copied,
        #res.failed,
        table.concat(res.failed, ", ")
      ),
      vim.log.levels.ERROR
    )
  elseif #res.conflicts > 0 then
    notify(
      ("synced %d file(s), skipped %d modified conflict(s) (use :AgentPowersSyncSkills! to backup & overwrite): %s"):format(
        res.copied,
        #res.conflicts,
        table.concat(res.conflicts, ", ")
      ),
      vim.log.levels.WARN
    )
  else
    notify(("synced %d skill file(s) (%d already up to date)"):format(res.copied, res.skipped))
  end
  return res
end

---Link bundled SKILL.md directories via live Junctions (Windows) / Symlinks (POSIX)
---so editing the canonical SKILL.md updates every CLI Agent immediately.
---@param opts? { scope?: string, target_dirs?: string[], project_root?: string, force?: boolean, include_runtime?: boolean }
---@return table
function M.link_skills(opts)
  local res = skills.link(opts)
  if type(res.failed) == "table" and #res.failed > 0 then
    notify(
      ("linked %d skill(s), failed to write %d file(s): %s"):format(
        res.linked,
        #res.failed,
        table.concat(res.failed, ", ")
      ),
      vim.log.levels.ERROR
    )
  elseif #res.conflicts > 0 then
    notify(
      ("linked %d skill(s), skipped %d conflict(s) (use :AgentPowersLinkSkills! to backup & link): %s"):format(
        res.linked,
        #res.conflicts,
        table.concat(res.conflicts, ", ")
      ),
      vim.log.levels.WARN
    )
  else
    notify(("linked %d skill dir(s) (%d already linked%s)"):format(
      res.linked,
      res.skipped,
      res.fallback_copied > 0 and (", " .. res.fallback_copied .. " copied fallback") or ""
    ))
  end
  return res
end

function M.setup(opts)
  config.setup(opts)
  commands.wire(M)
end

return M
