local config = require("agent-powers.config")
local runtime = require("agent-powers.runtime")
local skills = require("agent-powers.skills")
local state = require("agent-powers.state")

local M = {}

local wired = false

local ARTIFACT_TEMPLATES = {
  plan = {
    "# Plan",
    "",
    "## Goal",
    "",
    "- ",
    "",
    "## Context & Baseline",
    "",
    "- ",
    "",
    "## Steps",
    "",
    "- [ ] ",
    "",
    "## Verification Criteria",
    "",
    "- ",
  },
  review = {
    "# Cross-Review",
    "",
    "## Findings",
    "",
    "- ",
    "",
    "## Human Disposition",
    "",
    "- [ ] Approved / Changes requested",
  },
  uat = {
    "# UAT & Verification",
    "",
    "## Automated Tests",
    "",
    "- [ ] ",
    "",
    "## Manual Acceptance Checklist",
    "",
    "- [ ] ",
  },
}

local function notify(msg, level)
  vim.notify("agent-powers: " .. msg, level or vim.log.levels.INFO)
end

---Resolve the artifact file path for a workflow stage.
---@param stage string
---@param root? string
---@return string
function M.artifact_path(stage, root)
  root = root or state.project_root()
  local arts = config.options.artifacts
  if stage == "review" then
    return root .. "/" .. arts.review
  elseif stage == "verify" then
    return root .. "/" .. arts.uat
  end
  return root .. "/" .. arts.plan
end

local function ensure_artifact(stage, root, goal)
  local path = M.artifact_path(stage, root)
  if vim.fn.filereadable(path) == 1 then
    return path
  end
  local key = (stage == "review" and "review") or (stage == "verify" and "uat") or "plan"
  local lines = vim.deepcopy(ARTIFACT_TEMPLATES[key])
  if key == "plan" and goal and goal ~= "" then
    lines[5] = "- " .. goal
  end
  pcall(vim.fn.writefile, lines, path)
  return path
end

---Build a concise stage prompt referencing the plain Markdown artifacts.
---@param run table
---@param stage string
---@return string
function M.stage_prompt(run, stage)
  local plan_file = M.artifact_path("plan", run.root)
  local review_file = M.artifact_path("review", run.root)
  local uat_file = M.artifact_path("verify", run.root)

  if stage == "plan" then
    return (
      "You are the Planner Agent for this repository (%s).\n"
      .. "Goal: %s\n"
      .. "Explore the codebase (including cold-start baseline if needed) and write a clear, actionable plan into `%s`.\n"
      .. "Stop after updating `%s` and wait for human review before any code edits."
    ):format(run.root, run.goal ~= "" and run.goal or "(clarify with user)", plan_file, plan_file)
  elseif stage == "implement" then
    return (
      "You are the Coder Agent.\n"
      .. "Implement the approved steps in `%s` cleanly and minimally.\n"
      .. "Report modified files and how to verify them when finished."
    ):format(plan_file)
  elseif stage == "review" then
    return (
      "You are the independent Cross-Review Agent.\n"
      .. "Inspect `git diff` against `%s`. Do not rubber-stamp changes.\n"
      .. "Write only concrete, actionable findings (bugs, regressions, edge cases, scope drift) into `%s`."
    ):format(plan_file, review_file)
  end

  return (
    "You are the Tester / Verification Agent.\n"
    .. "Based on `%s` and the current `git diff`, run relevant tests and update `%s` with automated results and a concise UAT checklist.\n"
    .. "Highlight any failures clearly so they can be fixed before final approval."
  ):format(plan_file, uat_file)
end

---Return the active/stored workflow run for a project root.
---@param root? string
---@return table|nil
function M.current(root)
  return state.get(root)
end

---Return a compact status summary string for statuslines / dashboards (or nil if none active).
---@param root? string
---@return string|nil
function M.summary(root)
  local run = state.get(root)
  if not run or run.status == "done" or run.status == "aborted" then
    return nil
  end
  local st = run.stages and run.stages[run.stage]
  local tag = (run.status == "paused" and "paused")
    or (st and st.status == "awaiting_approval" and "gate")
    or (st and st.status == "needs_attention" and "!")
    or (st and st.status)
    or run.status
  return ("%s [%s]"):format(run.stage, tag)
end

---Open the plain Markdown artifact for a stage in a native buffer.
---@param stage? string
---@param root? string
---@return integer bufnr
function M.open_artifact(stage, root)
  local run = state.get(root)
  stage = stage or (run and run.stage) or "plan"
  local path = ensure_artifact(stage, root or (run and run.root) or state.project_root(), run and run.goal)
  vim.cmd.edit(vim.fn.fnameescape(path))
  return vim.api.nvim_get_current_buf()
end

---Start a new fixed workflow (Plan -> Implement -> Cross-Review -> Verify) for the project.
---@param goal? string
---@param opts? { root?: string, launch?: boolean, open_panel?: boolean, dry_run?: boolean }
---@return table run
function M.start(goal, opts)
  opts = opts or {}
  local root = opts.root or state.project_root()
  local run = state.create_run(root, goal or "")
  ensure_artifact("plan", root, run.goal)
  state.save(run)

  if opts.launch ~= false then
    M.run_stage("plan", { root = root, dry_run = opts.dry_run })
  end
  if opts.open_panel then
    require("agent-powers.ui").open(root)
  end
  return run
end

---Resume a paused workflow explicitly (never auto-reactivates done or aborted runs).
---@param opts? { root?: string }
---@return table|nil run, string|nil err
function M.resume(opts)
  opts = opts or {}
  local run = state.get(opts.root)
  if not run then
    local msg = "no workflow run found for current project"
    notify(msg, vim.log.levels.WARN)
    return nil, msg
  end
  if run.status ~= "paused" then
    local msg = ("cannot resume workflow in status '%s' (only paused runs can be resumed)"):format(run.status)
    notify(msg, vim.log.levels.WARN)
    return nil, msg
  end
  run.status = "active"
  state.save(run)
  notify("workflow resumed at stage '" .. run.stage .. "'")
  return run, nil
end

local function stage_index(stage)
  for i, s in ipairs(config.STAGES) do
    if s == stage then
      return i
    end
  end
  return nil
end

---Run or retry the current active stage in a workflow.
---Enforces:
---  1. Rejects terminal (done/aborted) and paused runs
---  2. Strictly enforces stage == run.stage and all preceding stages == approved (no skipping gates!)
---  3. Rejects duplicate spawn while stage is already running unless retry=true (which stops old job first)
---@param stage? string
---@param opts? { root?: string, profile?: string, dry_run?: boolean, retry?: boolean }
---@return boolean ok, string|nil err
function M.run_stage(stage, opts)
  opts = opts or {}
  local root = opts.root or state.project_root()
  local run = state.get(root)
  if not run then
    local msg = "no workflow run found for current project (run :AgentPowersStart first)"
    notify(msg, vim.log.levels.WARN)
    return false, msg
  end

  if run.status == "done" or run.status == "aborted" then
    local msg = ("workflow is in terminal status '%s'; start a new run with :AgentPowersStart"):format(run.status)
    notify(msg, vim.log.levels.WARN)
    return false, msg
  end
  if run.status == "paused" then
    local msg = "workflow is paused — call :AgentPowersResume before running a stage"
    notify(msg, vim.log.levels.WARN)
    return false, msg
  end

  stage = (stage and stage ~= "") and stage or run.stage
  local target_idx = stage_index(stage)
  if not target_idx then
    local msg = "invalid stage: " .. tostring(stage) .. " (expected plan/implement/review/verify)"
    notify(msg, vim.log.levels.ERROR)
    return false, msg
  end

  -- Enforce strict stage order: cannot jump ahead of run.stage or skip unapproved predecessors
  if stage ~= run.stage then
    local msg = ("stage order violation: current stage is '%s', cannot jump directly to '%s'"):format(run.stage, stage)
    notify(msg, vim.log.levels.WARN)
    return false, msg
  end
  for i = 1, target_idx - 1 do
    local prev_stage = config.STAGES[i]
    local prev_st = run.stages[prev_stage]
    if not prev_st or prev_st.status ~= "approved" then
      local msg = ("gate violation: predecessor stage '%s' is '%s' (must be 'approved' before '%s')"):format(
        prev_stage,
        tostring(prev_st and prev_st.status),
        stage
      )
      notify(msg, vim.log.levels.WARN)
      return false, msg
    end
  end

  local st = run.stages[stage]
  if st.status == "running" then
    if not opts.retry then
      local msg = ("stage '%s' is already running (pass retry=true or :AgentPowersRun! to restart it)"):format(stage)
      notify(msg, vim.log.levels.WARN)
      return false, msg
    end
    -- Explicit retry: stop old running process before spawning a replacement
    if st.bufnr then
      runtime.stop(st.bufnr)
      st.bufnr = nil
    end
  elseif (st.status == "approved" or st.status == "awaiting_approval") and not opts.retry then
    local msg = ("stage '%s' is already '%s' (pass retry=true or approve the gate instead)"):format(stage, st.status)
    notify(msg, vim.log.levels.WARN)
    return false, msg
  end

  local role = config.STAGE_ROLE[stage]
  local coder_profile = run.stages.implement and run.stages.implement.profile
  local profile, prof_note
  if opts.profile then
    profile = opts.profile
  else
    profile, prof_note = runtime.resolve_profile(role, stage == "review" and coder_profile or nil)
  end

  if not profile and not opts.dry_run then
    st.status = "needs_attention"
    st.note = prof_note or "no runnable CLI profile resolved"
    state.save(run)
    notify(("stage '%s' cannot start: %s"):format(stage, st.note), vim.log.levels.WARN)
    return false, st.note
  end

  if prof_note and profile then
    notify(prof_note, vim.log.levels.WARN)
  end

  ensure_artifact(stage, run.root, run.goal)

  run.stage = stage
  st.profile = profile
  st.started_at = os.time()
  st.finished_at = nil
  st.note = prof_note

  if opts.dry_run then
    st.status = "running"
    state.save(run)
    return true, nil
  end

  local prompt = M.stage_prompt(run, stage)
  local bufnr, err = runtime.launch_stage_agent({
    profile = profile,
    cwd = run.root,
    prompt = prompt,
    run_id = run.id,
    stage = stage,
  })

  if not bufnr then
    st.status = "needs_attention"
    st.note = err
    state.save(run)
    notify(("stage '%s' could not start (%s) — human takeover ready"):format(stage, tostring(err)), vim.log.levels.WARN)
    return false, err
  end

  st.status = "running"
  st.bufnr = bufnr
  state.save(run)
  notify(("stage '%s' running with %s@%d"):format(stage, tostring(profile), bufnr))
  return true, nil
end

---Mark the current running (or needs_attention) stage ready for human approval gate.
---@param opts? { root?: string, note?: string }
---@return boolean ok, string|nil err
function M.mark_ready(opts)
  opts = opts or {}
  local run = state.get(opts.root)
  if not run or run.status ~= "active" then
    return false, "no active workflow run"
  end
  local st = run.stages[run.stage]
  if not st or (st.status ~= "running" and st.status ~= "needs_attention") then
    local msg = ("stage '%s' in status '%s' cannot transition to awaiting_approval"):format(
      run.stage,
      tostring(st and st.status)
    )
    notify(msg, vim.log.levels.WARN)
    return false, msg
  end
  st.status = "awaiting_approval"
  st.finished_at = os.time()
  st.note = opts.note
  state.save(run)
  return true, nil
end

---Human-in-the-loop gate: approve current stage and advance to the next stage.
---Strictly enforces run.status == "active" and stage.status == "awaiting_approval" when require_approval=true.
---@param opts? { root?: string, auto_run?: boolean, dry_run?: boolean, force?: boolean }
---@return table|nil run, string|nil err
function M.approve(opts)
  opts = opts or {}
  local root = opts.root or state.project_root()
  local run = state.get(root)
  if not run then
    local msg = "no workflow run found for current project"
    notify(msg, vim.log.levels.WARN)
    return nil, msg
  end
  if run.status ~= "active" then
    local msg = ("cannot approve workflow in status '%s' (must be active)"):format(run.status)
    notify(msg, vim.log.levels.WARN)
    return nil, msg
  end

  local cur = run.stage
  local st = run.stages[cur]
  if config.options.require_approval and not opts.force then
    if not st or st.status ~= "awaiting_approval" then
      local msg = ("gate blocked: stage '%s' is '%s' (must be 'awaiting_approval' before approval; run :AgentPowersMarkReady or wait for stage completion)"):format(
        cur,
        tostring(st and st.status)
      )
      notify(msg, vim.log.levels.WARN)
      return nil, msg
    end
  end

  st.status = "approved"
  st.finished_at = os.time()

  local nxt = config.next_stage(cur)
  if nxt == "done" then
    run.status = "done"
    state.save(run)
    notify("workflow completed: all 4 stages approved!")
    return run, nil
  end

  run.stage = nxt
  run.status = "active"
  state.save(run)
  notify(("stage '%s' approved -> next stage: '%s'"):format(cur, nxt))

  if opts.auto_run then
    M.run_stage(nxt, { root = root, dry_run = opts.dry_run })
  end
  return run, nil
end

---Pause or abort the active workflow for human takeover (never auto-kills user's buffers).
---@param opts? { root?: string, abort?: boolean }
---@return table|nil run, string|nil err
function M.stop(opts)
  opts = opts or {}
  local run = state.get(opts.root)
  if not run then
    notify("no active workflow to stop", vim.log.levels.INFO)
    return nil, "no workflow"
  end
  if run.status == "done" or run.status == "aborted" then
    local msg = "workflow is already " .. run.status
    notify(msg, vim.log.levels.INFO)
    return nil, msg
  end
  run.status = opts.abort and "aborted" or "paused"
  state.save(run)
  notify("workflow " .. run.status .. " — human takeover active")
  return run, nil
end

---Focus the Agent buffer associated with a stage (default: current stage).
---@param stage? string
---@param root? string
---@return boolean
function M.focus(stage, root)
  local run = state.get(root)
  if not run then
    notify("no workflow run found for current project", vim.log.levels.WARN)
    return false
  end
  stage = stage or run.stage
  local st = run.stages and run.stages[stage]
  if not st or not st.bufnr or not runtime.focus(st.bufnr) then
    notify(("no live agent buffer for stage '%s' (run :AgentPowersRun %s)"):format(stage, stage), vim.log.levels.INFO)
    return false
  end
  return true
end

---Open the visual Workflow status panel.
---@param root? string
---@return integer bufnr
function M.status_panel(root)
  return require("agent-powers.ui").open(root)
end

---Sync built-in SKILL.md files to CLI Agent skill directories safely.
---@param opts? { scope?: string, target_dirs?: string[], project_root?: string, force?: boolean }
---@return table
function M.sync_skills(opts)
  local res = skills.sync(opts)
  if #res.conflicts > 0 then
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

local function wire_events_and_commands()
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
      if not data.bufnr then
        return
      end
      local run, stage_name = state.find_by_bufnr(data.bufnr)
      if not run or not stage_name then
        return
      end
      local st = run.stages[stage_name]
      if not st or st.status ~= "running" then
        return
      end
      st.finished_at = os.time()
      if data.exit_code == 0 then
        st.status = "awaiting_approval"
        st.note = "agent exited cleanly — ready for human review"
        state.save(run)
        notify(("stage '%s' finished cleanly — review artifact and run :AgentPowersApprove"):format(stage_name))
      else
        st.status = "needs_attention"
        st.note = "agent exited with code " .. tostring(data.exit_code)
        state.save(run)
        notify(
          ("stage '%s' exited with code %s — human takeover needed"):format(stage_name, tostring(data.exit_code)),
          vim.log.levels.WARN
        )
      end
    end,
  })

  vim.api.nvim_create_autocmd({ "BufWipeout", "BufDelete" }, {
    group = group,
    callback = function(ev)
      local run, stage_name = state.find_by_bufnr(ev.buf)
      if not run or not stage_name then
        return
      end
      local st = run.stages[stage_name]
      if not st or st.status ~= "running" then
        return
      end
      st.status = "needs_attention"
      st.finished_at = os.time()
      st.bufnr = nil
      st.note = "agent buffer was closed/wiped before completion — human takeover needed"
      state.save(run)
      notify(("stage '%s' agent buffer closed — flagged for human takeover"):format(stage_name), vim.log.levels.WARN)
    end,
  })

  vim.api.nvim_create_user_command("AgentPowersStart", function(cmd_opts)
    local goal = cmd_opts.args
    if goal == "" then
      vim.ui.input({ prompt = "Workflow goal: " }, function(input)
        if input == nil then
          return
        end
        M.start(input, { open_panel = true })
      end)
      return
    end
    M.start(goal, { open_panel = true })
  end, { nargs = "?", desc = "Start fixed Plan -> Implement -> Cross-Review -> Verify workflow" })

  vim.api.nvim_create_user_command("AgentPowersStatus", function()
    M.status_panel()
  end, { desc = "Open agent-powers visual workflow panel" })

  vim.api.nvim_create_user_command("AgentPowersRun", function(cmd_opts)
    M.run_stage(cmd_opts.args ~= "" and cmd_opts.args or nil, { retry = cmd_opts.bang })
  end, {
    bang = true,
    nargs = "?",
    complete = function()
      return config.STAGES
    end,
    desc = "Run (! = retry) a workflow stage",
  })

  vim.api.nvim_create_user_command("AgentPowersMarkReady", function()
    M.mark_ready()
  end, { desc = "Mark current running stage awaiting human approval" })

  vim.api.nvim_create_user_command("AgentPowersApprove", function(cmd_opts)
    M.approve({ auto_run = cmd_opts.bang })
  end, { bang = true, desc = "Approve current human gate (! = also launch next stage)" })

  vim.api.nvim_create_user_command("AgentPowersResume", function()
    M.resume()
  end, { desc = "Resume a paused workflow" })

  vim.api.nvim_create_user_command("AgentPowersFocus", function(cmd_opts)
    M.focus(cmd_opts.args ~= "" and cmd_opts.args or nil)
  end, {
    nargs = "?",
    complete = function()
      return config.STAGES
    end,
    desc = "Focus the Agent buffer for a workflow stage",
  })

  vim.api.nvim_create_user_command("AgentPowersStop", function(cmd_opts)
    M.stop({ abort = cmd_opts.bang })
  end, { bang = true, desc = "Pause (! = abort) workflow for human takeover" })

  vim.api.nvim_create_user_command("AgentPowersSyncSkills", function(cmd_opts)
    local scope = cmd_opts.args ~= "" and cmd_opts.args or "all"
    M.sync_skills({ scope = scope, project_root = state.project_root(), force = cmd_opts.bang })
  end, {
    bang = true,
    nargs = "?",
    complete = function()
      return { "all", "agents", "claude", "project" }
    end,
    desc = "Sync built-in agent-powers skills (! = backup & overwrite modified)",
  })
end

function M.setup(opts)
  config.setup(opts)
  wire_events_and_commands()
end

return M
