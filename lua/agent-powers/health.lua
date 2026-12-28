local config = require("agent-powers.config")
local runtime = require("agent-powers.runtime")
local skills = require("agent-powers.skills")
local state = require("agent-powers.state")

local M = {}

function M.check()
  local health = vim.health

  health.start("agent-powers.nvim Runtime")
  if pcall(require, "agent-buffer") then
    health.ok("agent-buffer.nvim runtime available")
  else
    health.error("agent-buffer.nvim is missing (required runtime)")
  end

  local runnable, default_prof = runtime.available_profiles()
  if #runnable > 0 then
    health.ok("Runnable CLI profiles: " .. table.concat(runnable, ", ") .. " (default: " .. tostring(default_prof) .. ")")
  else
    health.warn("No runnable CLI Agent profiles detected via agent-buffer.nvim")
  end

  health.start("Workflow Role Mapping")
  local active_run = state.get()
  local wf_label = (active_run and active_run.workflow) or config.options.default_workflow or "sdd"
  health.info("Available workflows: " .. table.concat(config.list_workflows(), ", ") .. " (inspecting: " .. wf_label .. ")")
  local defs, defs_err = config.resolve_stages(active_run or wf_label)
  if not defs then
    health.error("Invalid workflow configuration: " .. tostring(defs_err))
    defs = {}
  end
  if type(config.options.workflows) == "table" then
    for wf_name in pairs(config.options.workflows) do
      local _, custom_err = config.get_workflow(wf_name)
      if custom_err then
        health.error(("Custom workflow '%s' invalid: %s"):format(tostring(wf_name), tostring(custom_err)))
      end
    end
  end
  local role_profiles = {}
  -- Resolve non-avoided roles first (e.g. main) so audit-first workflows match runtime heterogeneous routing
  for _, def in ipairs(defs) do
    if not def.avoid_role and not role_profiles[def.role] then
      local prof = runtime.resolve_profile(def.role)
      if prof then
        role_profiles[def.role] = prof
      end
    end
  end
  for _, def in ipairs(defs) do
    local avoid_prof = def.avoid_role and (role_profiles[def.avoid_role] or runtime.resolve_profile(def.avoid_role)) or nil
    local prof = runtime.resolve_profile(def.role, avoid_prof)
    if prof and not role_profiles[def.role] then
      role_profiles[def.role] = prof
    end
    health.info(("%-10s (%-8s) -> %s"):format(def.name, def.role, tostring(prof or "none")))
  end
  local main_prof = role_profiles.main or runtime.resolve_profile("main")
  local auditor_prof = role_profiles.auditor or runtime.resolve_profile("auditor", main_prof)
  if main_prof and auditor_prof and main_prof ~= auditor_prof then
    health.ok(("Heterogeneous fresh-context audit active (%s implements, %s audits)"):format(main_prof, auditor_prof))
  else
    health.info("Single-profile mode (fresh-context audit spawns a clean isolated session; install a second CLI for cross-model auditing)")
  end
  if auditor_prof then
    local resume_flags = runtime.profile_resume_flags(auditor_prof)
    if #resume_flags > 0 then
      health.warn(
        ("Auditor profile '%s' includes session-resume flag(s) (%s): fresh-context blind audits may resume prior CLI history"):format(
          auditor_prof,
          table.concat(resume_flags, ", ")
        )
      )
    end
  end

  health.start("Built-in Skills")
  local builtin = skills.builtin()
  health.ok(("Bundled skills: %d"):format(#builtin))
  for _, target in ipairs(skills.targets("all")) do
    local statuses = skills.status(target.dir)
    local up = 0
    for _, s in ipairs(statuses) do
      if s.up_to_date then
        up = up + 1
      end
    end
    if up == #builtin and #builtin > 0 then
      health.ok(("[%s] %d/%d skills up to date (%s)"):format(target.scope, up, #builtin, target.dir))
    else
      health.info(("[%s] %d/%d skills synced (%s) — run :AgentPowersSyncSkills"):format(target.scope, up, #builtin, target.dir))
    end
  end

  health.start("Active Workflow Runs")
  local storage = config.options.audit_storage or config.defaults.audit_storage or "state"
  if storage == "state" then
    health.ok("Audit report storage: state-isolated (" .. state.audit_dir_path(state.project_root()) .. ")")
  elseif storage == "project" then
    health.info("Audit report storage: project root (auto-excluded from blind truth-doc discovery and Git snapshots)")
  else
    health.warn(("Invalid audit_storage = %s (expected 'state' or 'project')"):format(vim.inspect(storage)))
  end
  local runs = state.list()
  health.info("Stored runs: " .. tostring(#runs))
  local cur = state.get()
  if cur then
    health.ok(("Current project run %s: stage=%s status=%s"):format(cur.id, cur.stage, cur.status))
  else
    health.info("No workflow run for current project")
  end
end

return M
