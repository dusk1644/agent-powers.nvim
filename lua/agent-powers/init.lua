local config = require("agent-powers.config")
local runtime = require("agent-powers.runtime")
local skills = require("agent-powers.skills")
local state = require("agent-powers.state")

local M = {}

local wired = false

local ARTIFACT_TEMPLATES = {
  spec = {
    "# Specification",
    "",
    "## Why & Goal",
    "",
    "- ",
    "",
    "## Non-Goals & Boundaries",
    "",
    "- ",
    "",
    "## Requirements & Acceptance Criteria",
    "",
    "- [ ] ",
    "",
    "## Technical Plan & Affected Files",
    "",
    "- ",
    "",
    "## Verification Commands",
    "",
    "- ",
  },
  audit = {
    "# Fresh-Context Audit",
    "",
    "## Snapshot & Scope",
    "",
    "- Round: ",
    "- Snapshot: ",
    "- Focus: ",
    "- Auditor: ",
    "",
    "## Findings (Evidence Required)",
    "",
    "<!-- For each real issue, record severity, category, file:line, evidence, spec_ref, and suggested_fix. -->",
    "- ",
    "",
    "## Convergence Assessment",
    "",
    "- Converged (no new high/medium findings): no",
    "- Remaining test gaps: ",
    "- Human disposition: [ ] Fix & Re-audit  [ ] Approved",
  },
}

local function notify(msg, level)
  vim.notify("agent-powers: " .. msg, level or vim.log.levels.INFO)
end

---List available linear workflow presets and custom workflows with metadata.
---@return { name: string, description: string, stages: string[] }[]
function M.workflows()
  local out = {}
  for _, name in ipairs(config.list_workflows()) do
    local wf = config.get_workflow(name)
    if wf then
      out[#out + 1] = {
        name = wf.name,
        description = wf.description,
        stages = config.stage_names(wf.name),
      }
    end
  end
  return out
end

---Resolve the artifact file path for a workflow stage (and optional audit round).
---@param stage string
---@param root? string
---@param run? table
---@param round? integer
---@return string
function M.artifact_path(stage, root, run, round)
  root = root or (run and run.root) or state.project_root()
  run = run or state.get(root)
  local def = config.stage_def(run, stage)
  local st = run and run.stages and run.stages[stage]
  local rnum = round or (st and st.round and st.round > 0 and st.round) or 1
  local fname = config.artifact_filename(def, stage, rnum)
  return root .. "/" .. fname
end

local function ensure_artifact(stage, root, goal, run, meta)
  meta = meta or {}
  local path = M.artifact_path(stage, root, run, meta.round)
  if vim.fn.filereadable(path) == 1 then
    return path
  end
  local def = config.stage_def(run, stage)
  local tpl_key = (def and def.artifact_key)
    or ((stage == "audit" or stage == "reaudit") and "audit")
    or (stage == "spec" and "spec")
    or nil

  local lines
  if tpl_key == "spec" then
    lines = vim.deepcopy(ARTIFACT_TEMPLATES.spec)
    if goal and goal ~= "" then
      lines[5] = "- " .. goal
    end
  elseif tpl_key == "audit" then
    local rnum = math.max(1, tonumber(meta.round) or 1)
    lines = vim.deepcopy(ARTIFACT_TEMPLATES.audit)
    lines[1] = ("# Fresh-Context Audit — Round %d"):format(rnum)
    lines[5] = "- Round: " .. tostring(rnum)
    lines[6] = "- Snapshot: " .. tostring(meta.snapshot or "(pending)")
    lines[7] = "- Focus: " .. tostring(meta.angle or config.options.default_audit_angle or "all")
    lines[8] = "- Auditor: " .. tostring(meta.profile or "auto")
  else
    local title = stage:sub(1, 1):upper() .. stage:sub(2)
    lines = {
      "# " .. title,
      "",
      "## Goal",
      "",
      "- " .. ((goal and goal ~= "") and goal or ""),
      "",
      "## Output",
      "",
      "- ",
    }
  end
  local parent = vim.fs.dirname(path)
  if parent and parent ~= "" and vim.fn.isdirectory(parent) == 0 then
    pcall(vim.fn.mkdir, parent, "p")
  end
  pcall(vim.fn.writefile, lines, path)
  return path
end

local function previous_artifact(run, stage)
  local defs = config.resolve_stages(run)
  for i, d in ipairs(defs) do
    if d.name == stage and i > 1 then
      return M.artifact_path(defs[i - 1].name, run.root, run)
    end
  end
  return M.artifact_path(stage, run.root, run)
end

local function latest_audit_artifact(run)
  if type(run.audit_rounds) == "table" and #run.audit_rounds > 0 then
    local last = run.audit_rounds[#run.audit_rounds]
    if last and type(last.artifact) == "string" and last.artifact ~= "" then
      return last.artifact
    end
  end
  return "none"
end

---Build a concise stage prompt purely from the declarative stage definition (string template or function).
---@param run table
---@param stage string
---@return string
function M.stage_prompt(run, stage)
  local def = config.stage_def(run, stage)
  local st = run.stages and run.stages[stage] or {}
  local round = (st.round and st.round > 0) and st.round or 1
  local artifact = M.artifact_path(stage, run.root, run, round)
  local prev_artifact = previous_artifact(run, stage)
  local goal_text = run.goal ~= "" and run.goal or "(clarify with user)"
  local angle = st.angle or config.options.default_audit_angle or "all"
  local angle_desc = config.AUDIT_ANGLES[angle] or angle

  local ctx = {
    root = run.root,
    goal = goal_text,
    stage = stage,
    role = (def and def.role) or "main",
    workflow = run.workflow or "sdd",
    artifact = artifact,
    prev_artifact = prev_artifact,
    feedback_artifact = latest_audit_artifact(run),
    round = round,
    snapshot = st.snapshot or "working-tree",
    angle = angle,
    angle_desc = angle_desc,
  }

  if def and def.prompt then
    if type(def.prompt) == "function" then
      local ok, rendered = pcall(def.prompt, run, ctx)
      if ok and type(rendered) == "string" and rendered ~= "" then
        return rendered
      end
    elseif type(def.prompt) == "string" and def.prompt ~= "" then
      return (def.prompt:gsub("{([%w_]+)}", function(k)
        return tostring(ctx[k] or ("{" .. k .. "}"))
      end))
    end
  end

  return (
    "You are the %s Agent running stage '%s' of workflow '%s' in `%s`.\n"
    .. "Goal: %s\n"
    .. "Reference `%s` and write your stage output into `%s`."
  ):format(ctx.role, stage, ctx.workflow, run.root, goal_text, prev_artifact, artifact)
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
  local def = config.stage_def(run, run.stage)
  local tag = (run.status == "paused" and "paused")
    or (st and st.status == "awaiting_approval" and "gate")
    or (st and st.status == "needs_attention" and "!")
    or (st and st.status)
    or run.status
  local stage_label = run.stage
  if def and def.fresh_context and st and (st.round or 0) > 0 then
    stage_label = ("%s#%d"):format(run.stage, st.round)
  end
  if run.workflow and run.workflow ~= (config.options.default_workflow or "sdd") then
    return ("%s:%s [%s]"):format(run.workflow, stage_label, tag)
  end
  return ("%s [%s]"):format(stage_label, tag)
end

---Open the plain Markdown artifact for a stage in a native buffer.
---@param stage? string
---@param root? string
---@param round? integer
---@return integer bufnr
function M.open_artifact(stage, root, round)
  local run = state.get(root)
  stage = stage or (run and run.stage) or "spec"
  local st = run and run.stages and run.stages[stage]
  local rnum = round or (st and st.round and st.round > 0 and st.round) or 1
  local path = ensure_artifact(stage, root or (run and run.root) or state.project_root(), run and run.goal, run, {
    round = rnum,
    snapshot = st and st.snapshot or nil,
    angle = st and st.angle or nil,
    profile = st and st.profile or nil,
  })
  vim.cmd.edit(vim.fn.fnameescape(path))
  return vim.api.nvim_get_current_buf()
end

---Start a new workflow (default: `sdd`, or `audit` / any custom linear workflow via `opts.workflow`).
---@param goal? string
---@param opts? { root?: string, workflow?: string, launch?: boolean, open_panel?: boolean, dry_run?: boolean }
---@return table|nil run, string|nil err
function M.start(goal, opts)
  opts = opts or {}
  local root = opts.root or state.project_root()

  -- Validate requested workflow BEFORE touching or stopping any running Agent from the current run
  local wf, wf_err = config.get_workflow(opts.workflow)
  if not wf then
    notify(tostring(wf_err), vim.log.levels.ERROR)
    return nil, wf_err
  end

  -- Stop any live running stage buffers from the previous run before superseding & archiving it
  local prev = state.get(root)
  if prev and (prev.status == "active" or prev.status == "paused") and type(prev.stages) == "table" then
    for _, st in pairs(prev.stages) do
      if st.status == "running" and st.bufnr then
        runtime.stop(st.bufnr)
        st.bufnr = nil
      end
    end
  end

  local run, err = state.create_run(root, goal or "", wf.name)
  if not run then
    notify(tostring(err), vim.log.levels.ERROR)
    return nil, err
  end
  local first_def = config.stage_def(run, run.stage)
  if not (first_def and first_def.fresh_context) then
    ensure_artifact(run.stage, root, run.goal, run)
  end
  state.save(run)

  if opts.launch ~= false then
    M.run_stage(run.stage, { root = root, dry_run = opts.dry_run })
  end
  if opts.open_panel then
    require("agent-powers.ui").open(root)
  end
  return run, nil
end

---Interactive picker to choose a workflow preset/custom template and start a run.
---@param opts? { root?: string, goal?: string, open_panel?: boolean }
function M.pick_and_start(opts)
  opts = opts or {}
  local list = M.workflows()
  vim.ui.select(list, {
    prompt = "Select workflow:",
    format_item = function(wf)
      local chain = table.concat(wf.stages, " -> ")
      if wf.description ~= "" then
        return ("%s  (%s) — %s"):format(wf.name, chain, wf.description)
      end
      return ("%s  (%s)"):format(wf.name, chain)
    end,
  }, function(choice)
    if not choice then
      return
    end
    local function launch_with(goal_str)
      M.start(goal_str, {
        root = opts.root,
        workflow = choice.name,
        open_panel = opts.open_panel ~= false,
      })
    end
    if opts.goal and opts.goal ~= "" then
      launch_with(opts.goal)
    else
      vim.ui.input({ prompt = ("Workflow [%s] goal: "):format(choice.name) }, function(input)
        if input ~= nil then
          launch_with(input)
        end
      end)
    end
  end)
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

local function find_avoid_profile(run, def)
  local avoid_role = def and def.avoid_role
  if not avoid_role then
    return nil
  end
  for _, d in ipairs(config.resolve_stages(run)) do
    if d.role == avoid_role then
      local st = run.stages and run.stages[d.name]
      if st and st.profile then
        return st.profile
      end
    end
  end
  return nil
end

---Run or retry the current active stage in a workflow.
---For `fresh_context = true` audit stages, every launch (or `opts.new_round = true`) captures a new codebase
---snapshot, increments the audit round counter, creates a dedicated `audit-round-N.md`, and spawns a
---brand-new zero-history Agent session.
---@param stage? string
---@param opts? { root?: string, profile?: string, angle?: string, dry_run?: boolean, retry?: boolean, new_round?: boolean }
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
  local order = config.stage_names(run)
  local def, target_idx = config.stage_def(run, stage)
  if not def or not target_idx then
    local msg = ("invalid stage: %s (expected %s)"):format(tostring(stage), table.concat(order, "/"))
    notify(msg, vim.log.levels.ERROR)
    return false, msg
  end

  -- Enforce strict linear order: cannot jump ahead of run.stage or skip unapproved predecessors
  if stage ~= run.stage then
    local msg = ("stage order violation: current stage is '%s', cannot jump directly to '%s'"):format(run.stage, stage)
    notify(msg, vim.log.levels.WARN)
    return false, msg
  end
  for i = 1, target_idx - 1 do
    local prev_stage = order[i]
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
  local allow_relaunch = opts.retry or (opts.new_round and def.repeatable)
  if st.status == "running" then
    if not allow_relaunch then
      local msg = ("stage '%s' is already running (pass retry=true or :AgentPowersRun! to restart it)"):format(stage)
      notify(msg, vim.log.levels.WARN)
      return false, msg
    end
    if st.bufnr then
      runtime.stop(st.bufnr)
      st.bufnr = nil
    end
  elseif (st.status == "approved" or st.status == "awaiting_approval") and not allow_relaunch then
    local msg = ("stage '%s' is already '%s' (pass retry=true, :AgentPowersAudit for a new round, or approve the gate)"):format(stage, st.status)
    notify(msg, vim.log.levels.WARN)
    return false, msg
  end

  local role = def.role
  local avoid_profile = find_avoid_profile(run, def)
  local profile, prof_note
  if opts.profile then
    profile = opts.profile
  else
    profile, prof_note = runtime.resolve_profile(role, avoid_profile)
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

  local round_num = st.round or 0
  local snapshot = nil
  local angle = nil
  if def.fresh_context then
    round_num = round_num + 1
    snapshot = runtime.capture_snapshot(run.root)
    angle = (type(opts.angle) == "string" and opts.angle ~= "") and opts.angle or (config.options.default_audit_angle or "all")
    st.round = round_num
    st.snapshot = snapshot
    st.angle = angle
  end

  local artifact_file = ensure_artifact(stage, run.root, run.goal, run, {
    round = round_num > 0 and round_num or 1,
    snapshot = snapshot,
    angle = angle,
    profile = profile,
  })

  run.stage = stage
  st.profile = profile
  st.started_at = os.time()
  st.finished_at = nil
  st.note = prof_note

  local function record_audit_round(status_val)
    if not def.fresh_context then
      return
    end
    run.audit_rounds = run.audit_rounds or {}
    run.audit_rounds[#run.audit_rounds + 1] = {
      round = round_num,
      stage = stage,
      profile = profile,
      angle = angle,
      snapshot = snapshot,
      artifact = artifact_file,
      started_at = st.started_at,
      status = status_val,
    }
  end

  if opts.dry_run then
    st.status = "running"
    record_audit_round("running")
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
    record_audit_round("needs_attention")
    state.save(run)
    notify(("stage '%s' could not start (%s) — human takeover ready"):format(stage, tostring(err)), vim.log.levels.WARN)
    return false, err
  end

  st.status = "running"
  st.bufnr = bufnr
  record_audit_round("running")
  state.save(run)
  if def.fresh_context then
    notify(("fresh-context audit round #%d (%s, snapshot %s) running with %s@%d"):format(
      round_num,
      tostring(angle),
      tostring(snapshot),
      tostring(profile),
      bufnr
    ))
  else
    notify(("stage '%s' running with %s@%d"):format(stage, tostring(profile), bufnr))
  end
  return true, nil
end

---Launch a brand-new Fresh-Context Audit round for the current audit stage (zero prior context, new snapshot & round artifact).
---@param opts? { root?: string, angle?: string, profile?: string, dry_run?: boolean }
---@return boolean ok, string|nil err
function M.audit_round(opts)
  opts = opts or {}
  local root = opts.root or state.project_root()
  local run = state.get(root)
  if not run or run.status ~= "active" then
    local msg = "no active workflow run (start one with :AgentPowersStart or :AgentPowersWorkflow audit)"
    notify(msg, vim.log.levels.WARN)
    return false, msg
  end
  local def = config.stage_def(run, run.stage)
  if not (def and def.fresh_context) then
    local msg = ("current stage '%s' is not a fresh-context audit stage"):format(tostring(run.stage))
    notify(msg, vim.log.levels.WARN)
    return false, msg
  end
  return M.run_stage(run.stage, {
    root = root,
    angle = opts.angle,
    profile = opts.profile,
    dry_run = opts.dry_run,
    new_round = true,
  })
end

---Return from an audit stage back to the implementation/fix stage to address verified findings,
---preserving all prior audit round history so the next audit round checks convergence on the new snapshot.
---@param opts? { root?: string, auto_run?: boolean, dry_run?: boolean }
---@return table|nil run, string|nil err
function M.rework(opts)
  opts = opts or {}
  local root = opts.root or state.project_root()
  local run = state.get(root)
  if not run or run.status ~= "active" then
    local msg = "no active workflow run to rework"
    notify(msg, vim.log.levels.WARN)
    return nil, msg
  end
  local def = config.stage_def(run, run.stage)
  local target_stage = def and def.rework_stage
  if not target_stage or not run.stages[target_stage] then
    local msg = ("stage '%s' does not declare a rework_stage"):format(tostring(run.stage))
    notify(msg, vim.log.levels.WARN)
    return nil, msg
  end

  local cur_st = run.stages[run.stage]
  if cur_st and cur_st.status == "running" and cur_st.bufnr then
    runtime.stop(cur_st.bufnr)
    cur_st.bufnr = nil
  end
  if cur_st then
    cur_st.status = "pending"
    cur_st.note = "findings sent back to " .. target_stage
  end

  local target_st = run.stages[target_stage]
  target_st.status = "pending"
  target_st.bufnr = nil
  target_st.note = "rework pass #" .. tostring((run.rework_count or 0) + 1)
  run.rework_count = (run.rework_count or 0) + 1
  run.stage = target_stage
  state.save(run)
  notify(("returning to '%s' to fix audit findings (rework #%d)"):format(target_stage, run.rework_count))

  if opts.auto_run then
    M.run_stage(target_stage, { root = root, dry_run = opts.dry_run })
  end
  return run, nil
end

local function update_latest_audit_status(run, stage_name, new_status)
  if type(run.audit_rounds) ~= "table" or #run.audit_rounds == 0 then
    return
  end
  for i = #run.audit_rounds, 1, -1 do
    local entry = run.audit_rounds[i]
    if entry.stage == stage_name then
      entry.status = new_status
      return
    end
  end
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
  update_latest_audit_status(run, run.stage, "awaiting_approval")
  state.save(run)
  return true, nil
end

---Human-in-the-loop gate: approve current stage and advance to the next stage.
---Strictly enforces run.status == "active" and stage.status == "awaiting_approval" when gated.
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
  local def = config.stage_def(run, cur)
  local require_gate = config.options.require_approval and not (def and def.gate == false)

  -- Never allow approving an unexecuted 'pending' stage (even with gate=false or force=true)
  if not st or st.status == "pending" then
    local msg = ("gate blocked: stage '%s' is 'pending' (run the stage before approving)"):format(cur)
    notify(msg, vim.log.levels.WARN)
    return nil, msg
  end
  if require_gate and not opts.force and st.status ~= "awaiting_approval" then
    local msg = ("gate blocked: stage '%s' is '%s' (must be 'awaiting_approval' before approval; run :AgentPowersMarkReady or wait for stage completion)"):format(
      cur,
      tostring(st.status)
    )
    notify(msg, vim.log.levels.WARN)
    return nil, msg
  end

  st.status = "approved"
  st.finished_at = os.time()
  update_latest_audit_status(run, cur, "approved")

  local nxt = config.next_stage(cur, run)
  if nxt == "done" then
    run.status = "done"
    state.save(run)
    local count = #config.stage_names(run)
    local rounds = type(run.audit_rounds) == "table" and #run.audit_rounds or 0
    notify(("workflow converged & completed: all %d stages approved (%d audit round(s))!"):format(count, rounds))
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
        update_latest_audit_status(run, stage_name, "awaiting_approval")
        state.save(run)
        notify(("stage '%s' finished cleanly — review artifact and run :AgentPowersApprove (or :AgentPowersAudit for another fresh round)"):format(stage_name))
      else
        st.status = "needs_attention"
        st.note = "agent exited with code " .. tostring(data.exit_code)
        update_latest_audit_status(run, stage_name, "needs_attention")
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
      update_latest_audit_status(run, stage_name, "needs_attention")
      state.save(run)
      notify(("stage '%s' agent buffer closed — flagged for human takeover"):format(stage_name), vim.log.levels.WARN)
    end,
  })

  vim.api.nvim_create_user_command("AgentPowersStart", function(cmd_opts)
    if cmd_opts.bang then
      M.pick_and_start({ goal = cmd_opts.args, open_panel = true })
      return
    end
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
  end, { bang = true, nargs = "?", desc = "Start Spec & Audit workflow (! = pick preset/custom workflow)" })

  vim.api.nvim_create_user_command("AgentPowersWorkflow", function(cmd_opts)
    local wf_name = vim.trim(cmd_opts.args or "")
    if wf_name == "" then
      M.pick_and_start({ open_panel = true })
      return
    end
    vim.ui.input({ prompt = ("Workflow [%s] goal: "):format(wf_name) }, function(input)
      if input ~= nil then
        M.start(input, { workflow = wf_name, open_panel = true })
      end
    end)
  end, {
    nargs = "?",
    complete = function()
      return config.list_workflows()
    end,
    desc = "Pick or start a named linear workflow preset/template",
  })

  vim.api.nvim_create_user_command("AgentPowersStatus", function()
    M.status_panel()
  end, { desc = "Open agent-powers Spec & Audit workflow board" })

  vim.api.nvim_create_user_command("AgentPowersRun", function(cmd_opts)
    M.run_stage(cmd_opts.args ~= "" and cmd_opts.args or nil, { retry = cmd_opts.bang })
  end, {
    bang = true,
    nargs = "?",
    complete = function()
      return config.stage_names(state.get())
    end,
    desc = "Run (! = retry) the current workflow stage",
  })

  vim.api.nvim_create_user_command("AgentPowersAudit", function(cmd_opts)
    local angle = vim.trim(cmd_opts.args or "")
    M.audit_round({ angle = angle ~= "" and angle or nil })
  end, {
    nargs = "?",
    complete = function()
      local keys = vim.tbl_keys(config.AUDIT_ANGLES)
      table.sort(keys)
      return keys
    end,
    desc = "Launch a new Fresh-Context Audit round (optional focus angle)",
  })

  vim.api.nvim_create_user_command("AgentPowersRework", function(cmd_opts)
    M.rework({ auto_run = cmd_opts.bang })
  end, {
    bang = true,
    desc = "Return from audit stage to implement/fix findings (! = launch Agent immediately)",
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
      return config.stage_names(state.get())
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
