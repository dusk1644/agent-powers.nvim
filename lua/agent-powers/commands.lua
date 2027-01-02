-- User commands for agent-powers.nvim's native-Skill workflow surface.

local config = require("agent-powers.config")
local state = require("agent-powers.state")

local M = {}

local wired = false

local SKILL_SCOPES = { "detected", "all", "agents", "claude", "gemini", "project" }

local function filter_prefix(items, lead)
  if type(lead) ~= "string" or lead == "" then
    return items
  end
  local out = {}
  for _, item in ipairs(items) do
    if vim.startswith(item, lead) then
      out[#out + 1] = item
    end
  end
  return out
end

---Wire `:AgentPowers*` user commands once per session.
---@param api table Public `agent-powers` module table
function M.wire(api)
  if wired then
    return
  end
  wired = true

  vim.api.nvim_create_user_command("AgentPowersPresets", function()
    api.presets_panel()
  end, { desc = "Open agent-powers 3-pane Workflow Role Composer (SDD, Audit, Wiki & User Workflows)" })

  vim.api.nvim_create_user_command("AgentPowersLaunch", function(cmd_opts)
    local parts = vim.split(vim.trim(cmd_opts.args or ""), "%s+", { trimempty = true })
    local wf = parts[1] or "sdd"
    local def = config.get_workflow(wf)
    local mode = nil
    local arg_start = 2
    if (not def or def.supports_mode ~= false) and (parts[2] == "simple" or parts[2] == "preset") then
      mode = parts[2]
      arg_start = 3
    end
    local rest = arg_start <= #parts and table.concat(parts, " ", arg_start) or nil
    api.launch(wf, { mode = mode, args = rest })
  end, {
    nargs = "+",
    complete = function(arg_lead, cmdline)
      local parts = vim.split(vim.trim(cmdline), "%s+", { trimempty = true })
      if #parts <= 1 or (#parts == 2 and arg_lead ~= "") then
        return filter_prefix(config.list_workflows(), arg_lead)
      elseif #parts == 2 or (#parts == 3 and arg_lead ~= "") then
        local wf = parts[2]
        local def = wf and config.get_workflow(wf) or nil
        if not def or def.supports_mode ~= false then
          return filter_prefix({ "preset", "simple" }, arg_lead)
        end
      end
      return {}
    end,
    desc = "Launch workflow via native Skill invocation (:AgentPowersLaunch <workflow> [mode] [args])",
  })

  vim.api.nvim_create_user_command("AgentPowersWatch", function(cmd_opts)
    local arg = vim.trim(cmd_opts.args or "")
    local policy = arg ~= "" and arg or nil
    api.watch(vim.api.nvim_get_current_buf(), { policy = policy, toggle = policy == nil })
  end, {
    nargs = "?",
    complete = function(arg_lead)
      return filter_prefix(vim.deepcopy(config.WATCH_POLICIES), arg_lead)
    end,
    desc = "Toggle 1-to-1 background dialog Watch for current Agent (:AgentPowersWatch [auto|allow_all])",
  })

  vim.api.nvim_create_user_command("AgentPowersLinkSkills", function(cmd_opts)
    local raw = vim.trim(cmd_opts.args or "")
    local scope = raw ~= "" and raw or "detected"
    api.link_skills({ scope = scope, project_root = state.project_root(), force = cmd_opts.bang })
  end, {
    bang = true,
    nargs = "?",
    complete = function(arg_lead)
      return filter_prefix(SKILL_SCOPES, arg_lead)
    end,
    desc = "Live-link bundled skills via Junction/Symlink (! = backup & replace existing)",
  })

  vim.api.nvim_create_user_command("AgentPowersSyncSkills", function(cmd_opts)
    local raw = vim.trim(cmd_opts.args or "")
    local scope = raw ~= "" and raw or "detected"
    api.sync_skills({ scope = scope, project_root = state.project_root(), force = cmd_opts.bang })
  end, {
    bang = true,
    nargs = "?",
    complete = function(arg_lead)
      return filter_prefix(SKILL_SCOPES, arg_lead)
    end,
    desc = "Copy-sync bundled skills (! = backup & overwrite modified)",
  })
end

return M
