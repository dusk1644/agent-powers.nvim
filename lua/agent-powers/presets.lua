-- Built-in workflow presets (sdd, audit, wiki).
-- Prompt bodies live in `prompts/*.md`; this module only wires stage metadata and role lines.

local prompts = require("agent-powers.prompts")

local M = {}

---Compose the shared read-only blind audit prompt around stage-specific role/scope/closing lines.
---@param role_line string
---@param scope_line string
---@param close_line string
---@return string
function M.build_blind_audit_prompt(role_line, scope_line, close_line)
  return prompts.render("blind_audit", {
    role_line = role_line,
    scope_line = scope_line,
    close_line = close_line,
  })
end

local function implementation_prompt(role_line, source_line, triage_prefix, close_line)
  return prompts.render("implementation", {
    role_line = role_line,
    source_line = source_line,
    triage_prefix = triage_prefix,
    close_line = close_line,
  })
end

M.PRESETS = {
  sdd = {
    description = "Specify deeply -> Implement continuously -> Audit independently (Blind Full Audit)",
    stages = {
      {
        name = "spec",
        role = "main",
        artifact_key = "spec",
        evidence = "artifact",
        prompt = prompts.render("sdd_spec"),
      },
      {
        name = "implement",
        role = "main",
        artifact_key = "spec",
        evidence = "code_or_artifact",
        prompt = implementation_prompt(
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
        prompt = M.build_blind_audit_prompt(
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
        prompt = M.build_blind_audit_prompt(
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
        prompt = implementation_prompt(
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
        prompt = M.build_blind_audit_prompt(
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
        prompt = prompts.render("wiki_ingest"),
      },
      {
        name = "query",
        role = "main",
        artifact_key = "wiki_index",
        evidence = "code_or_artifact",
        prompt = prompts.render("wiki_query"),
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
        prompt = prompts.render("wiki_lint"),
      },
    },
  },
}

return M
