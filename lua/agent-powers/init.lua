-- Public orchestration facade for agent-powers.nvim.
-- Delegates audit round bookkeeping to `agent-powers.audit`, agent process lifecycle to
-- `agent-powers.lifecycle`, linear transitions to `agent-powers.transitions`, and evidence
-- checks to `agent-powers.evidence`.

local audit = require("agent-powers.audit")
local commands = require("agent-powers.commands")
local config = require("agent-powers.config")
local docs = require("agent-powers.docs")
local evidence = require("agent-powers.evidence")
local lifecycle = require("agent-powers.lifecycle")
local runtime = require("agent-powers.runtime")
local skills = require("agent-powers.skills")
local state = require("agent-powers.state")
local transitions = require("agent-powers.transitions")

local M = {}

local function notify(msg, level)
  vim.notify("agent-powers: " .. msg, level or vim.log.levels.INFO)
end

-- Re-export document, prompt, and lifecycle handlers for callers, commands, and tests
M.artifact_path = docs.artifact_path
M.discover_docs = docs.discover_docs
M.stage_prompt = docs.stage_prompt
M.on_agent_exit = lifecycle.on_agent_exit
M.on_agent_closed = lifecycle.on_agent_closed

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

---Return the active/stored workflow run for a project root.
---@param root? string
---@return table|nil
function M.current(root)
  return state.get(root)
end

---Inspect or update runtime workflow options (e.g. `roles`, `audit_brief`, `default_audit_angle`, `audit_storage`).
---@param patch? table
---@return table
function M.configure(patch)
  if type(patch) == "table" then
    config.options = vim.tbl_deep_extend("force", config.options, patch)
  end
  return vim.deepcopy(config.options)
end

---Return a concise, stage-aware next-step guidance hint for humans (used by Workflow Board & product shells).
---@param root? string
---@return string
function M.next_step_hint(root)
  local run = state.get(root)
  if not run or run.status == "done" or run.status == "aborted" then
    return "No active workflow — start SDD, Audit, or Wiki to begin."
  end
  if run.status == "paused" then
    return ("Workflow paused at '%s' — resume ([u] / :AgentPowersResume) when ready."):format(tostring(run.stage))
  end
  local stage = tostring(run.stage or "spec")
  local st = run.stages and run.stages[stage] or {}
  local def = config.stage_def(run, stage)
  local nxt = config.next_stage(stage, run)

  if st.status == "awaiting_approval" then
    if nxt == "done" then
      return ("Gate open for '%s' — inspect artifact [o], then approve [a] to complete workflow."):format(stage)
    end
    return ("Gate open for '%s' — inspect artifact [o], then press [A] to approve & launch '%s'."):format(stage, nxt)
  end
  if st.status == "needs_attention" then
    return ("Stage '%s' needs attention — inspect note, take over or press [r] to retry."):format(stage)
  end
  if st.status == "pending" then
    return ("Ready for '%s' — press [r] to launch the stage Agent."):format(stage)
  end
  if def and def.fresh_context then
    return ("Blind audit '%s' running — read report [o], then [b] rework findings, [n] new round, or [m]/[a] approve."):format(stage)
  end
  if stage == "spec" then
    return "Spec running — review/edit spec.md [o] with Agent, then [m] mark ready -> [A] approve & start implement."
  end
  if stage == "implement" or stage == "fix" then
    return ("Stage '%s' running — verify diff & tests, then [m] mark ready -> [A] approve & launch '%s'."):format(stage, nxt)
  end
  if stage == "ingest" then
    return "Wiki ingest running — inspect wiki/index.md & wiki/log.md [o], then [m] -> [A] to advance to query."
  end
  if stage == "query" then
    return "Wiki query running — review answer/updates [o], then [m] -> [A] to run Blind Lint."
  end
  return ("Stage '%s' running — inspect artifact [o], then [m] mark ready -> [A] approve & launch '%s'."):format(stage, nxt)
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
---@return integer|nil bufnr
function M.open_artifact(stage, root, round)
  local run = state.get(root)
  stage = stage or (run and run.stage) or "spec"
  local st = run and run.stages and run.stages[stage]
  local rnum = round or (st and st.round and st.round > 0 and st.round) or 1
  local path, err = docs.ensure_artifact(stage, root or (run and run.root) or state.project_root(), run and run.goal, run, {
    round = rnum,
    snapshot = st and st.snapshot or nil,
    angle = st and st.angle or nil,
    profile = st and st.profile or nil,
  })
  if err then
    notify(tostring(err), vim.log.levels.ERROR)
    return nil
  end
  return docs.open_file(path)
end

---Start a new workflow (default: `sdd`, or `audit` / any custom linear workflow via `opts.workflow`).
---@param goal? string
---@param opts? { root?: string, workflow?: string, launch?: boolean, open_panel?: boolean, dry_run?: boolean, no_launch?: boolean, angle?: string, profile?: string, extra_prompt?: string, skip_to_stage?: string }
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

  local target_idx = 1
  if type(opts.skip_to_stage) == "string" and opts.skip_to_stage ~= "" then
    local found_idx = nil
    for i, sdef in ipairs(wf.stages) do
      if sdef.name == opts.skip_to_stage then
        found_idx = i
        break
      end
    end
    if not found_idx then
      local err_msg = ("unknown stage '%s' in workflow '%s'"):format(opts.skip_to_stage, wf.name)
      notify(err_msg, vim.log.levels.ERROR)
      return nil, err_msg
    end
    target_idx = found_idx
  end

  lifecycle.stop_run_agents(state.get(root))

  local run, err = state.create_run(root, goal or "", wf.name)
  if not run then
    notify(tostring(err), vim.log.levels.ERROR)
    return nil, err
  end
  if target_idx > 1 then
    local now = os.time()
    for i = 1, target_idx - 1 do
      local sname = wf.stages[i].name
      if run.stages[sname] then
        run.stages[sname].status = "approved"
        run.stages[sname].finished_at = now
        run.stages[sname].note = "pre-supplied by human"
      end
    end
    run.stage = wf.stages[target_idx].name
  end
  if type(opts.extra_prompt) == "string" and opts.extra_prompt ~= "" then
    run.extra_prompt = opts.extra_prompt
    run.extra_prompt_stage = run.stage
  end
  local first_def = config.stage_def(run, run.stage)
  if not (first_def and first_def.fresh_context) then
    local _, art_err = docs.ensure_artifact(run.stage, root, run.goal, run)
    if art_err then
      notify(tostring(art_err), vim.log.levels.ERROR)
      return nil, art_err
    end
  end
  local ok_save, save_err = state.save(run)
  if not ok_save then
    return nil, save_err
  end

  if opts.launch ~= false then
    M.run_stage(run.stage, {
      root = root,
      angle = opts.angle,
      profile = opts.profile,
      dry_run = opts.dry_run,
      no_launch = opts.no_launch,
    })
  end
  if opts.open_panel then
    require("agent-powers.ui").open(root, M)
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
  local ok_save, save_err = state.save(run)
  if not ok_save then
    return nil, save_err
  end
  notify("workflow resumed at stage '" .. run.stage .. "'")
  return run, nil
end

---Run or retry the current active stage in a workflow.
---`opts.dry_run = true` performs a pure side-effect-free plan (no disk writes, no state mutations) and returns `(true, nil, plan)`.
---`opts.no_launch = true` seeds artifacts and advances stage state to `running` without spawning a CLI process.
---@param stage? string
---@param opts? { root?: string, profile?: string, angle?: string, dry_run?: boolean, no_launch?: boolean, retry?: boolean, new_round?: boolean }
---@return boolean ok, string|nil err, table|nil plan
function M.run_stage(stage, opts)
  opts = opts or {}
  local root = opts.root or state.project_root()
  local run = state.get(root)
  local def, st, val_err, val_level = transitions.validate_run_stage(run, stage, opts)
  if not def then
    notify(tostring(val_err), val_level or vim.log.levels.WARN)
    return false, val_err
  end
  stage = def.name

  local profile, prof_note
  if opts.profile then
    profile = opts.profile
  else
    profile, prof_note = runtime.resolve_profile(def.role, audit.find_avoid_profile(run, def))
  end
  if not profile and not opts.dry_run and not opts.no_launch then
    st.status = "needs_attention"
    st.note = prof_note or "no runnable CLI profile resolved"
    state.save(run)
    notify(("stage '%s' cannot start: %s"):format(stage, st.note), vim.log.levels.WARN)
    return false, st.note
  end

  local round_num, snapshot, angle = audit.plan_round(run, stage, def, st, opts)
  local planned_artifact = docs.artifact_path(stage, run.root, run, round_num > 0 and round_num or 1)

  local live_buf, had_prior_session = nil, false
  if not def.fresh_context and not opts.retry then
    live_buf, had_prior_session = lifecycle.find_reusable_continuous_buf(run, stage, def, profile)
  end

  -- True side-effect-free dry run: return full execution plan without modifying files, state, or running agents
  if opts.dry_run then
    local preview_run = vim.deepcopy(run)
    preview_run.stage = stage
    if def.fresh_context then
      preview_run.stages[stage].round = round_num
      preview_run.stages[stage].snapshot = snapshot
      preview_run.stages[stage].angle = angle
    end
    return true, nil, {
      stage = stage,
      profile = profile,
      note = prof_note,
      round = round_num,
      snapshot = snapshot,
      angle = angle,
      artifact = planned_artifact,
      reused_bufnr = live_buf,
      prompt = docs.stage_prompt(preview_run, stage),
    }
  end

  if prof_note and profile then
    notify(prof_note, vim.log.levels.WARN)
  end
  if def.fresh_context then
    local resume_flags = runtime.profile_resume_flags(profile)
    if #resume_flags > 0 then
      notify(
        ("auditor profile '%s' includes session-resume flag(s) (%s); fresh-context blind audit may resume prior CLI history"):format(
          tostring(profile),
          table.concat(resume_flags, ", ")
        ),
        vim.log.levels.WARN
      )
    end
  end

  -- Stop old running buffer only once we commit to relaunching
  if st.status == "running" and st.bufnr then
    runtime.stop(st.bufnr)
    st.bufnr = nil
  end

  local artifact_file, art_err = docs.ensure_artifact(stage, run.root, run.goal, run, {
    round = round_num > 0 and round_num or 1,
    snapshot = snapshot,
    angle = angle,
    profile = profile,
  })
  if art_err then
    st.status = "needs_attention"
    st.note = art_err
    state.save(run)
    notify(("stage '%s' cannot create artifact: %s"):format(stage, tostring(art_err)), vim.log.levels.ERROR)
    return false, art_err
  end

  if def.fresh_context then
    run.audit_round_seq = round_num
    st.round = round_num
    st.snapshot = snapshot
    st.angle = angle
  end
  run.stage = stage
  st.profile = profile
  st.started_at = os.time()
  st.finished_at = nil
  st.note = prof_note
  st.forced_evidence = nil
  st.artifact_baseline_hash = evidence.substantive_hash(artifact_file, docs.is_audit_stage(def))
  st.start_snapshot = snapshot or runtime.capture_snapshot(run.root, audit.audit_ignore_fn(run))

  local launch_info = {
    round_num = round_num,
    profile = profile,
    angle = angle,
    snapshot = snapshot,
    artifact_file = artifact_file,
    started_at = st.started_at,
  }

  if opts.no_launch then
    st.status = "running"
    audit.record_round_entry(run, stage, def, launch_info, "running")
    local ok_save, save_err = state.save(run)
    if not ok_save then
      return false, save_err
    end
    return true, nil
  end

  local prompt = docs.stage_prompt(run, stage)
  local bufnr, reused, err = lifecycle.launch_or_reuse_stage_agent(run, stage, def, profile, prompt, live_buf, opts)
  if not bufnr then
    st.status = "needs_attention"
    st.note = err
    audit.record_round_entry(run, stage, def, launch_info, "needs_attention")
    state.save(run)
    notify(("stage '%s' could not start (%s) — human takeover ready"):format(stage, tostring(err)), vim.log.levels.WARN)
    return false, err
  end

  st.status = "running"
  st.bufnr = bufnr
  st.owner_pid = vim.fn.getpid()
  audit.record_round_entry(run, stage, def, launch_info, "running")
  local ok_save, save_err = state.save(run)
  if not ok_save then
    return false, save_err
  end
  lifecycle.notify_stage_started(stage, def, launch_info, bufnr, reused, had_prior_session, opts)
  return true, nil
end

---Launch a brand-new Fresh-Context Full Project Audit round for the current audit stage.
---@param opts? { root?: string, angle?: string, profile?: string, dry_run?: boolean, no_launch?: boolean }
---@return boolean ok, string|nil err, table|nil plan
function M.audit_round(opts)
  opts = opts or {}
  local root = opts.root or state.project_root()
  local run = state.get(root)
  local _, val_err = transitions.validate_audit_round(run)
  if val_err then
    notify(val_err, vim.log.levels.WARN)
    return false, val_err
  end
  return M.run_stage(run.stage, {
    root = root,
    angle = opts.angle,
    profile = opts.profile,
    dry_run = opts.dry_run,
    no_launch = opts.no_launch,
    new_round = true,
  })
end

---Return from an audit stage back to the implementation/fix stage to address verified findings.
---@param opts? { root?: string, auto_run?: boolean, dry_run?: boolean, no_launch?: boolean }
---@return table|nil run, string|nil err
function M.rework(opts)
  opts = opts or {}
  local root = opts.root or state.project_root()
  local run = state.get(root)
  local target_stage, cur_st, val_err = transitions.validate_rework(run)
  if not target_stage then
    notify(tostring(val_err), vim.log.levels.WARN)
    return nil, val_err
  end

  if cur_st and cur_st.status == "running" and cur_st.bufnr then
    runtime.stop(cur_st.bufnr)
    cur_st.bufnr = nil
  end
  if cur_st then
    cur_st.status = "pending"
    cur_st.note = "findings sent back to " .. target_stage
    audit.mark_reworked(run, run.stage)
  end

  local target_st = run.stages[target_stage]
  target_st.status = "pending"
  if not runtime.is_buffer_running(target_st.bufnr) then
    target_st.bufnr = nil
  end
  target_st.note = "rework pass #" .. tostring((run.rework_count or 0) + 1)
  run.rework_count = (run.rework_count or 0) + 1
  run.stage = target_stage
  local ok_save, save_err = state.save(run)
  if not ok_save then
    return nil, save_err
  end
  notify(("returning to '%s' to fix audit findings (rework #%d)"):format(target_stage, run.rework_count))

  if opts.auto_run then
    M.run_stage(target_stage, { root = root, dry_run = opts.dry_run, no_launch = opts.no_launch })
  end
  return run, nil
end

local function check_stage_evidence(run, stage_name)
  local def = config.stage_def(run, stage_name)
  local st = run.stages and run.stages[stage_name] or nil
  local is_audit = docs.is_audit_stage(def)
  local has_git_audit_snap = is_audit
    and st ~= nil
    and type(st.snapshot) == "string"
    and st.snapshot ~= ""
    and st.snapshot ~= "nogit"
    and st.snapshot ~= "timeout"
  local cur_snap = nil
  if config.stage_evidence_mode(def) ~= "artifact" or has_git_audit_snap then
    cur_snap = runtime.capture_snapshot(run.root, audit.audit_ignore_fn(run))
  end
  return evidence.verify_stage_evidence(run, stage_name, { current_snapshot = cur_snap })
end

---Mark the current running (or needs_attention) stage ready for human approval gate.
---Verifies real stage evidence unless `opts.force == true` (which records an explicit override audit entry).
---@param opts? { root?: string, note?: string, force?: boolean }
---@return boolean ok, string|nil err
function M.mark_ready(opts)
  opts = opts or {}
  local run = state.get(opts.root)
  local st, val_err = transitions.validate_mark_ready(run)
  if not st then
    if val_err ~= "no active workflow run" then
      notify(tostring(val_err), vim.log.levels.WARN)
    end
    return false, val_err
  end
  local ev_ok, ev_reason = check_stage_evidence(run, run.stage)
  local recorded_override = false
  if not ev_ok then
    if not opts.force then
      local msg = ("evidence required before marking '%s' ready: %s (write real output or run :AgentPowersMarkReady! to record a manual override)"):format(
        run.stage,
        tostring(ev_reason)
      )
      notify(msg, vim.log.levels.WARN)
      return false, msg
    end
    transitions.record_gate_override(run, run.stage, st, ev_reason, opts.note)
    recorded_override = true
  end
  st.status = "awaiting_approval"
  st.finished_at = os.time()
  st.note = opts.note or (st.forced_evidence and ("forced override: " .. st.forced_evidence.missing)) or st.note
  audit.update_latest_status(run, run.stage, "awaiting_approval")
  local ok_save, save_err = state.save(run)
  if not ok_save then
    return false, save_err
  end
  if recorded_override then
    notify(("stage '%s' marked ready via forced override (missing evidence recorded: %s)"):format(run.stage, tostring(ev_reason)), vim.log.levels.WARN)
  end
  return true, nil
end

---Human-in-the-loop gate: approve current stage and advance to the next stage.
---Requires real stage evidence (or a recorded forced override) unless `opts.force == true`.
---Any forced bypass (skipped gate or missing evidence) is recorded via the single override trail.
---@param opts? { root?: string, auto_run?: boolean, dry_run?: boolean, no_launch?: boolean, force?: boolean, note?: string }
---@return table|nil run, string|nil err
function M.approve(opts)
  opts = opts or {}
  local root = opts.root or state.project_root()
  local run = state.get(root)
  local def_cur, st, bypassed_gate, val_err = transitions.validate_approve(run, opts)
  if not st then
    notify(tostring(val_err), vim.log.levels.WARN)
    return nil, val_err
  end
  local cur = run.stage

  local missing_ev = nil
  if not st.forced_evidence then
    local ev_ok, ev_reason = check_stage_evidence(run, cur)
    if not ev_ok then
      if not opts.force then
        local msg = ("gate blocked (missing evidence for '%s'): %s (add real output or run :AgentPowersMarkReady! to record a forced override)"):format(
          cur,
          tostring(ev_reason)
        )
        notify(msg, vim.log.levels.WARN)
        return nil, msg
      end
      missing_ev = ev_reason
    end
  end

  if bypassed_gate or missing_ev then
    local reasons = {}
    if bypassed_gate then reasons[#reasons + 1] = bypassed_gate end
    if missing_ev then reasons[#reasons + 1] = tostring(missing_ev) end
    transitions.record_gate_override(run, cur, st, table.concat(reasons, "; "), opts.note)
  end

  local nxt = config.next_stage(cur, run)
  local keep_continuous_buf = not (def_cur and def_cur.fresh_context) and nxt ~= "done"
  if st.status == "running" and st.bufnr and not keep_continuous_buf then
    runtime.stop(st.bufnr)
    st.bufnr = nil
  end
  st.owner_pid = nil
  st.status = "approved"
  st.finished_at = os.time()
  audit.update_latest_status(run, cur, "approved")

  if nxt == "done" then
    -- Reclaim all live Agent buffers from earlier continuous stages (e.g. spec/implement) on workflow completion
    lifecycle.stop_run_agents(run)
    run.status = "done"
    local ok_save, save_err = state.save(run)
    if not ok_save then
      return nil, save_err
    end
    local count = #config.stage_names(run)
    local rounds = type(run.audit_rounds) == "table" and #run.audit_rounds or 0
    notify(("workflow converged & completed: all %d stages approved (%d audit round(s))!"):format(count, rounds))
    return run, nil
  end

  run.stage = nxt
  run.status = "active"
  local ok_save, save_err = state.save(run)
  if not ok_save then
    return nil, save_err
  end
  notify(("stage '%s' approved -> next stage: '%s'"):format(cur, nxt))

  if opts.auto_run then
    M.run_stage(nxt, { root = root, dry_run = opts.dry_run, no_launch = opts.no_launch })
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
  local ok_save, save_err = state.save(run)
  if not ok_save then
    return nil, save_err
  end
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
  local ok_ab, ab = pcall(require, "agent-buffer")
  local is_ab = st and st.bufnr and ok_ab and type(ab.is_agent_buffer) == "function" and ab.is_agent_buffer(st.bufnr)
  if not st or not st.bufnr or not is_ab or not runtime.focus(st.bufnr) then
    notify(("no live agent buffer for stage '%s' (run :AgentPowersRun)"):format(stage), vim.log.levels.INFO)
    return false
  end
  return true
end

---Return declarative action capabilities for the current project workflow run.
---@param root? string
---@return { active: boolean, status?: string, stage?: string, stage_status?: string, can_audit_round: boolean, can_rework: boolean, rework_stage?: string, can_approve: boolean, can_resume: boolean }
function M.capabilities(root)
  local run = state.get(root)
  if not run or run.status == "done" or run.status == "aborted" then
    return {
      active = false,
      can_audit_round = false,
      can_rework = false,
      can_approve = false,
      can_resume = false,
    }
  end
  local def = config.stage_def(run, run.stage)
  local st = run.stages and run.stages[run.stage] or {}
  local is_active = run.status == "active"
  local can_rework, rework_stage = transitions.can_rework(run)
  return {
    active = true,
    status = run.status,
    stage = run.stage,
    stage_status = st.status,
    can_audit_round = is_active and def ~= nil and def.fresh_context == true,
    can_rework = can_rework,
    rework_stage = rework_stage,
    can_approve = transitions.can_approve(run, def, st, false),
    can_resume = run.status == "paused",
  }
end

---Open the visual Workflow status panel.
---@param root? string
---@return integer bufnr
function M.status_panel(root)
  return require("agent-powers.ui").open(root, M)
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

function M.setup(opts)
  config.setup(opts)
  commands.wire(M)
end

return M
