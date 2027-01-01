-- Configuration, built-in workflows, and declarative user workflow discovery for agent-powers.nvim.

local state = require("agent-powers.state")

local M = {}

local VALID_ROLES = {
  main = true,
  worker = true,
  helper = true,
  auditor = true,
  wiki = true,
}

local VALID_LAYOUTS = {
  agent = true,
  docs = true,
  tree = true,
}

local VALID_WORKFLOW_KEYS = {
  label = true,
  description = true,
  role = true,
  fresh = true,
  supports_mode = true,
  layout = true,
  docs = true,
}

-- Reserved built-in and runtime skill names that user workflows must not shadow.
local RESERVED_SKILL_NAMES = {
  sdd = true,
  audit = true,
  latchkey = true,
  wiki = true,
  workflow = true,
  ["engineering-principles"] = true,
  buffer = true,
}

M.LATCHKEY_POLICIES = { "auto", "allow_all", "conservative" }

local function is_safe_relative_path(path)
  if path:match("^[/\\]") or path:match("^%a:") then
    return false
  end
  for seg in path:gsub("\\", "/"):gmatch("[^/]+") do
    if seg == ".." then
      return false
    end
  end
  return true
end

local function collect_reserved_names()
  local reserved = vim.deepcopy(RESERVED_SKILL_NAMES)
  for name in pairs(M.WORKFLOWS) do
    reserved[name] = true
  end
  local extra_dirs = type(M.options.extra_skill_dirs) == "table" and M.options.extra_skill_dirs or {}
  for _, dir in ipairs(extra_dirs) do
    if type(dir) == "string" and dir ~= "" and vim.fn.isdirectory(dir) == 1 then
      for _, file in ipairs(vim.fn.glob(dir .. "/*/SKILL.md", false, true)) do
        local sk_name = vim.fs.basename(vim.fs.dirname(state.normalize(file)))
        if sk_name and sk_name ~= "" then
          reserved[sk_name] = true
        end
      end
    end
  end
  return reserved
end

-- Built-in native-Skill workflows (`sdd`, `audit`, `wiki`). Immutable and never shadowed by user workflows.
M.WORKFLOWS = {
  sdd = {
    name = "sdd",
    skill = "sdd",
    role = "main",
    fresh = false,
    label = "SDD",
    supports_mode = true,
    layout = "docs",
    builtin = true,
    description = "Spec-driven collaborative engineering with live truth docs",
  },
  audit = {
    name = "audit",
    skill = "audit",
    role = "auditor",
    fresh = true,
    label = "Audit",
    supports_mode = true,
    layout = "agent",
    builtin = true,
    description = "Independent fresh-context blind full-project audit",
  },
  latchkey = {
    name = "latchkey",
    skill = "latchkey",
    role = "doer",
    fresh = false,
    label = "Latchkey",
    supports_mode = false,
    supports_policy = true,
    layout = "docs",
    builtin = true,
    description = "Unattended multi-step relay & on-duty dialog supervision",
  },
  wiki = {
    name = "wiki",
    skill = "wiki",
    role = "wiki",
    fresh = false,
    label = "Wiki",
    supports_mode = false,
    layout = "tree",
    builtin = true,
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
  -- Default workflow preset name: "sdd", "audit", "wiki", or a valid user workflow name.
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
  -- Latchkey unattended relay & on-duty dialog supervision settings.
  -- When `doer` / `watcher` are nil, they inherit `roles.main` / `roles.helper` respectively.
  latchkey = {
    doer = nil,       -- Executor CLI profile (nil -> roles.main -> default_profile)
    watcher = nil,    -- On-duty supervisor CLI profile (nil -> roles.helper -> roles.main)
    policy = "auto",  -- "auto" | "allow_all" | "conservative"
    max_steps = 10,   -- Maximum relay steps before stopping for human review
  },
  -- Neutral canonical directory storing declarative User Workflows (<dir>/<name>/workflow.json + SKILL.md).
  -- nil defaults to stdpath("config")/agent-powers/workflows (hosts like aVim inject lua/user/workflows).
  user_workflows_dir = nil,
  -- Optional extra skill parent directories to include in skill linking (each containing <skill>/SKILL.md).
  extra_skill_dirs = {},
  -- Optional per-CLI skill invocation syntax overrides (string prefix such as "/", "$", "/skill:",
  -- or `false` to fall back to a 1-line SKILL.md path). By default, reads `skill_prefix` from
  -- `agent-buffer.profile(name)` and defaults to "/" for any standard Agent Skills CLI.
  skill_prefixes = {},
}

M.options = vim.deepcopy(M.defaults)

function M.setup(opts)
  M.options = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts or {})
  return M.options
end

---Resolve the canonical directory for declarative User Workflows.
---@param dir_override? string
---@return string
function M.user_workflows_dir(dir_override)
  local raw = (type(dir_override) == "string" and dir_override ~= "") and dir_override
    or (type(M.options.user_workflows_dir) == "string" and M.options.user_workflows_dir ~= "" and M.options.user_workflows_dir)
    or (vim.fn.stdpath("config") .. "/agent-powers/workflows")
  return state.normalize(raw)
end

---Discover and strictly validate declarative User Workflows under `dir` (`<name>/workflow.json` + `SKILL.md`).
---@param dir? string
---@return { workflows: table<string, table>, ordered: table[], errors: string[] }
function M.validate_user_workflows(dir)
  local root = M.user_workflows_dir(dir)
  local out = { workflows = {}, ordered = {}, errors = {} }
  if vim.fn.isdirectory(root) ~= 1 then
    return out
  end

  local uv = vim.uv or vim.loop
  local names = {}
  local h = uv.fs_scandir(root)
  if h then
    while true do
      local entry = uv.fs_scandir_next(h)
      if not entry then
        break
      end
      if entry:sub(1, 1) ~= "." and vim.fn.isdirectory(root .. "/" .. entry) == 1 then
        names[#names + 1] = entry
      end
    end
  end
  table.sort(names)

  local reserved_names = collect_reserved_names()

  for _, name in ipairs(names) do
    local sub = root .. "/" .. name
    local meta_file = sub .. "/workflow.json"
    local skill_file = sub .. "/SKILL.md"
    local has_meta = vim.fn.filereadable(meta_file) == 1
    local has_skill = vim.fn.filereadable(skill_file) == 1

    if not has_meta and not has_skill then
      goto continue
    end
    if not name:match("^[a-z][a-z0-9_-]*$") then
      out.errors[#out.errors + 1] = ("%s: invalid workflow name (expected lowercase [a-z][a-z0-9_-]*)"):format(name)
      goto continue
    end
    if reserved_names[name] then
      out.errors[#out.errors + 1] = ("%s: cannot shadow reserved built-in workflow or skill '%s'"):format(meta_file, name)
      goto continue
    end
    if not has_meta then
      out.errors[#out.errors + 1] = ("%s: missing required workflow.json"):format(sub)
      goto continue
    end
    if not has_skill then
      out.errors[#out.errors + 1] = ("%s: missing required SKILL.md"):format(sub)
      goto continue
    end

    local ok_r, lines = pcall(vim.fn.readfile, meta_file)
    if not ok_r or type(lines) ~= "table" or #lines == 0 then
      out.errors[#out.errors + 1] = ("%s: failed to read workflow.json"):format(meta_file)
      goto continue
    end
    local ok_j, raw = pcall(vim.json.decode, table.concat(lines, "\n"))
    if not ok_j or type(raw) ~= "table" or vim.islist(raw) then
      out.errors[#out.errors + 1] = ("%s: workflow.json must be a JSON object"):format(meta_file)
      goto continue
    end

    local unknown_keys = {}
    for k in pairs(raw) do
      if not VALID_WORKFLOW_KEYS[k] then
        unknown_keys[#unknown_keys + 1] = tostring(k)
      end
    end
    if #unknown_keys > 0 then
      table.sort(unknown_keys)
      out.errors[#out.errors + 1] = ("%s: unknown workflow.json key(s): %s"):format(meta_file, table.concat(unknown_keys, ", "))
      goto continue
    end

    if type(raw.label) ~= "string" or vim.trim(raw.label) == "" then
      out.errors[#out.errors + 1] = ("%s: 'label' must be a non-empty string"):format(meta_file)
      goto continue
    end
    if raw.description ~= nil and type(raw.description) ~= "string" then
      out.errors[#out.errors + 1] = ("%s: 'description' must be a string"):format(meta_file)
      goto continue
    end
    local role = raw.role ~= nil and raw.role or "main"
    if type(role) ~= "string" or not VALID_ROLES[role] then
      out.errors[#out.errors + 1] = ("%s: invalid 'role' (%s); expected main|worker|helper|auditor|wiki"):format(meta_file, tostring(role))
      goto continue
    end
    if raw.fresh ~= nil and type(raw.fresh) ~= "boolean" then
      out.errors[#out.errors + 1] = ("%s: 'fresh' must be boolean"):format(meta_file)
      goto continue
    end
    if raw.supports_mode ~= nil and type(raw.supports_mode) ~= "boolean" then
      out.errors[#out.errors + 1] = ("%s: 'supports_mode' must be boolean"):format(meta_file)
      goto continue
    end
    local layout = raw.layout ~= nil and raw.layout or "agent"
    if type(layout) ~= "string" or not VALID_LAYOUTS[layout] then
      out.errors[#out.errors + 1] = ("%s: invalid 'layout' (%s); expected agent|docs|tree"):format(meta_file, tostring(layout))
      goto continue
    end
    local docs = nil
    if layout == "docs" and raw.docs == nil then
      out.errors[#out.errors + 1] = ("%s: 'docs' is required when layout == 'docs'"):format(meta_file)
      goto continue
    end
    if raw.docs ~= nil then
      if layout ~= "docs" then
        out.errors[#out.errors + 1] = ("%s: 'docs' is only valid when layout == 'docs'"):format(meta_file)
        goto continue
      end
      if type(raw.docs) ~= "table" or not vim.islist(raw.docs) or #raw.docs == 0 then
        out.errors[#out.errors + 1] = ("%s: 'docs' must be a non-empty array of relative file paths"):format(meta_file)
        goto continue
      end
      docs = {}
      for _, d in ipairs(raw.docs) do
        if type(d) ~= "string" or vim.trim(d) == "" then
          out.errors[#out.errors + 1] = ("%s: 'docs' entries must be non-empty strings"):format(meta_file)
          goto continue
        end
        local trimmed_doc = vim.trim(d)
        if not is_safe_relative_path(trimmed_doc) then
          out.errors[#out.errors + 1] = ("%s: 'docs' entry '%s' must be a relative path inside the project"):format(meta_file, trimmed_doc)
          goto continue
        end
        docs[#docs + 1] = trimmed_doc
      end
    end

    local def = {
      name = name,
      skill = name,
      skill_path = skill_file,
      role = role,
      fresh = raw.fresh == true,
      label = vim.trim(raw.label),
      supports_mode = raw.supports_mode == true,
      layout = layout,
      docs = docs,
      builtin = false,
      description = (type(raw.description) == "string" and vim.trim(raw.description) ~= "")
          and vim.trim(raw.description)
        or ("User workflow (" .. layout .. ")"),
    }
    out.workflows[name] = def
    out.ordered[#out.ordered + 1] = def

    ::continue::
  end

  return out
end

---Return merged map of Built-in + valid User Workflows.
---@return table<string, table>
function M.all_workflows()
  local merged = vim.deepcopy(M.WORKFLOWS)
  local user = M.validate_user_workflows()
  for name, def in pairs(user.workflows) do
    if merged[name] == nil then
      merged[name] = def
    end
  end
  return merged
end

---List all available workflow names (sorted: built-in + valid user workflows).
---@return string[]
function M.list_workflows()
  local names = vim.tbl_keys(M.all_workflows())
  table.sort(names)
  return names
end

---Resolve and validate a workflow definition by name (built-in or user workflow).
---@param name? string
---@return table|nil workflow, string|nil err
function M.get_workflow(name)
  name = (type(name) == "string" and name ~= "") and name or (M.options.default_workflow or "sdd")
  local all = M.all_workflows()
  local def = all[name]
  if type(def) ~= "table" then
    return nil, ("unknown workflow '%s' (available: %s)"):format(name, table.concat(M.list_workflows(), ", "))
  end
  return vim.deepcopy(def), nil
end

return M
