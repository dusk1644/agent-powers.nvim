local config = require("agent-powers.config")
local state = require("agent-powers.state")

local M = {}

local wired = false

---Wire runtime exit/buffer autocmds and `:AgentPowers*` user commands once per session.
---All workflow state transitions are delegated straight to `agent-powers` (`api`) as the single state writer.
---@param api table Public `agent-powers` module table
function M.wire(api)
  if wired then
    return
  end
  wired = true

  local group = vim.api.nvim_create_augroup("agent_powers_runtime", { clear = true })
  vim.api.nvim_create_autocmd("User", {
    group = group,
    pattern = "AgentBufferExit",
    callback = function(ev)
      local data = ev.data or {}
      if data.bufnr then
        api.on_agent_exit(data.bufnr, data.exit_code)
      end
    end,
  })

  vim.api.nvim_create_autocmd({ "BufWipeout", "BufDelete" }, {
    group = group,
    callback = function(ev)
      if ev.buf then
        api.on_agent_closed(ev.buf)
      end
    end,
  })

  vim.api.nvim_create_user_command("AgentPowersStart", function(cmd_opts)
    if cmd_opts.bang then
      api.pick_and_start({ goal = cmd_opts.args, open_panel = true })
      return
    end
    local goal = cmd_opts.args
    if goal == "" then
      vim.ui.input({ prompt = "Workflow goal: " }, function(input)
        if input == nil then
          return
        end
        api.start(input, { open_panel = true })
      end)
      return
    end
    api.start(goal, { open_panel = true })
  end, { bang = true, nargs = "?", desc = "Start Spec & Audit workflow (! = pick preset/custom workflow)" })

  vim.api.nvim_create_user_command("AgentPowersWorkflow", function(cmd_opts)
    local raw = vim.trim(cmd_opts.args or "")
    if raw == "" then
      api.pick_and_start({ open_panel = true })
      return
    end
    local wf_name, goal = raw:match("^(%S+)%s+(.+)$")
    wf_name = wf_name or raw
    local wf, wf_err = config.get_workflow(wf_name)
    if not wf then
      vim.notify("agent-powers: " .. tostring(wf_err), vim.log.levels.ERROR)
      return
    end
    if goal and goal ~= "" then
      api.start(goal, { workflow = wf_name, open_panel = true })
      return
    end
    vim.ui.input({ prompt = ("Workflow [%s] goal: "):format(wf_name) }, function(input)
      if input ~= nil then
        api.start(input, { workflow = wf_name, open_panel = true })
      end
    end)
  end, {
    nargs = "*",
    complete = function(arg_lead, cmdline)
      local parts = vim.split(vim.trim(cmdline), "%s+", { trimempty = true })
      if #parts <= 1 or (#parts == 2 and arg_lead ~= "") then
        return config.list_workflows()
      end
      return {}
    end,
    desc = "Pick or start a named linear workflow preset/template ([name] [goal])",
  })

  vim.api.nvim_create_user_command("AgentPowersStatus", function()
    api.status_panel()
  end, { desc = "Open agent-powers Spec & Audit workflow board" })

  vim.api.nvim_create_user_command("AgentPowersRun", function(cmd_opts)
    api.run_stage(nil, { retry = cmd_opts.bang })
  end, {
    bang = true,
    nargs = 0,
    desc = "Run (! = retry) the current workflow stage",
  })

  vim.api.nvim_create_user_command("AgentPowersAudit", function(cmd_opts)
    local angle = vim.trim(cmd_opts.args or "")
    api.audit_round({ angle = angle ~= "" and angle or nil })
  end, {
    nargs = "?",
    complete = function()
      local keys = vim.tbl_keys(config.AUDIT_ANGLES)
      table.sort(keys)
      return keys
    end,
    desc = "Launch a new Fresh-Context Full Project Audit round (optional focus angle)",
  })

  vim.api.nvim_create_user_command("AgentPowersRework", function(cmd_opts)
    api.rework({ auto_run = cmd_opts.bang })
  end, {
    bang = true,
    desc = "Return from audit stage to implement/fix findings (! = launch Agent immediately)",
  })

  vim.api.nvim_create_user_command("AgentPowersMarkReady", function(cmd_opts)
    local note = vim.trim(cmd_opts.args or "")
    api.mark_ready({ force = cmd_opts.bang, note = note ~= "" and note or nil })
  end, { bang = true, nargs = "?", desc = "Mark current running stage awaiting human approval (! = force override with audit record)" })

  vim.api.nvim_create_user_command("AgentPowersApprove", function(cmd_opts)
    api.approve({ auto_run = cmd_opts.bang })
  end, { bang = true, desc = "Approve current human gate (! = also launch next stage)" })

  vim.api.nvim_create_user_command("AgentPowersResume", function()
    api.resume()
  end, { desc = "Resume a paused workflow" })

  vim.api.nvim_create_user_command("AgentPowersFocus", function(cmd_opts)
    api.focus(cmd_opts.args ~= "" and cmd_opts.args or nil)
  end, {
    nargs = "?",
    complete = function()
      return config.stage_names(state.get())
    end,
    desc = "Focus the Agent buffer for a workflow stage",
  })

  vim.api.nvim_create_user_command("AgentPowersStop", function(cmd_opts)
    api.stop({ abort = cmd_opts.bang })
  end, { bang = true, desc = "Pause (! = abort) workflow for human takeover" })

  vim.api.nvim_create_user_command("AgentPowersSyncSkills", function(cmd_opts)
    local scope = cmd_opts.args ~= "" and cmd_opts.args or "all"
    api.sync_skills({ scope = scope, project_root = state.project_root(), force = cmd_opts.bang })
  end, {
    bang = true,
    nargs = "?",
    complete = function()
      return { "all", "agents", "claude", "project" }
    end,
    desc = "Sync built-in agent-powers skills (! = backup & overwrite modified)",
  })
end

return M
