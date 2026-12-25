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
  local coder = runtime.resolve_profile("coder")
  for _, stage in ipairs(config.STAGES) do
    local role = config.STAGE_ROLE[stage]
    local prof = runtime.resolve_profile(role, stage == "review" and coder or nil)
    health.info(("%-10s (%-8s) -> %s"):format(stage, role, tostring(prof or "none")))
  end
  local reviewer = runtime.resolve_profile("reviewer", coder)
  if coder and reviewer and coder ~= reviewer then
    health.ok(("Heterogeneous cross-review active (%s implements, %s reviews)"):format(coder, reviewer))
  else
    health.info("Single-profile mode (install a second CLI Agent or configure roles.reviewer for cross-model review)")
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
