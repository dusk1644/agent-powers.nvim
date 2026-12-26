local M = {}

M.STAGES = { "spec", "implement", "audit" }

M.STAGE_ROLE = {
  spec = "main",
  implement = "main",
  audit = "auditor",
  fix = "main",
  reaudit = "auditor",
}

M.AUDIT_ANGLES = {
  all = "Full-spectrum audit: spec compliance, correctness, edge cases, regressions, architecture, and security",
  spec_compliance = "Spec compliance: verify every requirement, non-goal, boundary, and acceptance criterion in the spec",
  correctness = "Correctness: logic bugs, race conditions, error paths, state invariants, and boundary cases",
  regression = "Regression & compatibility: broken existing behavior, cross-platform paths/encodings, and API contracts",
  architecture = "Architecture & restraint: layering boundaries, unnecessary complexity, and maintainability",
  security = "Security & safety: permissions, path traversal, destructive writes, and credential handling",
}

M.PRESETS = {
  sdd = {
    description = "Spec-Driven, Audit-Centered: Spec -> Implement -> Fresh-Context Audit Loop",
    stages = {
      {
        name = "spec",
        role = "main",
        artifact_key = "spec",
        prompt = "You are running the SDD Exploration & Specification stage in `{root}`.\n"
          .. "Goal: {goal}\n"
          .. "1. Inspect the existing codebase, conventions, tests, and constraints first.\n"
          .. "2. Surface ambiguities, trade-offs, and hidden impacts; ask concise, high-value clarifying questions if anything is unclear.\n"
          .. "3. Write a crisp, verifiable specification into `{artifact}` covering Why & Goal, Non-Goals & Boundaries, Requirements & Acceptance Criteria, Technical Plan, and Verification Commands.\n"
          .. "Do NOT edit production code during this stage. Stop after updating `{artifact}` and wait for explicit human approval.",
      },
      {
        name = "implement",
        role = "main",
        artifact_key = "spec",
        prompt = "You are the continuous Implementation Agent in `{root}`.\n"
          .. "Goal: {goal}\n"
          .. "Read the approved specification in `{artifact}` (and `{feedback_artifact}` if rework findings exist).\n"
          .. "Implement the changes cleanly and minimally with continuous context, run the relevant automated tests, and fix any failures.\n"
          .. "Report modified files and exact test results when finished.",
      },
      {
        name = "audit",
        role = "auditor",
        artifact_key = "audit",
        avoid_role = "main",
        fresh_context = true,
        repeatable = true,
        rework_stage = "implement",
        prompt = "You are an independent Fresh-Context Code Auditor (Round #{round}, Snapshot `{snapshot}`) for `{root}`.\n"
          .. "You have zero prior conversation history by design — do not assume the implementation is right.\n"
          .. "Goal: {goal}\n"
          .. "Audit focus: {angle_desc}\n"
          .. "Ground truth: read `{prev_artifact}` and inspect the actual codebase, `git diff`, and runnable tests.\n"
          .. "STRICTLY READ-ONLY: do NOT modify repository code.\n"
          .. "Write only concrete, evidence-backed findings (severity, category, file:line, evidence, spec reference, suggested fix) into `{artifact}`, and conclude with whether this snapshot has converged (no new high/medium issues).",
      },
    },
  },
  audit = {
    description = "Independent Fresh-Context Audit: Audit -> Fix -> Convergence Re-Audit",
    stages = {
      {
        name = "audit",
        role = "auditor",
        artifact_key = "audit",
        fresh_context = true,
        repeatable = true,
        prompt = "You are an independent Fresh-Context Code Auditor (Round #{round}, Snapshot `{snapshot}`) for `{root}`.\n"
          .. "Scope / Goal: {goal}\n"
          .. "Audit focus: {angle_desc}\n"
          .. "Inspect the actual codebase, documentation, `git diff`, and test results with zero prior assumptions.\n"
          .. "STRICTLY READ-ONLY: do NOT modify repository code.\n"
          .. "Write only concrete, evidence-backed findings into `{artifact}`.",
      },
      {
        name = "fix",
        role = "main",
        artifact_key = "audit",
        prompt = "You are the Implementation Agent in `{root}`.\n"
          .. "Review the verified findings in `{prev_artifact}` (goal: {goal}).\n"
          .. "Validate each finding against the real code, apply minimal fixes for genuine issues, add regression tests, and run the test suite.\n"
          .. "Summarize fixed items, any rejected false positives with proof, and test results.",
      },
      {
        name = "reaudit",
        role = "auditor",
        artifact_key = "audit",
        avoid_role = "main",
        fresh_context = true,
        repeatable = true,
        rework_stage = "fix",
        prompt = "You are a brand-new Fresh-Context Convergence Auditor (Round #{round}, Snapshot `{snapshot}`) for `{root}`.\n"
          .. "Goal: {goal}\n"
          .. "Audit focus: {angle_desc}\n"
          .. "Re-audit the updated snapshot against prior findings in `{prev_artifact}`, docs, and real tests without trusting previous claims.\n"
          .. "STRICTLY READ-ONLY: do NOT modify repository code.\n"
          .. "Write remaining/new evidence-backed findings and your convergence assessment into `{artifact}`.",
      },
    },
  },
}

M.defaults = {
  -- Default workflow preset name: "sdd" (Spec -> Implement -> Fresh-Context Audit) or "audit" (Audit -> Fix -> Re-Audit),
  -- or any custom linear workflow declared in `workflows`.
  default_workflow = "sdd",
  -- Declarative custom linear workflows:
  -- workflows = {
  --   bugfix = {
  --     description = "Reproduce -> Fix -> Fresh-Context Audit",
  --     stages = {
  --       { name = "reproduce", role = "main", artifact = "repro.md" },
  --       { name = "fix", role = "main", artifact = "repro.md" },
  --       { name = "audit", role = "auditor", artifact_key = "audit", avoid_role = "main", fresh_context = true, repeatable = true, rework_stage = "fix" },
  --     },
  --   },
  -- }
  workflows = {},
  -- Map workflow roles to agent-buffer profile names.
  -- nil means auto-resolve from agent-buffer's runnable profiles.
  -- Legacy role keys (planner/coder/reviewer/tester) are still honored as fallbacks if provided.
  roles = {
    main = nil,    -- Spec exploration + continuous single-agent implementation
    auditor = nil, -- Fresh-context independent audit (auto-picks a different runnable CLI when available)
  },
  -- Plain Markdown artifact filenames relative to project root.
  artifacts = {
    spec = "spec.md",
    audit = "audit-round-{round}.md",
  },
  -- Default focus angle for fresh-context audit rounds ("all", "spec_compliance", "correctness", "regression", "architecture", "security").
  default_audit_angle = "all",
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

local function normalize_stage_def(raw)
  if type(raw) == "string" and raw ~= "" then
    return {
      name = raw,
      role = M.STAGE_ROLE[raw] or "main",
      artifact_key = (raw == "audit" or raw == "reaudit") and "audit" or "spec",
      fresh_context = (raw == "audit" or raw == "reaudit") and true or false,
      repeatable = (raw == "audit" or raw == "reaudit") and true or false,
    }
  end
  if type(raw) ~= "table" or type(raw.name) ~= "string" or raw.name == "" then
    return nil
  end
  return {
    name = raw.name,
    role = (type(raw.role) == "string" and raw.role ~= "") and raw.role or (M.STAGE_ROLE[raw.name] or "main"),
    artifact = (type(raw.artifact) == "string" and raw.artifact ~= "") and raw.artifact or nil,
    artifact_key = (type(raw.artifact_key) == "string" and raw.artifact_key ~= "") and raw.artifact_key or nil,
    prompt = raw.prompt,
    avoid_role = (type(raw.avoid_role) == "string" and raw.avoid_role ~= "") and raw.avoid_role or nil,
    fresh_context = raw.fresh_context == true,
    repeatable = raw.repeatable == true,
    rework_stage = (type(raw.rework_stage) == "string" and raw.rework_stage ~= "") and raw.rework_stage or nil,
    gate = raw.gate,
  }
end

---List all available workflow names (built-in presets + user-defined custom linear workflows).
---@return string[]
function M.list_workflows()
  local seen = {}
  local names = {}
  for name, _ in pairs(M.PRESETS) do
    seen[name] = true
    names[#names + 1] = name
  end
  if type(M.options.workflows) == "table" then
    for name, def in pairs(M.options.workflows) do
      if type(name) == "string" and name ~= "" and type(def) == "table" and not seen[name] then
        seen[name] = true
        names[#names + 1] = name
      end
    end
  end
  table.sort(names)
  return names
end

---Resolve and validate a linear workflow definition by name.
---@param name? string
---@return table|nil workflow, string|nil err
function M.get_workflow(name)
  name = (type(name) == "string" and name ~= "") and name or (M.options.default_workflow or "sdd")
  local raw = (type(M.options.workflows) == "table" and M.options.workflows[name]) or M.PRESETS[name]
  if type(raw) ~= "table" then
    return nil, ("unknown workflow '%s' (available: %s)"):format(name, table.concat(M.list_workflows(), ", "))
  end
  local raw_stages = raw.stages or raw
  if type(raw_stages) ~= "table" or #raw_stages == 0 then
    return nil, ("workflow '%s' must define a non-empty linear stages list"):format(name)
  end
  local stages = {}
  local seen = {}
  for idx, entry in ipairs(raw_stages) do
    local norm = normalize_stage_def(entry)
    if not norm then
      return nil, ("workflow '%s' has invalid stage definition at index %d"):format(name, idx)
    end
    if seen[norm.name] then
      return nil, ("workflow '%s' has duplicate stage name '%s'"):format(name, norm.name)
    end
    seen[norm.name] = true
    stages[#stages + 1] = norm
  end
  return {
    name = name,
    description = type(raw.description) == "string" and raw.description or "",
    stages = stages,
  }, nil
end

---Resolve ordered stage definitions for a run record or workflow name.
---@param run_or_name? table|string
---@return table[]
function M.resolve_stages(run_or_name)
  if type(run_or_name) == "table" then
    if type(run_or_name.stage_defs) == "table" and #run_or_name.stage_defs > 0 then
      return run_or_name.stage_defs
    end
    local wf = M.get_workflow(run_or_name.workflow or M.options.default_workflow or "sdd")
    if wf then
      return wf.stages
    end
  elseif type(run_or_name) == "string" then
    local wf = M.get_workflow(run_or_name)
    if wf then
      return wf.stages
    end
  end
  return M.PRESETS.sdd.stages
end

---Return ordered stage names for a run record or workflow name.
---@param run_or_name? table|string
---@return string[]
function M.stage_names(run_or_name)
  local defs = M.resolve_stages(run_or_name)
  local out = {}
  for _, d in ipairs(defs) do
    out[#out + 1] = d.name
  end
  return out
end

---Look up a stage definition by name within a run or workflow.
---@param run_or_name? table|string
---@param stage_name string
---@return table|nil def, integer|nil index
function M.stage_def(run_or_name, stage_name)
  local defs = M.resolve_stages(run_or_name)
  for i, d in ipairs(defs) do
    if d.name == stage_name then
      return d, i
    end
  end
  return nil, nil
end

---Resolve the relative artifact filename for a stage definition (supports `{round}` interpolation).
---@param def table|nil
---@param stage_name? string
---@param round? integer
---@return string
function M.artifact_filename(def, stage_name, round)
  local arts = M.options.artifacts or M.defaults.artifacts
  local raw = nil
  if type(def) == "table" then
    if type(def.artifact) == "string" and def.artifact ~= "" then
      raw = def.artifact
    elseif type(def.artifact_key) == "string" and arts[def.artifact_key] then
      raw = arts[def.artifact_key]
    end
  end
  if not raw then
    if stage_name == "audit" or stage_name == "reaudit" then
      raw = arts.audit
    elseif stage_name == "spec" or stage_name == "implement" or not stage_name then
      raw = arts.spec
    else
      raw = stage_name .. ".md"
    end
  end
  local rnum = math.max(1, tonumber(round) or 1)
  return (raw:gsub("{round}", tostring(rnum)))
end

---Resolve the next stage in the workflow, or "done" after the last stage.
---@param stage string
---@param run_or_name? table|string
---@return string
function M.next_stage(stage, run_or_name)
  local names = M.stage_names(run_or_name)
  for i, s in ipairs(names) do
    if s == stage then
      return names[i + 1] or "done"
    end
  end
  return "done"
end

return M
