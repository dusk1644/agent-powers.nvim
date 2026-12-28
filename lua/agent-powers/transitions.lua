-- Centralized linear stage transition rules, human-gate policy, and forced-override accounting.

local config = require("agent-powers.config")

local M = {}

---Return whether a stage enforces the human approval gate under current configuration.
---@param def table|nil
---@return boolean
function M.stage_requires_gate(def)
  return config.options.require_approval and not (def and def.gate == false)
end

---Single canonical predicate for whether a stage can be approved now.
---Interactive continuous CLI Agents stay open at their prompt instead of exiting, so a running stage
---can be approved directly once real stage evidence exists (verified in `approve()`); `needs_attention`
---still requires explicit human inspection via `:AgentPowersMarkReady` or `force = true`.
---@param run table|nil
---@param def table|nil
---@param st table|nil
---@param force? boolean
---@return boolean
function M.can_approve(run, def, st, force)
  if not run or run.status ~= "active" or not st or st.status == "pending" then
    return false
  end
  if M.stage_requires_gate(def) and not force then
    return st.status == "awaiting_approval" or st.status == "running"
  end
  return true
end

---Validate that `run` may execute or relaunch `stage` without violating linear order or gate invariants.
---Does NOT perform side effects (stopping old buffers happens only on committed non-dry execution).
---@param run table|nil
---@param stage? string
---@param opts? { retry?: boolean, new_round?: boolean }
---@return table|nil def, table|nil st, string|nil err, integer|nil level
function M.validate_run_stage(run, stage, opts)
  opts = opts or {}
  if not run then
    return nil, nil, "no workflow run found for current project (run :AgentPowersStart first)", vim.log.levels.WARN
  end
  if run.status == "done" or run.status == "aborted" then
    return nil, nil, ("workflow is in terminal status '%s'; start a new run with :AgentPowersStart"):format(run.status), vim.log.levels.WARN
  end
  if run.status == "paused" then
    return nil, nil, "workflow is paused — call :AgentPowersResume before running a stage", vim.log.levels.WARN
  end

  local target_stage = (stage and stage ~= "") and stage or run.stage
  local order, order_err = config.stage_names(run)
  if order_err then
    return nil, nil, order_err, vim.log.levels.ERROR
  end
  local def, target_idx = config.stage_def(run, target_stage)
  if not def or not target_idx then
    return nil, nil, ("invalid stage: %s (expected %s)"):format(tostring(target_stage), table.concat(order, "/")), vim.log.levels.ERROR
  end
  if target_stage ~= run.stage then
    return nil, nil, ("stage order violation: current stage is '%s', cannot jump directly to '%s'"):format(run.stage, target_stage), vim.log.levels.WARN
  end
  for i = 1, target_idx - 1 do
    local prev_stage = order[i]
    local prev_st = run.stages[prev_stage]
    if not prev_st or prev_st.status ~= "approved" then
      return nil, nil, ("gate violation: predecessor stage '%s' is '%s' (must be 'approved' before '%s')"):format(
        prev_stage,
        tostring(prev_st and prev_st.status),
        target_stage
      ), vim.log.levels.WARN
    end
  end

  local st = run.stages[target_stage]
  local allow_relaunch = opts.retry or (opts.new_round and def.repeatable)
  if st.status == "running" and not allow_relaunch then
    return nil, nil, ("stage '%s' is already running (pass retry=true or :AgentPowersRun! to restart it)"):format(target_stage), vim.log.levels.WARN
  end
  if (st.status == "approved" or st.status == "awaiting_approval") and not allow_relaunch then
    return nil, nil, ("stage '%s' is already '%s' (pass retry=true, :AgentPowersAudit for a new round, or approve the gate)"):format(target_stage, st.status), vim.log.levels.WARN
  end
  return def, st, nil, nil
end

---Validate that the current stage supports launching a new fresh-context audit round.
---@param run table|nil
---@return table|nil def, string|nil err
function M.validate_audit_round(run)
  if not run or run.status ~= "active" then
    return nil, "no active workflow run (start one with :AgentPowersStart or :AgentPowersWorkflow audit)"
  end
  local def = config.stage_def(run, run.stage)
  if not (def and def.fresh_context) then
    return nil, ("current stage '%s' is not a fresh-context audit stage"):format(tostring(run.stage))
  end
  return def, nil
end

---Validate that the current stage can transition back to its declared `rework_stage`.
---Rejects unexecuted `pending` stages (no audit findings yet) and already `approved` stages.
---@param run table|nil
---@return string|nil target_stage, table|nil cur_st, string|nil err
function M.validate_rework(run)
  if not run or run.status ~= "active" then
    return nil, nil, "no active workflow run to rework"
  end
  local def = config.stage_def(run, run.stage)
  local target_stage = def and def.rework_stage
  if not target_stage or not run.stages[target_stage] then
    return nil, nil, ("stage '%s' does not declare a rework_stage"):format(tostring(run.stage))
  end
  local cur_st = run.stages[run.stage]
  if not cur_st or cur_st.status == "pending" then
    return nil, nil, ("cannot rework stage '%s' while status is 'pending' (run the audit stage first)"):format(run.stage)
  end
  if cur_st.status == "approved" then
    return nil, nil, ("cannot rework stage '%s': already approved"):format(run.stage)
  end
  return target_stage, cur_st, nil
end

---Single canonical predicate for whether the current stage can transition back to its `rework_stage`.
---@param run table|nil
---@return boolean, string|nil rework_stage
function M.can_rework(run)
  local target_stage = M.validate_rework(run)
  return target_stage ~= nil, target_stage
end

---Pure state-transition evaluation when a stage Agent process exits.
---@param ctx { stage: string, is_audit: boolean, start_snapshot?: string, after_snapshot?: string, exit_code?: integer, ev_ok?: boolean, ev_reason?: string }
---@return { status: string, note: string, round_status: string, modified_tree: boolean, notify_msg: string, notify_level: integer }
function M.evaluate_exit(ctx)
  local stage = ctx.stage
  local after_snap = ctx.after_snapshot
  local start_snap = ctx.start_snapshot
  local snap_timed_out = after_snap == "timeout"
  local tree_modified = ctx.is_audit
    and not snap_timed_out
    and type(start_snap) == "string"
    and start_snap ~= ""
    and start_snap ~= "nogit"
    and start_snap ~= "timeout"
    and type(after_snap) == "string"
    and after_snap ~= "nogit"
    and after_snap ~= start_snap

  if ctx.exit_code ~= 0 then
    local note = "agent exited with code " .. tostring(ctx.exit_code)
      .. (snap_timed_out and " [snapshot timed out]" or "")
      .. (tree_modified and (" [WARNING: tree modified " .. start_snap .. " -> " .. tostring(after_snap) .. "]") or "")
    return {
      status = "needs_attention",
      note = note,
      round_status = "needs_attention",
      modified_tree = tree_modified,
      notify_msg = ("stage '%s' exited with code %s — human takeover needed"):format(stage, tostring(ctx.exit_code)),
      notify_level = vim.log.levels.WARN,
    }
  end

  if ctx.ev_ok and not (ctx.is_audit and (tree_modified or snap_timed_out)) then
    return {
      status = "awaiting_approval",
      note = "agent exited cleanly — ready for human review",
      round_status = "awaiting_approval",
      modified_tree = false,
      notify_msg = ("stage '%s' finished cleanly — review artifact and run :AgentPowersApprove (or :AgentPowersAudit for another fresh round)"):format(stage),
      notify_level = vim.log.levels.INFO,
    }
  end

  local note_parts = {}
  if not ctx.ev_ok then
    note_parts[#note_parts + 1] = "agent exited cleanly without stage evidence: " .. tostring(ctx.ev_reason)
  end
  if snap_timed_out then
    note_parts[#note_parts + 1] = "working-tree snapshot timed out — inspect `git status` manually before approving"
  elseif tree_modified then
    note_parts[#note_parts + 1] = ("WARNING: working tree changed during read-only audit (%s -> %s)"):format(
      start_snap,
      tostring(after_snap)
    )
  end

  local notify_msg
  if snap_timed_out then
    notify_msg = ("stage '%s' flagged (needs_attention): working-tree snapshot timed out — inspect `git status` and run :AgentPowersMarkReady"):format(stage)
  elseif tree_modified then
    notify_msg = ("stage '%s' blocked (needs_attention): working tree changed during read-only audit (%s -> %s) — inspect `git diff` before approving or run :AgentPowersMarkReady!"):format(
      stage,
      start_snap,
      tostring(after_snap)
    )
  else
    notify_msg = ("stage '%s' exited cleanly, but evidence is missing (%s) — add real output or run :AgentPowersMarkReady! to force override"):format(
      stage,
      tostring(ctx.ev_reason)
    )
  end

  return {
    status = "needs_attention",
    note = table.concat(note_parts, " | "),
    round_status = "needs_attention",
    modified_tree = tree_modified,
    notify_msg = notify_msg,
    notify_level = vim.log.levels.WARN,
  }
end

---Validate that the current stage can be marked ready for human approval.
---@param run table|nil
---@return table|nil st, string|nil err
function M.validate_mark_ready(run)
  if not run or run.status ~= "active" then
    return nil, "no active workflow run"
  end
  local st = run.stages[run.stage]
  if not st or (st.status ~= "running" and st.status ~= "needs_attention") then
    return nil, ("stage '%s' in status '%s' cannot transition to awaiting_approval"):format(
      run.stage,
      tostring(st and st.status)
    )
  end
  return st, nil
end

---Validate stage approval eligibility under the single human-gate policy.
---Returns `bypassed_gate_reason` when `opts.force` explicitly skipped `awaiting_approval` so callers
---record a single unified override entry on the workflow run.
---@param run table|nil
---@param opts? { force?: boolean }
---@return table|nil def, table|nil st, string|nil bypassed_gate_reason, string|nil err
function M.validate_approve(run, opts)
  opts = opts or {}
  if not run then
    return nil, nil, nil, "no workflow run found for current project"
  end
  if run.status ~= "active" then
    return nil, nil, nil, ("cannot approve workflow in status '%s' (must be active)"):format(run.status)
  end
  local cur = run.stage
  local st = run.stages[cur]
  local def = config.stage_def(run, cur)
  if not st or st.status == "pending" then
    return nil, nil, nil, ("gate blocked: stage '%s' is 'pending' (run the stage before approving)"):format(cur)
  end
  if not M.can_approve(run, def, st, opts.force) then
    return nil, nil, nil, ("gate blocked: stage '%s' is '%s' (must be 'awaiting_approval' before approval; run :AgentPowersMarkReady or wait for stage completion)"):format(
      cur,
      tostring(st.status)
    )
  end
  local bypassed_gate = nil
  if opts.force and M.stage_requires_gate(def) and st.status ~= "awaiting_approval" and st.status ~= "running" then
    bypassed_gate = ("forced approval bypassing gate from status '%s'"):format(tostring(st.status))
  end
  return def, st, bypassed_gate, nil
end

---Single canonical override audit recorder for both `mark_ready({ force = true })` and `approve({ force = true })`.
---@param run table
---@param stage_name string
---@param st table
---@param reason string
---@param note? string
---@return table entry
function M.record_gate_override(run, stage_name, st, reason, note)
  local actor = vim.env.USER or vim.env.USERNAME or "human"
  local entry = {
    stage = stage_name,
    by = actor,
    at = os.time(),
    missing = tostring(reason or "unknown"),
    note = (type(note) == "string" and note ~= "") and note or nil,
  }
  st.forced_evidence = entry
  run.gate_overrides = run.gate_overrides or {}
  run.gate_overrides[#run.gate_overrides + 1] = entry
  return entry
end

return M
