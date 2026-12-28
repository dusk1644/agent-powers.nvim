-- Stage Agent process lifecycle: continuous session reuse, isolated spawning,
-- cleanup on run replacement, and async exit / buffer-close state reconciliation.

local audit = require("agent-powers.audit")
local config = require("agent-powers.config")
local docs = require("agent-powers.docs")
local evidence = require("agent-powers.evidence")
local runtime = require("agent-powers.runtime")
local state = require("agent-powers.state")
local transitions = require("agent-powers.transitions")

local M = {}

local function notify(msg, level)
  vim.notify("agent-powers: " .. msg, level or vim.log.levels.INFO)
end

---Stop all live Agent buffers owned by a previous workflow run (including still-running
---continuous sessions carried by approved stages) so starting a new run never leaks orphans.
---@param prev_run table|nil
function M.stop_run_agents(prev_run)
  if not prev_run or (prev_run.status ~= "active" and prev_run.status ~= "paused") or type(prev_run.stages) ~= "table" then
    return
  end
  local stopped = {}
  for _, st in pairs(prev_run.stages) do
    local b = st and st.bufnr
    if type(b) == "number" and not stopped[b] then
      if st.status == "running" or runtime.is_buffer_running(b) then
        runtime.stop(b)
      end
      stopped[b] = true
    end
    if type(st) == "table" then
      st.bufnr = nil
    end
  end
end

---Find a live continuous Agent buffer sharing the same role within `run`.
---Hard invariant: fresh-context audit stages NEVER reuse any existing Agent buffer.
---@param run table
---@param stage string
---@param def table|nil
---@param profile string|nil
---@return integer|nil bufnr, boolean had_prior_session
function M.find_reusable_continuous_buf(run, stage, def, profile)
  if not def or def.fresh_context then
    return nil, false
  end
  local had_prior_session = false
  local cur_st = run.stages and run.stages[stage]
  if cur_st and cur_st.started_at then
    had_prior_session = true
  end
  if cur_st and runtime.is_buffer_running(cur_st.bufnr, profile) then
    return cur_st.bufnr, true
  end
  local defs = config.resolve_stages(run) or {}
  for i = #defs, 1, -1 do
    local d = defs[i]
    if d.name ~= stage and not d.fresh_context and d.role == def.role then
      local prev_st = run.stages and run.stages[d.name]
      if prev_st and prev_st.started_at then
        had_prior_session = true
      end
      if prev_st and runtime.is_buffer_running(prev_st.bufnr, profile) then
        return prev_st.bufnr, true
      end
    end
  end
  return nil, had_prior_session
end

---Deliver prompt to an existing continuous Agent buffer or spawn a new isolated buffer.
---@param run table
---@param stage string
---@param def table
---@param profile string
---@param prompt string
---@param live_buf integer|nil
---@param opts table
---@return integer|nil bufnr, boolean reused, string|nil err
function M.launch_or_reuse_stage_agent(run, stage, def, profile, prompt, live_buf, opts)
  if not def.fresh_context and not opts.retry and live_buf then
    if runtime.deliver_to_agent(live_buf, prompt, { run_id = run.id, stage = stage }) then
      -- Transfer active buffer ownership to the current stage so old approved stages never intercept exit events
      for prev_name, prev_st in pairs(run.stages or {}) do
        if prev_name ~= stage and prev_st.bufnr == live_buf and prev_st.status ~= "running" then
          prev_st.bufnr = nil
        end
      end
      return live_buf, true, nil
    end
  end
  local bufnr, err = runtime.launch_stage_agent({
    profile = profile,
    cwd = run.root,
    prompt = prompt,
    run_id = run.id,
    stage = stage,
  })
  return bufnr, false, err
end

---Emit concise stage-start feedback reflecting fresh-context vs continuous-context execution.
function M.notify_stage_started(stage, def, info, bufnr, reused, had_prior_session, opts)
  if def.fresh_context then
    notify(("fresh-context audit round #%d (%s, snapshot %s) running with %s@%d"):format(
      info.round_num,
      tostring(info.angle),
      tostring(info.snapshot),
      tostring(info.profile),
      bufnr
    ))
  elseif reused then
    notify(("stage '%s' continued in live %s@%d (continuous context)"):format(stage, tostring(info.profile), bufnr))
  elseif had_prior_session and not opts.retry then
    notify(("stage '%s' running with %s@%d (previous %s session exited — started a fresh session)"):format(
      stage,
      tostring(info.profile),
      bufnr,
      tostring(def.role)
    ))
  else
    notify(("stage '%s' running with %s@%d"):format(stage, tostring(info.profile), bufnr))
  end
end

local function finalize_agent_exit(run, stage_name, st, def, exit_code, after_snap)
  local is_audit = docs.is_audit_stage(def)
  local ev_ok, ev_reason = true, nil
  if exit_code == 0 then
    ev_ok, ev_reason = evidence.verify_stage_evidence(run, stage_name, { current_snapshot = after_snap })
  end
  local outcome = transitions.evaluate_exit({
    stage = stage_name,
    is_audit = is_audit,
    start_snapshot = st.snapshot,
    after_snapshot = after_snap,
    exit_code = exit_code,
    ev_ok = ev_ok,
    ev_reason = ev_reason,
  })
  st.status = outcome.status
  st.note = outcome.note
  audit.update_latest_status(run, stage_name, outcome.round_status, outcome.modified_tree)
  local ok_save = state.save(run)
  if not ok_save then
    return
  end
  notify(outcome.notify_msg, outcome.notify_level)
end

---Single state-machine exit handler invoked on `User AgentBufferExit`.
---Uses asynchronous Git snapshots so UI-thread autocmd callbacks never block on slow repositories.
---@param bufnr integer
---@param exit_code? integer
function M.on_agent_exit(bufnr, exit_code)
  local run, stage_name = state.find_by_bufnr(bufnr)
  if not run or not stage_name then
    return
  end
  local st = run.stages[stage_name]
  if not st or st.status ~= "running" then
    return
  end
  local exit_started_at = st.started_at
  local run_id = run.id
  local root = run.root
  st.finished_at = os.time()
  st.owner_pid = nil
  st.bufnr = nil

  local def = config.stage_def(run, stage_name)
  local is_audit = docs.is_audit_stage(def)
  local has_git_audit_snap = is_audit
    and type(st.snapshot) == "string"
    and st.snapshot ~= ""
    and st.snapshot ~= "nogit"
    and st.snapshot ~= "timeout"
  local needs_code_snap = (not is_audit)
    and config.stage_evidence_mode(def) ~= "artifact"
    and type(st.start_snapshot) == "string"
    and st.start_snapshot ~= ""
    and st.start_snapshot ~= "nogit"
    and st.start_snapshot ~= "timeout"

  if has_git_audit_snap or needs_code_snap then
    local ignore_fn = audit.audit_ignore_fn(run)
    runtime.capture_snapshot_async(root, ignore_fn, function(after_snap)
      local latest_run = state.get(root)
      if not latest_run or latest_run.id ~= run_id then
        return
      end
      local latest_st = latest_run.stages and latest_run.stages[stage_name]
      if not latest_st or latest_st.status ~= "running" or latest_st.started_at ~= exit_started_at then
        return
      end
      finalize_agent_exit(latest_run, stage_name, latest_st, def, exit_code, after_snap)
    end)
    return
  end

  finalize_agent_exit(run, stage_name, st, def, exit_code, nil)
end

---Single state-machine buffer-close handler invoked on `BufWipeout` / `BufDelete`.
---@param bufnr integer
function M.on_agent_closed(bufnr)
  local run, stage_name = state.find_by_bufnr(bufnr)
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
  st.owner_pid = nil
  st.note = "agent buffer was closed/wiped before completion — human takeover needed"
  audit.update_latest_status(run, stage_name, "needs_attention")
  local ok_save = state.save(run)
  if not ok_save then
    return
  end
  notify(("stage '%s' agent buffer closed — flagged for human takeover"):format(stage_name), vim.log.levels.WARN)
end

return M
