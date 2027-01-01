-- Read-only `:checkhealth agent-powers` diagnostic check.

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

  health.start("Workflow Configuration & Role Mapping")
  local default_wf = config.options.default_workflow or "sdd"
  local _, wf_err = config.get_workflow(default_wf)
  if wf_err then
    health.error("Invalid default_workflow: " .. tostring(wf_err))
  else
    health.ok(("Workflows: %s (default: %s, mode: %s, profile: %s)"):format(
      table.concat(config.list_workflows(), ", "),
      default_wf,
      tostring(config.options.mode or "preset"),
      tostring(config.options.profile or "collaborative")
    ))
  end

  local main_prof = runtime.resolve_profile("main")
  local worker_prof = runtime.resolve_profile("worker")
  local helper_prof = runtime.resolve_profile("helper")
  local auditor_prof = runtime.resolve_profile("auditor", main_prof)
  health.info(("main    -> %s"):format(tostring(main_prof or "none")))
  health.info(("worker  -> %s"):format(tostring(worker_prof or "auto")))
  health.info(("helper  -> %s"):format(tostring(helper_prof or "auto")))
  health.info(("auditor -> %s"):format(tostring(auditor_prof or "none")))
  local lk_res, lk_err = runtime.resolve_latchkey()
  if lk_res then
    health.info(("latchkey -> doer=%s, watcher=%s, policy=%s"):format(
      tostring(lk_res.doer),
      tostring(lk_res.watcher),
      tostring(lk_res.policy)
    ))
  elseif lk_err then
    health.warn("latchkey configuration issue: " .. tostring(lk_err))
  end

  if main_prof and auditor_prof and main_prof ~= auditor_prof then
    health.ok(("Heterogeneous fresh-context audit active (%s main, %s auditor)"):format(main_prof, auditor_prof))
  else
    health.info("Single-profile mode (fresh-context audit spawns an isolated session; install a second CLI for cross-model auditing)")
  end
  if auditor_prof then
    local resume_flags = runtime.profile_resume_flags(auditor_prof)
    if #resume_flags > 0 then
      health.warn(
        ("Auditor profile '%s' includes session-resume flag(s) (%s): fresh-context audits strip them automatically (`fresh = true`), but plain opens will still resume prior history"):format(
          auditor_prof,
          table.concat(resume_flags, ", ")
        )
      )
    end
  end

  health.start("Skills & User Workflows")
  local user_wf = config.validate_user_workflows()
  if #user_wf.ordered > 0 then
    local unames = {}
    for _, wf in ipairs(user_wf.ordered) do
      unames[#unames + 1] = wf.name
    end
    health.ok(("User workflows (%d): %s (%s)"):format(#unames, table.concat(unames, ", "), config.user_workflows_dir()))
  else
    health.info("No user workflows configured in " .. config.user_workflows_dir())
  end
  for _, werr in ipairs(user_wf.errors or {}) do
    health.error("Invalid user workflow: " .. tostring(werr))
  end

  local bundled = skills.collect({ include_runtime = true })
  local names = {}
  for _, sk in ipairs(bundled) do
    names[#names + 1] = sk.name
  end
  health.ok(("Discovered skills (%d): %s"):format(#bundled, table.concat(names, ", ")))
  for _, target in ipairs(skills.targets("detected")) do
    local statuses = skills.status(target.dir, { include_runtime = true })
    local up = 0
    for _, s in ipairs(statuses) do
      if s.up_to_date then
        up = up + 1
      end
    end
    if up == #bundled and #bundled > 0 then
      health.ok(("[%s] %d/%d skills up to date (%s)"):format(target.scope, up, #bundled, target.dir))
    else
      health.info(("[%s] %d/%d skills installed (%s) — run :AgentPowersLinkSkills"):format(target.scope, up, #bundled, target.dir))
    end
  end

  health.start("Audit Storage")
  local storage = config.options.audit_storage or config.defaults.audit_storage or "state"
  if storage == "state" then
    health.ok("Audit report storage: state-isolated (" .. state.audit_dir_path(state.project_root()) .. ")")
  elseif storage == "project" then
    health.info("Audit report storage: project root")
  else
    health.warn(("Invalid audit_storage = %s (expected 'state' or 'project')"):format(vim.inspect(storage)))
  end
end

return M
