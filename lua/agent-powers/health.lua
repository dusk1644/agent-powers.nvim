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

  local main_prof, main_err = runtime.resolve_profile("main")
  local worker_prof, worker_err = runtime.resolve_profile("worker")
  local helper_prof, helper_err = runtime.resolve_profile("helper")
  local auditor_prof, auditor_err = runtime.resolve_profile("auditor", main_prof)
  local wiki_prof, wiki_err = runtime.resolve_profile("wiki")
  local function report_role(label, prof, err, fallback)
    if prof then
      health.info(("%-7s -> %s"):format(label, prof))
    elseif err then
      health.warn(("%-7s configuration issue: %s"):format(label, tostring(err)))
    else
      health.info(("%-7s -> %s"):format(label, fallback))
    end
  end
  report_role("main", main_prof, main_err, "none")
  report_role("worker", worker_prof, worker_err, "auto")
  report_role("helper", helper_prof, helper_err, "auto")
  report_role("auditor", auditor_prof, auditor_err, "none")
  report_role("wiki", wiki_prof, wiki_err, "auto")
  local watcher_prof, watcher_err = runtime.resolve_watcher(main_prof)
  local raw_pol = type(config.options.watch) == "table" and config.options.watch.policy or nil
  local watch_pol = require("agent-powers.watch").effective_policy()
  if raw_pol ~= nil and not config.is_valid_policy(raw_pol) then
    health.warn(("watch.policy '%s' is invalid (expected 'auto' or 'allow_all'); falling back to 'auto'"):format(tostring(raw_pol)))
  end
  if watcher_prof then
    health.info(("watch   -> watcher=%s, policy=%s"):format(tostring(watcher_prof), tostring(watch_pol)))
  elseif watcher_err then
    health.warn("watch configuration issue: " .. tostring(watcher_err))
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
