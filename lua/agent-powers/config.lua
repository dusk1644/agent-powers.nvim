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

M.DEFAULT_DOC_CANDIDATES = {
  "README.md",
  "product.md",
  "spec.md",
  "plan.md",
  "AGENTS.md",
  "agents.md",
  "checklist.md",
  "architecture.md",
  "conventions.md",
  "roadmap.md",
  "schema.md",
  "wiki/schema.md",
  "wiki/index.md",
  ".avim/README.md",
  ".avim/spec.md",
  ".avim/agents.md",
  ".avim/checklist.md",
  ".avim/architecture.md",
  ".avim/conventions.md",
  ".avim/roadmap.md",
}

local function build_blind_audit_prompt(role_line, scope_line, close_line)
  return role_line .. "\n"
    .. "Blind Fresh-Context Hygiene: you have zero prior conversation history by design. Base your judgment strictly on the current repository code, runnable tests, and the listed project truth docs (including `decisions/*.md` for formally settled trade-offs). Do NOT read or anchor on prior audit reports (`audit-round-*.md`, `audit-log.md`, `audit-plan.md`), and do NOT rely on cross-session memory.\n"
    .. scope_line .. "\n"
    .. "Project truth docs to read: {docs}\n"
    .. "Audit brief: {audit_brief}\n"
    .. "Focus: {angle_desc}\n"
    .. "Conduct a holistic Full Project Audit (NOT a line-by-line hunk review) covering three observation layers (spanning Correctness, Architecture, Simplicity, Product Truth, and UX/DX — leave any clean area empty; never invent findings to pad sections):\n"
    .. "1. Product Direction — are we building the right thing, honoring positioning, boundaries, UX/DX coherence, and restraint?\n"
    .. "2. Architecture & Structure — are responsibilities clean, modules readable, abstractions justified, and free of defensive patch accumulation from earlier fixes?\n"
    .. "3. Simplicity, Consistency & Implementation Quality — doc-vs-code Product Truth, real bugs on realistic user paths, reliability, and tests.\n"
    .. "Stay pragmatic and material (the cure must never be worse than the disease): do NOT hunt for hyper-obscure theoretical edge cases or contrived scenarios whose fix would require heavy defensive code that introduces more complexity and new bug surface than the real-world risk justifies, and do NOT refactor merely to reduce line counts.\n"
    .. "STRICTLY READ-ONLY: do NOT modify repository code.\n"
    .. close_line
end

local function build_implementation_prompt(role_line, source_line, triage_prefix, close_line)
  return role_line .. "\n"
    .. "Project truth docs: {docs}\n"
    .. source_line .. "\n"
    .. triage_prefix .. " triage EVERY finding against product philosophy into one of four buckets and record a concise Markdown triage table (`Finding | Bucket | Resolution | Verification`):\n"
    .. "  (1) Structural fix / simplification  (2) Minimal local bugfix  (3) De-scope / make promise honest instead of piling on defensive code whose complexity and new bug surface outweigh the real risk (Complexity Must Pay Rent)  (4) Reject with proof (false positive, theoretical over-engineering, or harms differentiation; record lasting architectural trade-offs in `decisions/*.md` or architecture truth docs so future blind audits treat them as settled project truth).\n"
    .. "Apply the accepted changes cleanly, run the relevant automated tests (covering default/nil-argument fallback paths, not only explicit-argument calls), and perform a brief Pre-Gate Self-Audit on your own `git diff`:\n"
    .. "  - Sweep the entire repository for stale callers whenever renaming, moving, or removing any symbol or module.\n"
    .. "  - Check Truth Loop across code, docs, prompts, and user-facing messages.\n"
    .. "  - Verify every added layer of complexity earns its cost.\n"
    .. close_line
end

M.build_blind_audit_prompt = build_blind_audit_prompt

M.PRESETS = {
  sdd = {
    description = "Specify deeply -> Implement continuously -> Audit independently (Blind Full Audit)",
    stages = {
      {
        name = "spec",
        role = "main",
        artifact_key = "spec",
        evidence = "artifact",
        prompt = "You are running the SDD Project Knowledge & Specification stage in `{root}`.\n"
          .. "Goal: {goal}\n"
          .. "Existing project truth docs: {docs}\n"
          .. "1. Inspect the existing codebase, tests, and truth docs first.\n"
          .. "2. Surface ambiguities, trade-offs, and architectural boundaries; ask concise, high-signal questions if anything is unclear.\n"
          .. "3. Update the relevant project truth docs (primary spec `{artifact}`, plus `AGENTS.md` / `checklist.md` / `architecture.md` / `README.md` as scope warrants): spec defines product intent, non-goals, and constraints; checklist defines verifiable completion criteria.\n"
          .. "Do NOT edit production code during this stage. Stop after updating docs and wait for explicit human approval.",
      },
      {
        name = "implement",
        role = "main",
        artifact_key = "spec",
        evidence = "code_or_artifact",
        prompt = build_implementation_prompt(
          "You are the continuous Implementation Agent in `{root}`.\nGoal: {goal}",
          "Read the approved specification in `{artifact}`{feedback_clause}.",
          "If addressing rework findings,",
          "Report modified files, triage decisions (if rework), self-audit checks, and exact test results when finished."
        ),
      },
      {
        name = "audit",
        role = "auditor",
        artifact_key = "audit",
        evidence = "artifact",
        avoid_role = "main",
        fresh_context = true,
        repeatable = true,
        rework_stage = "implement",
        prompt = build_blind_audit_prompt(
          "You are an independent Fresh-Context Full Auditor (Round #{round}, Snapshot `{snapshot}`) for `{root}`.",
          "Goal / Context: {goal}",
          "Write only concrete, evidence-backed findings (severity, file:line, evidence, project-level impact, recommended direction, expected benefits/costs/risks) into `{artifact}`, and close with your honest assessment of remaining risk and test coverage."
        ),
      },
    },
  },
  audit = {
    description = "Independent Blind Full Audit: Audit -> Fix -> Fresh-Context Re-Audit",
    stages = {
      {
        name = "audit",
        role = "auditor",
        artifact_key = "audit",
        evidence = "artifact",
        avoid_role = "main",
        fresh_context = true,
        repeatable = true,
        prompt = build_blind_audit_prompt(
          "You are an independent Fresh-Context Full Auditor (Round #{round}, Snapshot `{snapshot}`) for `{root}`.",
          "Scope / Goal: {goal}",
          "Write only concrete, evidence-backed findings (severity, file:line, evidence, project-level impact, recommended direction, expected benefits/costs/risks) into `{artifact}`."
        ),
      },
      {
        name = "fix",
        role = "main",
        artifact_key = "audit",
        evidence = "code_or_artifact",
        prompt = build_implementation_prompt(
          "You are the Implementation Agent in `{root}`.",
          "Review the verified findings in `{feedback_artifact}` (goal: {goal}).",
          "Before coding,",
          "Add focused regression tests when appropriate, and summarize triage decisions, modified files, self-audit findings, and exact test results."
        ),
      },
      {
        name = "reaudit",
        role = "auditor",
        artifact_key = "audit",
        evidence = "artifact",
        avoid_role = "main",
        fresh_context = true,
        repeatable = true,
        rework_stage = "fix",
        prompt = build_blind_audit_prompt(
          "You are a brand-new Fresh-Context Full Auditor (Round #{round}, Snapshot `{snapshot}`) for `{root}`.",
          "Goal / Context: {goal}",
          "Write evidence-backed findings (including regressions or remaining structural weaknesses) and your honest risk assessment into `{artifact}`."
        ),
      },
    },
  },
  wiki = {
    description = "Compounding LLM Wiki: Ingest (raw -> wiki) -> Query & Synthesize -> Blind Lint",
    stages = {
      {
        name = "ingest",
        role = "main",
        artifact_key = "wiki_log",
        evidence = "code_or_artifact",
        prompt = "You are the continuous LLM Wiki Maintainer in `{root}`.\n"
          .. "Goal: {goal}\n"
          .. "Vault schema & truth docs: {docs}\n"
          .. "Read existing vault conventions and `wiki/index.md` first{feedback_clause}.\n"
          .. "1. Treat `raw/` as STRICTLY IMMUTABLE (read-only ground truth — NEVER edit or delete files in `raw/`). Initialize `raw/` and `wiki/` (`wiki/sources/`, `wiki/entities/`, `wiki/concepts/`, `wiki/synthesis/` unless vault schema defines another layout) if missing.\n"
          .. "2. Follow two-step source-grounded ingest for the target raw source(s) (or verified lint rework findings): first extract verifiable claims and explicit citations back to `raw/`, then create or update cross-linked Markdown pages across `wiki/` with bi-directional links (`[label](../concepts/topic.md)` for native Vim `gf` + Obsidian, or `[[wikilinks]]` if the vault schema specifies).\n"
          .. "3. Update `wiki/index.md` so every wiki page has a crisp one-line summary for index-routed retrieval (no vector RAG needed).\n"
          .. "4. Append a chronological entry (`## [YYYY-MM-DD] ingest | <subject>`) to `{artifact}`.\n"
          .. "Summarize ingested sources, updated/created wiki pages, cross-links added, and any detected contradictions.",
      },
      {
        name = "query",
        role = "main",
        artifact_key = "wiki_index",
        evidence = "code_or_artifact",
        prompt = "You are the continuous LLM Wiki Synthesizer in `{root}`.\n"
          .. "Goal / Question: {goal}\n"
          .. "Vault schema & truth docs: {docs}\n"
          .. "1. Read `{artifact}` (`wiki/index.md`) first as the master routing table, then follow links across `wiki/` pages (consult `raw/` only to verify exact quotes or citations).\n"
          .. "2. Synthesize a clear, source-cited answer, comparison, or analysis for the goal above.\n"
          .. "3. File durable high-value synthesis back into `wiki/synthesis/` (or the vault schema's designated folder) as a cross-linked Markdown page so knowledge compounds instead of disappearing in chat history, refresh `{artifact}`, and append `## [YYYY-MM-DD] query | <subject>` to `wiki/log.md`.\n"
          .. "Never edit files in `raw/`. Report cited pages and any newly filed synthesis pages.",
      },
      {
        name = "lint",
        role = "auditor",
        artifact_key = "audit",
        evidence = "artifact",
        avoid_role = "main",
        fresh_context = true,
        repeatable = true,
        rework_stage = "ingest",
        prompt = "You are an independent Fresh-Context Wiki Auditor (Round #{round}, Snapshot `{snapshot}`) for `{root}`.\n"
          .. "Blind Fresh-Context Hygiene: you have zero prior conversation history by design. Base your audit strictly on the current vault files (`raw/`, `wiki/`, and listed schema docs). Do NOT read prior audit/lint reports (`audit-round-*.md`, `audit-log.md`, `audit-plan.md`) and do NOT rely on cross-session memory.\n"
          .. "Scope / Goal: {goal}\n"
          .. "Vault schema & truth docs: {docs}\n"
          .. "Focus: {angle_desc}\n"
          .. "Audit the entire `wiki/` knowledge base against immutable `raw/` sources and vault schema across four concrete checks (leave any clean area empty; never invent issues to pad sections):\n"
          .. "1. Contradictions & Factual Drift — claims across `wiki/` pages that conflict with each other or with `raw/` sources, or assertions missing source citations.\n"
          .. "2. Link, Backlink & Index Hygiene — broken Markdown links / `[[wikilinks]]`, orphan pages with zero inbound links, `wiki/` pages missing from `wiki/index.md`, or duplicate concept/entity pages.\n"
          .. "3. Staleness & Knowledge Gaps — outdated summaries superseded by newer `raw/` sources, or recurring high-value concepts lacking a dedicated page.\n"
          .. "4. Raw Immutability — verify `raw/` sources were not altered.\n"
          .. "Stay pragmatic and material: focus on factual accuracy, link integrity, and real retrieval utility; do NOT nitpick prose phrasing or demand pages for trivial terms.\n"
          .. "STRICTLY READ-ONLY: do NOT modify vault files.\n"
          .. "Write only concrete, evidence-backed findings (severity, file:line, evidence, impact, recommended fix) and a Convergence Assessment into `{artifact}`.",
      },
    },
  },
}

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
  -- Multi-dimensional project truth docs (README, product/spec/plan, AGENTS, checklist, architecture, etc.).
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
