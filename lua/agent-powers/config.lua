-- Configuration and built-in workflow definitions for agent-powers.nvim.

local M = {}

-- Built-in native-Skill workflows (`sdd`, `audit`, `wiki`).
M.WORKFLOWS = {
  sdd = {
    name = "sdd",
    skill = "sdd",
    role = "main",
    fresh = false,
    label = "SDD",
    supports_mode = true,
    description = "Spec-driven collaborative engineering with live truth docs",
  },
  audit = {
    name = "audit",
    skill = "audit",
    role = "auditor",
    fresh = true,
    label = "Audit",
    supports_mode = true,
    description = "Independent fresh-context blind full-project audit",
  },
  wiki = {
    name = "wiki",
    skill = "wiki",
    role = "wiki",
    fresh = false,
    label = "Wiki",
    supports_mode = false,
    description = "Git-backed compounding LLM Wiki vault",
  },
}

-- Engineering workflow Profile presets controlling role routing and collaboration posture.
M.PROFILES = {
  solo = {
    name = "solo",
    description = "Single CLI handles all work with fresh-session isolation for audits",
    heterogeneous_audit = false,
  },
  collaborative = {
    name = "collaborative",
    description = "Main planner + Worker executor + Helper researcher + heterogeneous Auditor",
    heterogeneous_audit = true,
  },
  audit_focused = {
    name = "audit_focused",
    description = "Main implementer + dedicated heterogeneous Fresh-Context Blind Auditor",
    heterogeneous_audit = true,
  },
}

M.defaults = {
  -- Default workflow preset name: "sdd", "audit", or "wiki".
  default_workflow = "sdd",
  -- Default execution mode: "preset" (Main orchestrates role team) or "simple" (single Agent solo).
  mode = "preset",
  -- Optional per-workflow execution mode overrides (empty by default so `mode` is the single source of truth).
  workflow_modes = {},
  -- Active engineering Profile preset ("solo" | "collaborative" | "audit_focused").
  profile = "collaborative",
  -- Map workflow roles to agent-buffer profile names (nil = auto-resolve from runnable profiles).
  roles = {
    main = nil,    -- Planner & orchestrator
    worker = nil,  -- Primary executor / builder
    helper = nil,  -- Read-only assistant (codebase lookup, docs, research)
    auditor = nil, -- Independent blind auditor & quality gatekeeper
    wiki = nil,    -- Wiki vault agent (defaults to main when nil)
  },
  -- Concise per-role focus notes (editable for worker / helper / auditor / wiki; main stays stable).
  role_notes = {
    main = "Plan & lead",
    worker = "Execute & code",
    helper = "Search & assist",
    auditor = "Review & guard",
    wiki = "Wiki vault & sync",
  },
  -- Where fresh-context audit reports are written:
  --   "state"   (default) = isolated outside the repo under stdpath("state")/agent-powers/audits/<hash>/
  --   "project"           = inside the project root
  audit_storage = "state",
}

M.options = vim.deepcopy(M.defaults)

function M.setup(opts)
  M.options = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts or {})
  return M.options
end

---List all available built-in workflow names (sorted).
---@return string[]
function M.list_workflows()
  local names = vim.tbl_keys(M.WORKFLOWS)
  table.sort(names)
  return names
end

---Resolve and validate a workflow definition by name.
---@param name? string
---@return table|nil workflow, string|nil err
function M.get_workflow(name)
  name = (type(name) == "string" and name ~= "") and name or (M.options.default_workflow or "sdd")
  local def = M.WORKFLOWS[name]
  if type(def) ~= "table" then
    return nil, ("unknown workflow '%s' (available: %s)"):format(name, table.concat(M.list_workflows(), ", "))
  end
  return vim.deepcopy(def), nil
end

return M
