local M = {}

M.STAGES = { "plan", "implement", "review", "verify" }

M.STAGE_ROLE = {
  plan = "planner",
  implement = "coder",
  review = "reviewer",
  verify = "tester",
}

M.defaults = {
  -- Map workflow roles to agent-buffer profile names.
  -- nil means auto-resolve from agent-buffer's configured profiles.
  roles = {
    planner = nil,
    coder = nil,
    reviewer = nil, -- auto-picks a different runnable profile when available
    tester = nil,
  },
  -- Plain Markdown artifact filenames relative to project root.
  artifacts = {
    plan = "plan.md",
    review = "review.md",
    uat = "uat.md",
  },
  -- Always require explicit human confirmation before advancing stages.
  require_approval = true,
  -- Open stage agents in a vertical split by default.
  split = "vertical",
}

M.options = vim.deepcopy(M.defaults)

function M.setup(opts)
  M.options = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts or {})
  return M.options
end

---Resolve the next stage in the fixed workflow, or "done" after verify.
---@param stage string
---@return string
function M.next_stage(stage)
  for i, s in ipairs(M.STAGES) do
    if s == stage then
      return M.STAGES[i + 1] or "done"
    end
  end
  return "done"
end

---Check whether a stage name is valid.
---@param stage string
---@return boolean
function M.is_valid_stage(stage)
  for _, s in ipairs(M.STAGES) do
    if s == stage then
      return true
    end
  end
  return false
end

return M
