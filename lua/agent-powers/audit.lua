-- Fresh-context audit round planning, heterogeneous profile avoidance, and round history bookkeeping.

local config = require("agent-powers.config")
local docs = require("agent-powers.docs")
local runtime = require("agent-powers.runtime")

local M = {}

---Return a path filter that excludes generated audit report artifacts from Git snapshots.
---@param run table
---@return fun(rel: string): boolean
function M.audit_ignore_fn(run)
  return function(rel)
    return docs.is_audit_report_name(rel, run)
  end
end

---Resolve the CLI profile that a stage with `avoid_role` should avoid for heterogeneous auditing.
---@param run table
---@param def table|nil
---@return string|nil
function M.find_avoid_profile(run, def)
  local avoid_role = def and def.avoid_role
  if not avoid_role then
    return nil
  end
  for _, d in ipairs(config.resolve_stages(run) or {}) do
    if d.role == avoid_role then
      local st = run.stages and run.stages[d.name]
      if st and st.profile then
        return st.profile
      end
    end
  end
  return runtime.resolve_profile(avoid_role)
end

---Pure in-memory audit round planning (zero state mutation, zero disk writes).
---@param run table
---@param stage string
---@param def table
---@param st table
---@param opts table
---@return integer round_num, string|nil snapshot, string|nil angle
function M.plan_round(run, stage, def, st, opts)
  local round_num = st.round or 0
  if not def.fresh_context then
    return round_num, nil, nil
  end
  round_num = math.max(tonumber(run.audit_round_seq) or 0, round_num) + 1
  local max_probe = 10000
  for _ = 1, max_probe do
    local cur_path = docs.artifact_path(stage, run.root, run, round_num)
    if vim.fn.filereadable(cur_path) ~= 1 then
      break
    end
    local next_path = docs.artifact_path(stage, run.root, run, round_num + 1)
    if next_path == cur_path then
      break
    end
    round_num = round_num + 1
  end
  local snapshot = runtime.capture_snapshot(run.root, M.audit_ignore_fn(run))
  local angle = (type(opts.angle) == "string" and opts.angle ~= "")
      and opts.angle
    or (config.options.default_audit_angle or "full")
  return round_num, snapshot, angle
end

---Append a fresh-context audit round entry and supersede any previously open round for the same stage.
---@param run table
---@param stage string
---@param def table
---@param info table
---@param status_val string
function M.record_round_entry(run, stage, def, info, status_val)
  if not def.fresh_context then
    return
  end
  run.audit_rounds = run.audit_rounds or {}
  for _, prev_entry in ipairs(run.audit_rounds) do
    if prev_entry.stage == stage and (prev_entry.status == "running" or prev_entry.status == "awaiting_approval") then
      prev_entry.status = "superseded"
    end
  end
  run.audit_rounds[#run.audit_rounds + 1] = {
    round = info.round_num,
    stage = stage,
    profile = info.profile,
    angle = info.angle,
    snapshot = info.snapshot,
    artifact = info.artifact_file,
    started_at = info.started_at,
    status = status_val,
  }
end

---Update the latest recorded audit round entry for `stage_name`.
---@param run table
---@param stage_name string
---@param new_status string
---@param modified_tree? boolean
function M.update_latest_status(run, stage_name, new_status, modified_tree)
  if type(run.audit_rounds) ~= "table" or #run.audit_rounds == 0 then
    return
  end
  for i = #run.audit_rounds, 1, -1 do
    local entry = run.audit_rounds[i]
    if entry.stage == stage_name then
      entry.status = new_status
      if modified_tree ~= nil then
        entry.modified_tree = modified_tree
      end
      return
    end
  end
end

---Mark the latest open audit round entry as reworked when returning to `rework_stage`.
---@param run table
---@param stage_name string
function M.mark_reworked(run, stage_name)
  if type(run.audit_rounds) ~= "table" then
    return
  end
  for i = #run.audit_rounds, 1, -1 do
    local entry = run.audit_rounds[i]
    if entry.stage == stage_name and (entry.status == "running" or entry.status == "awaiting_approval") then
      entry.status = "reworked"
      return
    end
  end
end

return M
