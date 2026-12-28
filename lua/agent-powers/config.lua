local presets = require("agent-powers.presets")

local M = {}

local FULL_AUDIT_ANGLE = "Full Project Audit across 3 layers: (1) Product Direction (right thing, boundaries, justified complexity), (2) Architecture & Structure (module responsibilities, coupling, monoliths, maintainability), (3) Simplicity, Consistency & Implementation Quality (mature reuse, doc-vs-code alignment, reliability, tests)"

M.AUDIT_ANGLES = {
  full = FULL_AUDIT_ANGLE,
  all = FULL_AUDIT_ANGLE,
  spec_compliance = "Spec & docs alignment: verify requirements, non-goals, boundaries, and checklist items against real behavior",
  correctness = "Correctness: logic bugs, race conditions, error paths, state invariants, and boundary cases",
  regression = "Regression & compatibility: broken existing behavior, cross-platform paths/encodings, and API contracts",
  architecture = "Architecture & restraint: layering boundaries, unnecessary complexity, coupling, and maintainability",
  security = "Security & safety: permissions, path traversal, destructive writes, and credential handling",
}

-- Product truth and engineering-constraint docs auto-discovered for prompts.
-- Planning scratch files (e.g. plan.md, roadmap.md) and audit logs are deliberately absent:
-- they are process artifacts, not project truth, and would anchor blind audits on in-flight work.
M.DEFAULT_DOC_CANDIDATES = {
  "README.md",
  "product.md",
  "spec.md",
  "AGENTS.md",
  "agents.md",
  "checklist.md",
  "architecture.md",
  "conventions.md",
  "schema.md",
  "wiki/schema.md",
  "wiki/index.md",
  ".avim/README.md",
  ".avim/spec.md",
  ".avim/agents.md",
  ".avim/checklist.md",
  ".avim/architecture.md",
  ".avim/conventions.md",
}

M.PRESETS = presets.PRESETS

M.defaults = {
  -- Default workflow preset name: "sdd" (Spec -> Implement -> Fresh-Context Audit),
  -- "audit" (Audit -> Fix -> Re-Audit), "wiki" (LLM Wiki: Ingest -> Query -> Blind Lint),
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
  roles = {
    main = nil,    -- Spec exploration + continuous single-agent implementation
    auditor = nil, -- Fresh-context independent audit (auto-picks a different runnable CLI when available)
  },
  -- Plain Markdown artifact filenames.
  artifacts = {
    spec = "spec.md",
    audit = "audit-round-{round}.md",
    wiki_log = "wiki/log.md",
    wiki_index = "wiki/index.md",
  },
  -- Where fresh-context audit reports are stored:
  --   "state"   (default) = isolated outside the repository under stdpath("state")/agent-powers/audits/<hash>/
  --                         so blind auditors cannot accidentally read prior rounds from the working tree
  --   "project"           = inside the project root (still excluded from auto-discovered truth docs & Git snapshots)
  audit_storage = "state",
  -- Multi-dimensional project truth docs (README, product/spec, AGENTS, checklist, architecture, etc.).
  -- When nil (default), agent-powers auto-discovers existing Markdown truth docs in project root, .avim/,
  -- decisions/, and .avim/decisions/ while automatically excluding previous audit-round reports.
  docs = nil,
  -- Optional relative paths or Lua patterns to exclude from auto-discovered truth docs.
  exclude_docs = {},
  -- Bounds for auto-discovered truth docs so large repos never bloat prompts.
  max_docs = 20,
  max_doc_bytes = 65536,
  -- North-star brief injected into every blind Fresh-Context Full Project Audit round.
  audit_brief = "Evaluate Product Direction, Architecture & Structure, and Implementation Quality objectively and critically. Do not assume existing decisions are right, and do not refactor purely to reduce line counts — distinguish unjustified complexity from clean, self-contained engineering.",
  -- Default focus for fresh-context audit rounds ("full" = unrestricted whole-project blind audit; optional targeted angles also supported).
  default_audit_angle = "full",
  -- Always require explicit human confirmation before advancing stages.
  require_approval = true,
}

M.options = vim.deepcopy(M.defaults)

function M.setup(opts)
  M.options = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts or {})
  return M.options
end

local KNOWN_STAGE_KEYS = {
  name = true,
  role = true,
  artifact = true,
  artifact_key = true,
  evidence = true,
  prompt = true,
  avoid_role = true,
  fresh_context = true,
  repeatable = true,
  rework_stage = true,
  gate = true,
}

local function normalize_stage_def(raw)
  if type(raw) == "string" and raw ~= "" then
    return {
      name = raw,
      role = "main",
      evidence = "code_or_artifact",
      fresh_context = false,
      repeatable = false,
    }, nil
  end
  if type(raw) ~= "table" or type(raw.name) ~= "string" or raw.name == "" then
    return nil, "stage must be a non-empty string or table with a non-empty 'name'"
  end
  for k in pairs(raw) do
    if not KNOWN_STAGE_KEYS[k] then
      return nil, ("unknown stage key '%s' in stage '%s'"):format(tostring(k), raw.name)
    end
  end
  if raw.evidence ~= nil and raw.evidence ~= "artifact" and raw.evidence ~= "code_or_artifact" then
    return nil, ("invalid evidence '%s' in stage '%s' (expected 'artifact' or 'code_or_artifact')"):format(tostring(raw.evidence), raw.name)
  end
  if raw.prompt ~= nil and type(raw.prompt) ~= "string" then
    return nil, ("stage '%s' prompt must be a string (got %s)"):format(raw.name, type(raw.prompt))
  end
  local fresh = raw.fresh_context == true
  local evidence = raw.evidence
  if evidence == nil then
    evidence = fresh and "artifact" or "code_or_artifact"
  end
  return {
    name = raw.name,
    role = (type(raw.role) == "string" and raw.role ~= "") and raw.role or "main",
    artifact = (type(raw.artifact) == "string" and raw.artifact ~= "") and raw.artifact or nil,
    artifact_key = (type(raw.artifact_key) == "string" and raw.artifact_key ~= "") and raw.artifact_key or nil,
    evidence = evidence,
    prompt = raw.prompt,
    avoid_role = (type(raw.avoid_role) == "string" and raw.avoid_role ~= "") and raw.avoid_role or nil,
    fresh_context = fresh,
    repeatable = raw.repeatable == true,
    rework_stage = (type(raw.rework_stage) == "string" and raw.rework_stage ~= "") and raw.rework_stage or nil,
    gate = raw.gate,
  }, nil
end

---Resolve the evidence mode for a workflow stage ("artifact" | "code_or_artifact")
---strictly from normalized stage metadata.
---@param def table|nil
---@return "artifact"|"code_or_artifact"
function M.stage_evidence_mode(def)
  if type(def) == "table" then
    if def.evidence == "artifact" or def.evidence == "code_or_artifact" then
      return def.evidence
    end
    return def.fresh_context == true and "artifact" or "code_or_artifact"
  end
  return "code_or_artifact"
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
    local norm, norm_err = normalize_stage_def(entry)
    if not norm then
      return nil, ("workflow '%s' has invalid stage definition at index %d: %s"):format(name, idx, tostring(norm_err or "invalid"))
    end
    if seen[norm.name] then
      return nil, ("workflow '%s' has duplicate stage name '%s'"):format(name, norm.name)
    end
    if norm.fresh_context then
      local tpl = M.artifact_template(norm, norm.name)
      if not tpl:find("{round}", 1, true) then
        return nil, ("workflow '%s' fresh_context stage '%s' artifact template '%s' must contain '{round}'"):format(name, norm.name, tpl)
      end
    end
    seen[norm.name] = true
    stages[#stages + 1] = norm
  end
  for _, st in ipairs(stages) do
    if st.rework_stage then
      if st.rework_stage == st.name or not seen[st.rework_stage] then
        return nil, ("workflow '%s' stage '%s' references invalid rework_stage '%s'"):format(name, st.name, st.rework_stage)
      end
    end
  end
  return {
    name = name,
    description = type(raw.description) == "string" and raw.description or "",
    stages = stages,
  }, nil
end

---Resolve ordered stage definitions for a run record or workflow name.
---Propagates validation errors instead of silently falling back to `sdd`.
---@param run_or_name? table|string
---@return table[]|nil stages, string|nil err
function M.resolve_stages(run_or_name)
  if type(run_or_name) == "table" then
    if type(run_or_name.stage_defs) == "table" and #run_or_name.stage_defs > 0 then
      return run_or_name.stage_defs, nil
    end
    local wf, err = M.get_workflow(run_or_name.workflow or M.options.default_workflow or "sdd")
    if wf then
      return wf.stages, nil
    end
    return nil, err
  end
  local target = (type(run_or_name) == "string" and run_or_name ~= "") and run_or_name or (M.options.default_workflow or "sdd")
  local wf, err = M.get_workflow(target)
  if wf then
    return wf.stages, nil
  end
  return nil, err
end

---Return ordered stage names for a run record or workflow name.
---@param run_or_name? table|string
---@return string[], string|nil err
function M.stage_names(run_or_name)
  local defs, err = M.resolve_stages(run_or_name)
  if not defs then
    return {}, err
  end
  local out = {}
  for _, d in ipairs(defs) do
    out[#out + 1] = d.name
  end
  return out, nil
end

---Look up a stage definition by name within a run or workflow.
---@param run_or_name? table|string
---@param stage_name string
---@return table|nil def, integer|nil index, string|nil err
function M.stage_def(run_or_name, stage_name)
  local defs, err = M.resolve_stages(run_or_name)
  if not defs then
    return nil, nil, err
  end
  for i, d in ipairs(defs) do
    if d.name == stage_name then
      return d, i, nil
    end
  end
  return nil, nil, nil
end

---Resolve the raw relative artifact template for a stage definition (before `{round}` interpolation).
---@param def table|nil
---@param stage_name? string
---@return string
function M.artifact_template(def, stage_name)
  local arts = M.options.artifacts or M.defaults.artifacts
  local raw = nil
  if type(def) == "table" then
    if type(def.artifact) == "string" and def.artifact ~= "" then
      raw = def.artifact
    elseif type(def.artifact_key) == "string" and arts[def.artifact_key] then
      raw = arts[def.artifact_key]
    elseif def.fresh_context == true then
      raw = arts.audit
    end
  end
  if not raw then
    if type(stage_name) == "string" and stage_name ~= "" then
      raw = stage_name .. ".md"
    else
      raw = arts.spec
    end
  end
  return raw
end

---Resolve the relative artifact filename for a stage definition (supports `{round}` interpolation).
---@param def table|nil
---@param stage_name? string
---@param round? integer
---@return string
function M.artifact_filename(def, stage_name, round)
  local raw = M.artifact_template(def, stage_name)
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
