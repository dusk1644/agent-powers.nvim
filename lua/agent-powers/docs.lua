local config = require("agent-powers.config")
local presets = require("agent-powers.presets")
local state = require("agent-powers.state")

local M = {}

-- Planning scratch files are not project truth. Explicit `docs = { "plan.md" }` still opts in.
local AUTO_DISCOVERY_SKIP_NAMES = {
  ["plan.md"] = true,
  ["roadmap.md"] = true,
}

local AUDIT_META_SECTIONS = {
  ["snapshot & scope"] = {
    "- round:",
    "- snapshot:",
    "- focus:",
    "- auditor:",
  },
  ["convergence assessment"] = {
    "- high/medium real defects:",
    "- remaining items:",
    "- verified tests & remaining gaps:",
    "- convergence recommendation",
    "- converged (no new high/medium findings): no",
    "- human disposition:",
  },
}
M.AUDIT_META_SECTIONS = AUDIT_META_SECTIONS

local ARTIFACT_TEMPLATES = {
  spec = {
    "# Specification",
    "",
    "## Why & Goal",
    "",
    "- {goal}",
    "",
    "## Non-Goals & Boundaries",
    "",
    "- ",
    "",
    "## Requirements & Acceptance Criteria",
    "",
    "- [ ] ",
    "",
    "## Technical Plan & Affected Files",
    "",
    "- ",
    "",
    "## Verification Commands",
    "",
    "- ",
  },
  audit = {
    "# Fresh-Context Full Project Audit — Round {round}",
    "",
    "## Snapshot & Scope",
    "",
    "- Round: {round}",
    "- Snapshot: {snapshot}",
    "- Focus: {angle}",
    "- Auditor: {profile}",
    "",
    "## 1. Product Direction",
    "",
    "- ",
    "",
    "## 2. Architecture & Structure",
    "",
    "- ",
    "",
    "## 3. Simplicity, Consistency & Implementation Quality",
    "",
    "<!-- For each finding: severity, file:line, evidence, project-level impact, recommended direction, benefits/costs/risks. Leave clean areas empty. -->",
    "- ",
    "",
    "## Convergence Assessment",
    "",
    "- High/Medium real defects: ",
    "- Remaining items: ",
    "- Verified tests & remaining gaps: ",
    "- Convergence recommendation (engineering decision): [ ] Rework  [ ] Converged (ready for human approval)",
  },
  wiki_log = {
    "# Wiki Log",
    "",
    "<!-- Append-only chronological trail: ## [YYYY-MM-DD] <ingest|query|lint> | <subject> -->",
    "",
  },
  wiki_index = {
    "# Wiki Index",
    "",
    "<!-- Master catalog of all wiki/ pages with crisp one-line summaries for index-routed retrieval. -->",
    "",
    "## Overview",
    "",
    "- ",
    "",
    "## Sources",
    "",
    "- ",
    "",
    "## Entities",
    "",
    "- ",
    "",
    "## Concepts",
    "",
    "- ",
    "",
    "## Synthesis",
    "",
    "- ",
  },
}

---Single canonical predicate for whether a workflow stage is a read-only Audit stage.
---Reads `def.fresh_context` strictly from normalized stage metadata.
---@param def table|nil
---@return boolean
function M.is_audit_stage(def)
  return type(def) == "table" and def.fresh_context == true
end

---Open a file without clobbering or triggering confirm-prompts on an unsaved current buffer.
---@param path string
---@return integer bufnr
function M.open_file(path)
  local abs = state.normalize(vim.fn.fnamemodify(path, ":p"))
  local target_key = state.path_key(abs)
  local cur_buf = vim.api.nvim_get_current_buf()
  local cur_name = vim.api.nvim_buf_get_name(cur_buf)
  if cur_name ~= "" and state.path_key(vim.fn.fnamemodify(cur_name, ":p")) == target_key then
    return cur_buf
  end
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(b) then
      local bname = vim.api.nvim_buf_get_name(b)
      if bname ~= "" and state.path_key(vim.fn.fnamemodify(bname, ":p")) == target_key then
        if not vim.api.nvim_buf_is_loaded(b) and vim.fn.filereadable(abs) == 1 then
          pcall(vim.fn.bufload, b)
        end
        if vim.bo[cur_buf].modified then
          vim.cmd("split")
        end
        vim.api.nvim_set_current_buf(b)
        return b
      end
    end
  end
  if vim.bo[cur_buf].modified then
    vim.cmd.split(vim.fn.fnameescape(abs))
  else
    vim.cmd.edit(vim.fn.fnameescape(abs))
  end
  return vim.api.nvim_get_current_buf()
end

local function template_matches_rel(lower_rel, raw_tpl)
  if type(raw_tpl) ~= "string" or raw_tpl == "" then
    return false
  end
  local norm_tpl = raw_tpl:gsub("\\", "/"):gsub("^%./", ""):lower()
  local escaped = norm_tpl:gsub("([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1")
  local pat = escaped:gsub("{round}", "%%d+")
  return lower_rel:match("^" .. pat .. "$") ~= nil
end

local function matches_configured_audit_template(lower, run)
  local custom_tpl = config.options.artifacts and config.options.artifacts.audit
  if template_matches_rel(lower, custom_tpl) then
    return true
  end
  local function match_stage_defs(defs)
    if type(defs) ~= "table" then
      return false
    end
    for _, def in ipairs(defs) do
      if type(def) == "table" and def.fresh_context == true then
        if type(def.artifact) == "string" and template_matches_rel(lower, def.artifact) then
          return true
        end
        if type(def.artifact_key) == "string" and config.options.artifacts then
          if template_matches_rel(lower, config.options.artifacts[def.artifact_key]) then
            return true
          end
        end
      end
    end
    return false
  end
  if type(run) == "table" and match_stage_defs(config.resolve_stages(run)) then
    return true
  end
  if type(config.options.workflows) == "table" then
    for _, raw_wf in pairs(config.options.workflows) do
      if type(raw_wf) == "table" then
        local raw_stages = raw_wf.stages or raw_wf
        if match_stage_defs(raw_stages) then
          return true
        end
      end
    end
  end
  return false
end

---Return true when a relative path looks like a generated fresh-context audit report or audit tracking log
---and should be excluded from blind auto-discovery.
---Matches generated round reports (`audit-round-N.md`), explicit audit logs (`audit-log.md`, `audit-plan.md`),
---audit folders (`audits/`, `.avim/audits/`), and dynamic `fresh_context` stage artifact templates without
---excluding legitimate project truth docs such as `audit-checklist.md` or `security-audit.md`.
---@param rel string
---@param run? table
---@return boolean
function M.is_audit_report_name(rel, run)
  local lower = rel:gsub("\\", "/"):lower()
  local base = vim.fs.basename(lower)
  if base:match("^audit%-round%-%d+%.md$") or base == "audit-log.md" or base == "audit-plan.md" then
    return true
  end
  if lower:match("^%.avim/audits/") or lower:match("^audits/") then
    return true
  end
  return matches_configured_audit_template(lower, run)
end

local function is_abs_path(p)
  return type(p) == "string" and (p:match("^/") ~= nil or p:match("^%a:[/\\]") ~= nil or p:match("^\\\\") ~= nil)
end

---Resolve the artifact file path for a workflow stage (and optional audit round).
---Fresh-context audit stages default to isolated state storage (`audit_storage = "state"`) outside
---the repository so blind auditors never accidentally read prior reports from the working tree.
---@param stage string
---@param root? string
---@param run? table
---@param round? integer
---@return string
function M.artifact_path(stage, root, run, round)
  root = root or (run and run.root) or state.project_root()
  run = run or state.get(root)
  local def = config.stage_def(run, stage)
  local st = run and run.stages and run.stages[stage]
  local rnum = round or (st and st.round and st.round > 0 and st.round) or 1
  local fname = config.artifact_filename(def, stage, rnum)
  if is_abs_path(fname) then
    return state.normalize(fname)
  end
  local storage = (config.options and config.options.audit_storage) or config.defaults.audit_storage or "state"
  local is_audit_artifact = M.is_audit_stage(def) or (type(def) == "table" and def.artifact_key == "audit")
  if is_audit_artifact and storage == "state" then
    return state.audit_dir_path(root) .. "/" .. fname
  end
  return root .. "/" .. fname
end

---Read a concise convergence summary tag from an audit report's `## Convergence Assessment` section (read-only).
---@param path string|nil
---@return string|nil
function M.read_convergence_summary(path)
  if type(path) ~= "string" or path == "" or vim.fn.filereadable(path) ~= 1 then
    return nil
  end
  local ok, lines = pcall(vim.fn.readfile, path)
  if not ok or type(lines) ~= "table" then
    return nil
  end
  local in_section = false
  local defects = nil
  local verdict = nil
  for _, raw in ipairs(lines) do
    local s = vim.trim(raw)
    if s:match("^#+%s*") then
      local heading = vim.trim((s:gsub("^#+%s*", ""))):lower()
      if heading == "convergence assessment" then
        in_section = true
      elseif in_section then
        break
      end
    elseif in_section and s ~= "" then
      local lower = s:lower()
      local hm_val = s:match("^%-%s*[Hh]igh/[Mm]edium real defects:%s*(.+)$")
      if hm_val and vim.trim(hm_val) ~= "" then
        defects = vim.trim(hm_val)
      end
      if lower:find("%[x%]%s*converged") or lower:match("^%-%s*converged.*:%s*yes$") then
        verdict = "converged"
      elseif lower:find("%[x%]%s*rework") or lower:find("%[x%]%s*fix") then
        verdict = "rework"
      end
    end
  end
  local parts = {}
  if defects then
    parts[#parts + 1] = "H/M:" .. defects
  end
  if verdict then
    parts[#parts + 1] = verdict
  end
  return #parts > 0 and table.concat(parts, " · ") or nil
end

---Ensure the stage artifact Markdown file exists on disk with an appropriate template.
---Returns `path, err` so disk/permission write failures are never silently ignored.
---@param stage string
---@param root string
---@param goal? string
---@param run? table
---@param meta? table
---@return string path, string|nil err
function M.ensure_artifact(stage, root, goal, run, meta)
  meta = meta or {}
  local path = M.artifact_path(stage, root, run, meta.round)
  if vim.fn.filereadable(path) == 1 then
    return path, nil
  end
  local def = config.stage_def(run, stage)
  local tpl_key = (def and def.artifact_key)
    or (M.is_audit_stage(def) and "audit")
    or (not def and stage == "spec" and "spec")
    or nil

  local function render_template(tpl, vars)
    local out = {}
    for i, line in ipairs(tpl) do
      out[i] = (line:gsub("{([%w_]+)}", function(k)
        return vars[k] ~= nil and tostring(vars[k]) or ("{" .. k .. "}")
      end))
    end
    return out
  end

  local lines
  if tpl_key == "spec" then
    lines = render_template(ARTIFACT_TEMPLATES.spec, { goal = goal or "" })
  elseif tpl_key == "audit" then
    local rnum = math.max(1, tonumber(meta.round) or 1)
    lines = render_template(ARTIFACT_TEMPLATES.audit, {
      round = rnum,
      snapshot = meta.snapshot or "(pending)",
      angle = meta.angle or config.options.default_audit_angle or "full",
      profile = meta.profile or "auto",
    })
  elseif tpl_key and ARTIFACT_TEMPLATES[tpl_key] then
    lines = render_template(ARTIFACT_TEMPLATES[tpl_key], { goal = goal or "" })
  else
    local title = stage:sub(1, 1):upper() .. stage:sub(2)
    lines = {
      "# " .. title,
      "",
      "## Goal",
      "",
      "- " .. ((goal and goal ~= "") and goal or ""),
      "",
      "## Output",
      "",
      "- ",
    }
  end
  local parent = vim.fs.dirname(path)
  if parent and parent ~= "" and vim.fn.isdirectory(parent) == 0 then
    local ok_mk, mk_res = pcall(vim.fn.mkdir, parent, "p")
    if not ok_mk or mk_res == 0 then
      return path, ("failed to create artifact directory '%s'"):format(parent)
    end
  end
  local ok_w, w_err = state.write_file_atomic(path, lines)
  if not ok_w then
    return path, ("failed to write artifact '%s': %s"):format(path, tostring(w_err or "atomic write failed"))
  end
  return path, nil
end

---Resolve the artifact path of the preceding stage in the workflow.
---@param run table
---@param stage string
---@return string
function M.previous_artifact(run, stage)
  local defs = config.resolve_stages(run) or {}
  for i, d in ipairs(defs) do
    if d.name == stage and i > 1 then
      return M.artifact_path(defs[i - 1].name, run.root, run)
    end
  end
  return M.artifact_path(stage, run.root, run)
end

---Return the most recent audit round artifact path recorded on a run (or "none").
---@param run table
---@return string
function M.latest_audit_artifact(run)
  if type(run.audit_rounds) == "table" and #run.audit_rounds > 0 then
    local last = run.audit_rounds[#run.audit_rounds]
    if last and type(last.artifact) == "string" and last.artifact ~= "" then
      return last.artifact
    end
  end
  return "none"
end

local function is_excluded_doc(norm, exclude_list)
  if type(exclude_list) ~= "table" or #exclude_list == 0 then
    return false
  end
  local cmp = state.path_key(norm)
  local base = vim.fs.basename(cmp)
  for _, entry in ipairs(exclude_list) do
    if type(entry) == "string" and entry ~= "" then
      local pat = state.path_key(entry)
      if cmp == pat or base == pat then
        return true
      end
      local ok_m, matched = pcall(string.match, cmp, pat)
      if ok_m and matched ~= nil then
        return true
      end
    end
  end
  return false
end

---Discover the project's multi-dimensional truth Markdown docs (product/spec, AGENTS engineering
---conventions, checklist, architecture, README, reference docs, decisions/*.md), automatically excluding prior audit reports,
---planning scratch files (`plan.md`, `roadmap.md`), configured `exclude_docs`, and oversized files (`max_doc_bytes`) up to `max_docs`.
---@param root? string
---@param run? table
---@return string[] rel_paths
function M.discover_docs(root, run)
  root = root or (run and run.root) or state.project_root()
  local uv = vim.uv or vim.loop
  local exclude_list = config.options.exclude_docs
  local max_docs = tonumber(config.options.max_docs) or config.defaults.max_docs or 20
  local max_bytes = tonumber(config.options.max_doc_bytes) or config.defaults.max_doc_bytes or 65536

  local found = {}
  local seen = {}
  local function add_if_exists(rel, enforce_bounds)
    if type(rel) ~= "string" or rel == "" then
      return
    end
    if enforce_bounds and max_docs > 0 and #found >= max_docs then
      return
    end
    local norm = state.normalize(rel):gsub("^%./", "")
    local key = state.path_key(norm)
    if seen[key] then
      return
    end
    -- Auto-discovery filters all audit reports/logs; explicit `config.options.docs` is trusted
    -- except when it directly points at a generated round report or configured fresh_context artifact template.
    if enforce_bounds then
      if
        AUTO_DISCOVERY_SKIP_NAMES[vim.fs.basename(norm):lower()]
        or M.is_audit_report_name(norm, run)
        or is_excluded_doc(norm, exclude_list)
      then
        return
      end
    else
      local lower = norm:gsub("\\", "/"):lower()
      local base = vim.fs.basename(lower)
      if base:match("^audit%-round%-%d+%.md$") or matches_configured_audit_template(lower, run) then
        return
      end
    end
    local abs = root .. "/" .. norm
    if vim.fn.filereadable(abs) ~= 1 then
      return
    end
    if enforce_bounds and max_bytes > 0 and uv then
      local st = uv.fs_stat(abs)
      if st and type(st.size) == "number" and st.size > max_bytes then
        return
      end
    end
    seen[key] = true
    found[#found + 1] = norm
  end

  if type(config.options.docs) == "table" and #config.options.docs > 0 then
    for _, rel in ipairs(config.options.docs) do
      add_if_exists(rel, false)
    end
    return found
  end

  for _, rel in ipairs(config.DEFAULT_DOC_CANDIDATES) do
    add_if_exists(rel, true)
  end

  local function scan_md_dir(dir_abs, prefix)
    if max_docs > 0 and #found >= max_docs then
      return
    end
    local h = uv.fs_scandir(dir_abs)
    if not h then
      return
    end
    local names = {}
    while true do
      local n, t = uv.fs_scandir_next(h)
      if not n then
        break
      end
      if (t == "file" or t == "link") and n:sub(-3):lower() == ".md" then
        names[#names + 1] = n
      end
    end
    table.sort(names)
    for _, n in ipairs(names) do
      add_if_exists(prefix .. n, true)
    end
  end
  scan_md_dir(root, "")
  scan_md_dir(root .. "/.avim", ".avim/")
  scan_md_dir(root .. "/.avim/decisions", ".avim/decisions/")
  scan_md_dir(root .. "/decisions", "decisions/")
  return found
end

---Build a stage prompt purely from the declarative stage definition (string template or function).
---@param run table
---@param stage string
---@return string
function M.stage_prompt(run, stage)
  local def = config.stage_def(run, stage)
  local st = run.stages and run.stages[stage] or {}
  local round = (st.round and st.round > 0) and st.round or 1
  local artifact = M.artifact_path(stage, run.root, run, round)
  local prev_artifact = M.previous_artifact(run, stage)
  local goal_text = run.goal ~= "" and run.goal or "(clarify with user)"
  local angle = st.angle or config.options.default_audit_angle or "full"
  local angle_desc = config.AUDIT_ANGLES[angle] or angle
  local docs_list = M.discover_docs(run.root, run)
  local docs_text = #docs_list > 0
      and table.concat(docs_list, ", ")
    or "(no project Markdown truth docs found; inspect repository code & tests directly)"
  local audit_brief = (type(config.options.audit_brief) == "string" and config.options.audit_brief ~= "")
    and config.options.audit_brief
    or config.defaults.audit_brief
  local latest_audit = M.latest_audit_artifact(run)
  local feedback_clause = latest_audit ~= "none" and (" and rework findings in `" .. latest_audit .. "`") or ""

  local ctx = {
    root = run.root,
    goal = goal_text,
    stage = stage,
    role = (def and def.role) or "main",
    workflow = run.workflow or "sdd",
    artifact = artifact,
    prev_artifact = prev_artifact,
    feedback_artifact = latest_audit ~= "none" and latest_audit or prev_artifact,
    feedback_clause = feedback_clause,
    docs = docs_text,
    audit_brief = audit_brief,
    round = round,
    snapshot = st.snapshot or "working-tree",
    angle = angle,
    angle_desc = angle_desc,
  }

  local out
  if def and type(def.prompt) == "string" and def.prompt ~= "" then
    out = (def.prompt:gsub("{([%w_]+)}", function(k)
      return tostring(ctx[k] or ("{" .. k .. "}"))
    end))
  elseif def and def.fresh_context == true and type(presets.build_blind_audit_prompt) == "function" then
    local tpl = presets.build_blind_audit_prompt(
      ("You are an independent Fresh-Context Full Auditor (Round #{round}, Snapshot `{snapshot}`) for `{root}`."),
      "Goal / Context: {goal}",
      "Write only concrete, evidence-backed findings (severity, file:line, evidence, project-level impact, recommended direction, expected benefits/costs/risks) into `{artifact}`."
    )
    out = (tpl:gsub("{([%w_]+)}", function(k)
      return tostring(ctx[k] or ("{" .. k .. "}"))
    end))
  else
    out = (
      "You are the %s Agent running stage '%s' of workflow '%s' in `%s`.\n"
      .. "Goal: %s\n"
      .. "Reference `%s` and write your stage output into `%s`."
    ):format(ctx.role, stage, ctx.workflow, run.root, goal_text, prev_artifact, artifact)
  end

  if
    type(run.extra_prompt) == "string"
    and run.extra_prompt ~= ""
    and (run.extra_prompt_stage == nil or run.extra_prompt_stage == stage)
  then
    out = out .. "\n\nAdditional context:\n" .. run.extra_prompt
  end
  return out
end

return M
