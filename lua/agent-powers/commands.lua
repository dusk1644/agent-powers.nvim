-- User commands for agent-powers.nvim's native-Skill workflow surface.

local config = require("agent-powers.config")
local state = require("agent-powers.state")

local M = {}

local wired = false

local SKILL_SCOPES = { "detected", "all", "agents", "claude", "gemini", "project" }

---Wire `:AgentPowers*` user commands once per session.
---@param api table Public `agent-powers` module table
function M.wire(api)
  if wired then
    return
  end
  wired = true

  vim.api.nvim_create_user_command("AgentPowersPresets", function()
    api.presets_panel()
  end, { desc = "Open agent-powers 3-pane Workflow Role Composer (SDD, Audit & Wiki)" })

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
        return config.list_workflows()
      elseif #parts == 2 or (#parts == 3 and arg_lead ~= "") then
        return { "preset", "simple" }
      end
      return {}
    end,
    desc = "Launch workflow via native Skill invocation (:AgentPowersLaunch <workflow> [preset|simple] [args])",
  })

  vim.api.nvim_create_user_command("AgentPowersLinkSkills", function(cmd_opts)
    local scope = cmd_opts.args ~= "" and cmd_opts.args or "detected"
    api.link_skills({ scope = scope, project_root = state.project_root(), force = cmd_opts.bang })
  end, {
    bang = true,
    nargs = "?",
    complete = function()
      return SKILL_SCOPES
    end,
    desc = "Live-link bundled skills via Junction/Symlink (! = backup & replace existing)",
  })

  vim.api.nvim_create_user_command("AgentPowersSyncSkills", function(cmd_opts)
    local scope = cmd_opts.args ~= "" and cmd_opts.args or "detected"
    api.sync_skills({ scope = scope, project_root = state.project_root(), force = cmd_opts.bang })
  end, {
    bang = true,
    nargs = "?",
    complete = function()
      return SKILL_SCOPES
    end,
    desc = "Copy-sync bundled skills (! = backup & overwrite modified)",
  })
end

return M
