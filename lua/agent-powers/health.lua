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
  local defs = config.resolve_stages(active_run or wf_label)
  local role_profiles = {}
  for _, def in ipairs(defs) do
    local avoid_prof = def.avoid_role and role_profiles[def.avoid_role] or nil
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
