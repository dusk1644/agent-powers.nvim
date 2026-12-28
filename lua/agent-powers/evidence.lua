-- Stage evidence hashing and gate verification for agent-powers.nvim.

local config = require("agent-powers.config")
local docs = require("agent-powers.docs")

local M = {}

-- Explains exactly which parts of a seeded artifact count as evidence, so a blocked gate
-- tells the user what to write instead of only that a hash did not change.
local AUDIT_TEMPLATE_HINT =
  "write findings under sections 1-3 and fill the `## Convergence Assessment` values; seeded `## Snapshot & Scope` metadata and unticked template lines do not count"
local STAGE_TEMPLATE_HINT = "replace the seeded template lines with real stage output"

---Compute a content hash of a file on disk (nil if missing/unreadable).
---@param path string
---@return string|nil
function M.file_hash(path)
  if type(path) ~= "string" or path == "" or vim.fn.filereadable(path) ~= 1 then
    return nil
  end
  local ok, lines = pcall(vim.fn.readfile, path)
  if not ok or type(lines) ~= "table" then
    return nil
  end
  return vim.fn.sha256(table.concat(lines, "\n"))
end

---Extract non-template substantive content lines from a Markdown artifact.
---Only ignores seeded template metadata bullets inside their corresponding template sections
---(`## Snapshot & Scope` and `## Convergence Assessment`) so real findings in body sections are never dropped.
---@param lines string[]
---@param is_audit boolean
---@return string[]
local function substantive_lines(lines, is_audit)
  local out = {}
  local current_section = ""
  for _, raw in ipairs(lines or {}) do
    local s = vim.trim(raw)
    if s ~= "" then
      local skip = false
      if s:match("^#+%s*") then
        current_section = vim.trim((s:gsub("^#+%s*", ""))):lower()
        skip = true
      elseif s:match("^<!%-%-.*%-%->$") then
        skip = true
      elseif s == "-" or s == "*" or s == "- [ ]" or s == "* [ ]" then
        skip = true
      elseif is_audit then
        local lower = s:lower()
        local section_prefixes = docs.AUDIT_META_SECTIONS and docs.AUDIT_META_SECTIONS[current_section] or nil
        if section_prefixes then
          for _, pref in ipairs(section_prefixes) do
            if current_section == "snapshot & scope" or pref == "- human disposition:" then
              if lower:sub(1, #pref) == pref then
                skip = true
                break
              end
            elseif pref == "- convergence recommendation" then
              if lower:sub(1, #pref) == pref and not lower:find("%[x%]") then
                skip = true
                break
              end
            elseif lower == pref or (lower:sub(1, #pref) == pref and vim.trim(lower:sub(#pref + 1)) == "") then
              skip = true
              break
            end
          end
        end
      end
      if not skip then
        out[#out + 1] = s
      end
    end
  end
  return out
end

---Compute a hash over normalized substantive (non-template, non-whitespace) lines of a file.
---Prevents whitespace-only or empty-bullet edits from spoofing stage evidence gates.
---@param path string
---@param is_audit? boolean
---@return string|nil hash, integer substantive_count
function M.substantive_hash(path, is_audit)
  if type(path) ~= "string" or path == "" or vim.fn.filereadable(path) ~= 1 then
    return nil, 0
  end
  local ok, lines = pcall(vim.fn.readfile, path)
  if not ok or type(lines) ~= "table" then
    return nil, 0
  end
  local body = substantive_lines(lines, is_audit == true)
  return vim.fn.sha256(table.concat(body, "\n")), #body
end

---Verify real stage-specific evidence before opening or approving a human gate.
---Different stage types require matching evidence instead of mechanical Markdown edits:
--- - Spec stages: artifact exists, substantive content changed from stage launch baseline, and is non-empty.
--- - Audit/Re-Audit stages (fresh_context): round report exists, substantive content changed from seeded template, and is non-empty.
--- - Implementation/Fix/other stages: either working-tree snapshot changed since stage start OR artifact gained substantive updates.
---@param run table
---@param stage string
---@param opts? { current_snapshot?: string }
---@return boolean ok, string|nil reason
function M.verify_stage_evidence(run, stage, opts)
  opts = opts or {}
  local def = config.stage_def(run, stage)
  local st = run.stages and run.stages[stage] or {}
  local rnum = (st.round and st.round > 0) and st.round or 1
  local path = docs.artifact_path(stage, run.root, run, rnum)
  local fname = vim.fs.basename(path)

  local is_audit = docs.is_audit_stage(def)
  local evidence_mode = config.stage_evidence_mode(def)

  local function check_artifact_updated()
    if vim.fn.filereadable(path) ~= 1 then
      return false, ("artifact `%s` does not exist"):format(fname)
    end
    local cur_hash, body_count = M.substantive_hash(path, is_audit)
    if not cur_hash then
      return false, ("artifact `%s` could not be read"):format(fname)
    end
    local hint = is_audit and AUDIT_TEMPLATE_HINT or STAGE_TEMPLATE_HINT
    if body_count == 0 then
      return false, ("artifact `%s` contains only headings, blanks, or untouched template text - %s"):format(fname, hint)
    end
    if st.artifact_baseline_hash and cur_hash == st.artifact_baseline_hash then
      return false, ("artifact `%s` has no substantive changes since stage launch - %s"):format(fname, hint)
    end
    return true, nil
  end

  if evidence_mode == "artifact" then
    local art_ok, art_err = check_artifact_updated()
    if not art_ok then
      return false, art_err
    end
    if
      is_audit
      and type(st.snapshot) == "string"
      and st.snapshot ~= ""
      and st.snapshot ~= "nogit"
      and st.snapshot ~= "timeout"
      and opts.current_snapshot ~= nil
    then
      if opts.current_snapshot == "timeout" then
        return false, "working-tree snapshot timed out during read-only audit — inspect `git status` manually"
      end
      if opts.current_snapshot ~= "nogit" and opts.current_snapshot ~= st.snapshot then
        return false, ("working tree changed during read-only audit (%s -> %s)"):format(
          st.snapshot,
          tostring(opts.current_snapshot)
        )
      end
    end
    return true, nil
  end

  -- Implementation / Fix / general execution stages: accept EITHER working-tree code changes
  -- (when backed by a deterministic Git snapshot) OR a substantive artifact update.
  local start_snap = st.start_snapshot
  local cur_snap = opts.current_snapshot
  if
    type(start_snap) == "string"
    and start_snap ~= ""
    and start_snap ~= "nogit"
    and start_snap ~= "timeout"
    and type(cur_snap) == "string"
    and cur_snap ~= ""
    and cur_snap ~= "nogit"
    and cur_snap ~= "timeout"
    and cur_snap ~= start_snap
  then
    return true, nil
  end
  local art_ok, art_err = check_artifact_updated()
  if art_ok then
    return true, nil
  end
  return false, ("no code changes detected since stage start and %s"):format(tostring(art_err))
end

return M
