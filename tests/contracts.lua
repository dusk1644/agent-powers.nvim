-- Headless contract & reliability test suite for agent-powers.nvim:
--   - Public API boundary (zero private agent-buffer.* submodule imports)
--   - Declarative stage metadata without hardcoded built-in stage names
--   - Explicit error propagation from resolve_stages & healthcheck
--   - Bounded per-root history, atomic persistence & lock cleanup
--   - Async Git snapshots & honest timeout handling on AgentBufferExit
--   - Bounded truth-doc discovery (exclude_docs, max_docs, max_doc_bytes, decisions/)
--   - Visible artifact write errors & section-scoped audit evidence parsing

local function assert_eq(actual, expected, label)
  if actual ~= expected then
    error(("FAIL [%s]: expected %s, got %s"):format(label, vim.inspect(expected), vim.inspect(actual)))
  end
end

local function assert_true(cond, label)
  if not cond then
    error("FAIL [" .. label .. "]: expected truthy value")
  end
end

local script = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p"):gsub("\\", "/")
local ap_root = script:match("^(.*)/tests/contracts%.lua$")
assert_true(ap_root ~= nil, "resolve agent-powers.nvim root")
local parent = vim.fs.dirname(ap_root)
local ab_root = parent .. "/agent-buffer.nvim"

vim.opt.rtp:prepend(ab_root)
vim.opt.rtp:prepend(ap_root)

local tmp_state = vim.fn.tempname()
local tmp_proj = vim.fn.tempname()
vim.fn.mkdir(tmp_proj, "p")
vim.g.agent_powers_state_dir = tmp_state

local ok_test, test_err = pcall(function()
  local ab = require("agent-buffer")
  ab.setup()

  local ap = require("agent-powers")
  local config = require("agent-powers.config")
  local docs = require("agent-powers.docs")
  local health = require("agent-powers.health")
  local runtime = require("agent-powers.runtime")
  local state = require("agent-powers.state")

  -- 1. Public API boundary: agent-powers Lua modules MUST NOT import private agent-buffer.* submodules
  --    or read internal vim.b[...].agent_buffer directly (must use ab.status()).
  local lua_files = vim.fn.glob(ap_root .. "/lua/agent-powers/*.lua", false, true)
  assert_true(#lua_files >= 9, "found agent-powers Lua modules")
  for _, file in ipairs(lua_files) do
    local content = table.concat(vim.fn.readfile(file), "\n")
    assert_true(
      content:find('require%s*%(?%s*["\']agent%-buffer%.') == nil,
      "module " .. vim.fs.basename(file) .. " must not import private agent-buffer.* submodules"
    )
    assert_true(
      content:find('%.agent_buffer') == nil,
      "module " .. vim.fs.basename(file) .. " must use ab.status() instead of reading internal vim.b.agent_buffer"
    )
  end

  -- 2. resolve_stages propagates errors (never silently falls back to sdd) & healthcheck reports invalid workflows
  ap.setup({
    default_workflow = "missing_workflow_xyz",
    workflows = {
      broken_empty = { description = "empty", stages = {} },
    },
  })
  local bad_defs, bad_err = config.resolve_stages("missing_workflow_xyz")
  assert_eq(bad_defs, nil, "resolve_stages returns nil for unknown workflow")
  assert_true(type(bad_err) == "string" and bad_err:find("unknown workflow", 1, true) ~= nil, "resolve_stages returns error message")

  local bad_names, bad_names_err = config.stage_names("broken_empty")
  assert_eq(#bad_names, 0, "stage_names returns empty table for invalid workflow")
  assert_true(type(bad_names_err) == "string", "stage_names propagates error")

  local orig_health = vim.health
  local health_errors = {}
  vim.health = {
    start = function() end,
    ok = function() end,
    info = function() end,
    warn = function() end,
    error = function(msg) health_errors[#health_errors + 1] = tostring(msg) end,
  }
  health.check()
  vim.health = orig_health
  local joined_herr = table.concat(health_errors, "\n")
  assert_true(joined_herr:find("missing_workflow_xyz", 1, true) ~= nil, "healthcheck reports invalid default_workflow")
  assert_true(joined_herr:find("broken_empty", 1, true) ~= nil, "healthcheck reports invalid custom workflow")

  -- 3. Declarative metadata-driven custom stage names (no built-in stage name hardcoding)
  ap.setup({
    workflows = {
      custom_chain = {
        description = "Proposal -> Craft -> Blind Review",
        stages = {
          { name = "proposal", role = "main", evidence = "artifact" },
          { name = "craft", role = "main" },
          { name = "blind_check", role = "auditor", fresh_context = true, repeatable = true, rework_stage = "craft" },
        },
      },
    },
  })
  local wf, wf_err = config.get_workflow("custom_chain")
  assert_true(wf ~= nil and wf_err == nil, "custom_chain validates cleanly")
  local d_prop = wf.stages[1]
  local d_craft = wf.stages[2]
  local d_blind = wf.stages[3]
  assert_eq(config.stage_evidence_mode(d_prop, d_prop.name), "artifact", "proposal honors explicit evidence=artifact")
  assert_eq(config.stage_evidence_mode(d_craft, d_craft.name), "code_or_artifact", "craft defaults to code_or_artifact")
  assert_eq(config.stage_evidence_mode(d_blind, d_blind.name), "artifact", "fresh_context blind_check defaults to artifact evidence")
  assert_eq(docs.is_audit_stage(d_prop, d_prop.name), false, "proposal is not an audit stage")
  assert_eq(docs.is_audit_stage(d_blind, d_blind.name), true, "fresh_context blind_check is an audit stage")
  assert_eq(config.artifact_filename(d_prop, d_prop.name, 1), "proposal.md", "non-builtin stage artifact defaults to <name>.md")
  assert_eq(config.artifact_filename(d_blind, d_blind.name, 2), "audit-round-2.md", "fresh_context stage defaults to arts.audit template")

  -- 4. Bounded history per project root + per-project isolated store file + atomic write failure (no non-atomic fallback)
  local run_b = ap.start("Bounded history check", { root = tmp_proj, workflow = "sdd", launch = false })
  run_b.audit_rounds = {}
  run_b.gate_overrides = {}
  for i = 1, state.MAX_AUDIT_ROUNDS + 12 do
    run_b.audit_rounds[#run_b.audit_rounds + 1] = { round = i, stage = "audit", status = "approved" }
    run_b.gate_overrides[#run_b.gate_overrides + 1] = { stage = "audit", at = i, missing = "test" }
  end
  run_b.audit_round_seq = state.MAX_AUDIT_ROUNDS + 12
  assert_eq(state.save(run_b), true, "state.save succeeds with oversized history")
  state._reset_for_test()
  local reloaded = state.get(tmp_proj)
  assert_eq(#reloaded.audit_rounds, state.MAX_AUDIT_ROUNDS, "audit_rounds trimmed to MAX_AUDIT_ROUNDS")
  assert_eq(reloaded.audit_rounds[1].round, 13, "oldest audit rounds pruned, newest kept")
  assert_eq(reloaded.audit_round_seq, state.MAX_AUDIT_ROUNDS + 12, "audit_round_seq remains monotonic after pruning")
  assert_eq(#reloaded.gate_overrides, state.MAX_GATE_OVERRIDES, "gate_overrides trimmed to MAX_GATE_OVERRIDES")
  local run_files = vim.fn.glob(tmp_state .. "/runs/*.json", false, true)
  assert_true(#run_files >= 1, "workflow state persisted in isolated per-project runs/<hash>.json")

  -- Atomic write fails cleanly when target is an existing directory (no non-atomic corruption)
  local dir_target = tmp_proj .. "/cannot_overwrite_dir"
  vim.fn.mkdir(dir_target, "p")
  local ok_atomic, atomic_err = state.write_file_atomic(dir_target, { "data" })
  assert_eq(ok_atomic, false, "write_file_atomic returns false when rename cannot overwrite directory")
  assert_true(type(atomic_err) == "string" and atomic_err ~= "", "write_file_atomic returns error message")

  -- 5. ensure_artifact surfaces write errors visibly instead of silently ignoring them
  ap.setup({
    workflows = {
      dir_clash = {
        stages = { { name = "badart", role = "main", artifact = "cannot_overwrite_dir", evidence = "artifact" } },
      },
    },
  })
  local clash_run, clash_err = ap.start("Dir clash", { root = tmp_proj, workflow = "dir_clash", launch = false })
  assert_eq(clash_run, nil, "start fails when initial artifact path cannot be written")
  assert_true(type(clash_err) == "string" and clash_err:find("failed to write artifact", 1, true) ~= nil, "ensure_artifact error propagated")

  -- 6. Bounded discover_docs: decisions/, exclude_docs, max_doc_bytes, max_docs
  local doc_dir = vim.fn.tempname()
  vim.fn.mkdir(doc_dir .. "/decisions", "p")
  vim.fn.writefile({ "# Readme" }, doc_dir .. "/README.md")
  vim.fn.writefile({ "# Internal" }, doc_dir .. "/internal-notes.md")
  vim.fn.writefile({ "# ADR 1" }, doc_dir .. "/decisions/001-arch.md")
  vim.fn.writefile({ string.rep("x", 2048) }, doc_dir .. "/huge.md")
  for i = 1, 5 do
    vim.fn.writefile({ "# Extra " .. i }, ("%s/extra-%d.md"):format(doc_dir, i))
  end

  ap.setup({
    exclude_docs = { "internal-notes.md", "^extra%-[345]%.md$" },
    max_doc_bytes = 512,
    max_docs = 3,
  })
  local found_docs = docs.discover_docs(doc_dir)
  local found_str = table.concat(found_docs, ",")
  assert_true(#found_docs <= 3, "discover_docs respects max_docs bound")
  assert_true(found_str:find("README.md", 1, true) ~= nil, "discover_docs keeps prioritized README.md")
  assert_true(found_str:find("internal-notes.md", 1, true) == nil, "discover_docs excludes exact exclude_docs entry")
  assert_true(found_str:find("huge.md", 1, true) == nil, "discover_docs skips files larger than max_doc_bytes")

  ap.setup({ exclude_docs = { "internal-notes.md", "^extra%-" }, max_doc_bytes = 512, max_docs = 10 })
  local found_with_adr = table.concat(docs.discover_docs(doc_dir), ",")
  assert_true(found_with_adr:find("decisions/001-arch.md", 1, true) ~= nil, "discover_docs discovers decisions/*.md")
  assert_true(found_with_adr:find("extra-1.md", 1, true) == nil, "discover_docs supports Lua pattern in exclude_docs")
  vim.fn.delete(doc_dir, "rf")

  -- 7. Section-scoped audit substantive_hash: body findings starting with `- Focus:` or `- Round:` are NOT stripped
  local aud_file = tmp_proj .. "/body-meta-audit.md"
  vim.fn.writefile({
    "# Fresh-Context Full Project Audit — Round 1",
    "",
    "## Snapshot & Scope",
    "",
    "- Round: 1",
    "- Snapshot: abc123",
    "- Focus: full",
    "- Auditor: codex",
    "",
    "## 1. Product Direction",
    "",
    "- Focus: boundary leaks in core/init.lua:42",
  }, aud_file)
  local evidence = require("agent-powers.evidence")
  local _, body_cnt = evidence.substantive_hash(aud_file, true)
  assert_eq(body_cnt, 1, "substantive finding starting with '- Focus:' in body section is preserved")

  -- 8. Async Git snapshot matches sync snapshot, and snapshot timeout on AgentBufferExit is reported honestly
  local git_dir = vim.fn.tempname()
  vim.fn.mkdir(git_dir, "p")
  local function g(args)
    local cmd = { "git", "-C", git_dir }
    for _, a in ipairs(args) do cmd[#cmd + 1] = a end
    assert_eq(vim.system(cmd, { text = true }):wait().code, 0, "git " .. table.concat(args, " "))
  end
  g({ "init" })
  g({ "config", "user.email", "test@example.com" })
  g({ "config", "user.name", "aVim Test" })
  vim.fn.writefile({ "return 1" }, git_dir .. "/a.lua")
  g({ "add", "a.lua" })
  g({ "commit", "-m", "init" })
  vim.fn.writefile({ "return 2" }, git_dir .. "/a.lua")

  local sync_snap = runtime.capture_snapshot(git_dir)
  local async_snap = nil
  runtime.capture_snapshot_async(git_dir, nil, function(s) async_snap = s end)
  assert_true(vim.wait(4000, function() return async_snap ~= nil end, 15), "capture_snapshot_async returned")
  assert_eq(async_snap, sync_snap, "capture_snapshot_async matches capture_snapshot digest")

  -- Non-Git projects explicitly report "nogit" instead of fabricating a clean snapshot digest
  local nogit_dir = vim.fn.tempname()
  vim.fn.mkdir(nogit_dir, "p")
  vim.fn.writefile({ "plain note" }, nogit_dir .. "/note.md")
  assert_eq(runtime.capture_snapshot(nogit_dir), "nogit", "capture_snapshot returns nogit outside Git repositories")
  vim.fn.delete(nogit_dir, "rf")

  -- Simulate timeout during read-only audit exit: stage flagged needs_attention with timeout note, NOT modified_tree=true
  ap.setup({})
  local orig_spawn = ab.spawn
  local orig_status = ab.status
  local orig_avail = runtime.available_profiles
  local orig_async = runtime.capture_snapshot_async
  runtime.available_profiles = function() return { "claude", "codex" }, "claude" end
  local timeout_buf = nil
  local mock_status = {}
  ab.spawn = function(prof, sopts)
    timeout_buf = vim.api.nvim_create_buf(false, true)
    mock_status[timeout_buf] = { bufnr = timeout_buf, profile = prof, status = "running", running = true, cwd = sopts and sopts.cwd }
    return timeout_buf, nil
  end
  ab.status = function(b)
    return mock_status[b] or orig_status(b)
  end
  runtime.capture_snapshot_async = function(_, _, cb)
    vim.schedule(function() cb("timeout") end)
  end

  ap.start("Timeout honesty check", { root = git_dir, workflow = "audit", launch = false })
  assert_eq(ap.run_stage("audit", { root = git_dir }), true, "audit started")
  local aud_path = ap.current(git_dir).audit_rounds[1].artifact
  vim.fn.writefile({ "# Findings", "", "- Real issue found" }, aud_path)
  vim.api.nvim_exec_autocmds("User", { pattern = "AgentBufferExit", data = { bufnr = timeout_buf, exit_code = 0 } })
  assert_true(
    vim.wait(2000, function()
      local cur = ap.current(git_dir)
      return cur and cur.stages.audit.status ~= "running"
    end, 15),
    "async timeout exit processed"
  )
  local after_to = ap.current(git_dir)
  assert_eq(after_to.stages.audit.status, "needs_attention", "snapshot timeout flags needs_attention")
  assert_eq(after_to.audit_rounds[1].modified_tree, false, "snapshot timeout does NOT falsely report modified_tree=true")
  assert_true(tostring(after_to.stages.audit.note):find("timed out", 1, true) ~= nil, "stage note explains snapshot timeout honestly")

  ab.spawn = orig_spawn
  ab.status = orig_status
  runtime.available_profiles = orig_avail
  runtime.capture_snapshot_async = orig_async
  if timeout_buf and vim.api.nvim_buf_is_valid(timeout_buf) then
    pcall(vim.api.nvim_buf_delete, timeout_buf, { force = true })
  end
  vim.fn.delete(git_dir, "rf")

  -- 9. True side-effect-free dry_run, rework pending/approved rejection, unified forced-approve audit trail,
  --    and case-insensitive Windows project-root store keys
  local dry_dir = vim.fn.tempname()
  vim.fn.mkdir(dry_dir, "p")
  runtime.available_profiles = function() return { "claude", "codex" }, "claude" end
  local dry_run_rec = ap.start("Dry-run purity check", { root = dry_dir, workflow = "audit", launch = false })
  assert_eq(dry_run_rec.audit_round_seq, 0, "audit_round_seq starts at 0")
  local dry_expected_art = ap.artifact_path("audit", dry_dir, dry_run_rec, 1)
  assert_eq(vim.fn.filereadable(dry_expected_art), 0, "audit-round-1.md does not exist before dry_run")

  local ok_dry, err_dry, dry_plan = ap.run_stage("audit", { root = dry_dir, dry_run = true })
  assert_eq(ok_dry, true, "dry_run succeeds: " .. tostring(err_dry))
  assert_true(type(dry_plan) == "table" and dry_plan.round == 1 and type(dry_plan.prompt) == "string", "dry_run returns planned launch details")
  assert_eq(vim.fn.filereadable(dry_expected_art), 0, "dry_run MUST NOT write audit-round-1.md to disk")
  assert_eq(vim.fn.isdirectory(state.audit_dir_path(dry_dir)), 0, "dry_run MUST NOT create isolated audit directory on disk")
  local after_dry = ap.current(dry_dir)
  assert_eq(after_dry.audit_round_seq, 0, "dry_run MUST NOT increment audit_round_seq")
  assert_eq(after_dry.stages.audit.status, "pending", "dry_run MUST NOT mutate stage status to running")
  assert_eq(#after_dry.audit_rounds, 0, "dry_run MUST NOT append to audit_rounds")

  -- rework MUST reject an unexecuted pending audit stage
  ap.start("Rework guard check", { root = dry_dir, workflow = "sdd", launch = false })
  ap.run_stage("spec", { root = dry_dir, no_launch = true })
  vim.fn.writefile({ "# Spec", "", "- Requirement A" }, dry_dir .. "/spec.md")
  assert_eq(ap.mark_ready({ root = dry_dir }), true, "spec ready")
  assert_true(ap.approve({ root = dry_dir, auto_run = true, no_launch = true }) ~= nil, "spec -> implement")
  vim.fn.writefile({ "# Spec", "", "- Requirement A implemented" }, dry_dir .. "/spec.md")
  assert_eq(ap.mark_ready({ root = dry_dir }), true, "implement ready")
  assert_true(ap.approve({ root = dry_dir, auto_run = false }) ~= nil, "implement -> pending audit")
  local rw_pend, rw_pend_err = ap.rework({ root = dry_dir })
  assert_eq(rw_pend, nil, "rework MUST reject pending audit stage that has not run")
  assert_true(type(rw_pend_err) == "string" and rw_pend_err:find("pending", 1, true) ~= nil, "rework error mentions pending")
  assert_eq(ap.capabilities(dry_dir).can_rework, false, "capabilities hides can_rework while audit stage is pending")

  -- approve({ force = true }) bypassing a needs_attention gate MUST record a gate_override even when evidence is present
  assert_eq(ap.run_stage("audit", { root = dry_dir, no_launch = true }), true, "audit running")
  local na_run = ap.current(dry_dir)
  na_run.stages.audit.status = "needs_attention"
  state.save(na_run)
  vim.fn.writefile({ "# Audit", "", "- Verified clean" }, na_run.audit_rounds[1].artifact)
  local forced_app = ap.approve({ root = dry_dir, force = true, note = "emergency skip" })
  assert_true(forced_app ~= nil and forced_app.status == "done", "forced approve completes workflow")
  assert_true(type(forced_app.gate_overrides) == "table" and #forced_app.gate_overrides == 1, "forced approve records gate_override even when evidence exists")
  assert_true(tostring(forced_app.gate_overrides[1].missing):find("bypassing gate", 1, true) ~= nil, "gate_override explains bypassed gate")
  assert_eq(forced_app.gate_overrides[1].note, "emergency skip", "gate_override preserves note")

  -- Windows case-insensitive path_key & state.normalize UNC/root preservation + docs.open_file split safety
  assert_eq(state.normalize("//server/share/"), "//server/share", "state.normalize preserves UNC prefix")
  assert_eq(state.normalize("C:\\"), "C:/", "state.normalize preserves Windows drive root")
  local open_target = dry_dir .. "/open_target.md"
  vim.fn.writefile({ "# Target" }, open_target)
  vim.cmd("enew!")
  local mod_buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_lines(mod_buf, 0, -1, false, { "unsaved" })
  vim.bo[mod_buf].modified = true
  local opened_doc_buf = docs.open_file(open_target)
  assert_true(opened_doc_buf ~= mod_buf, "docs.open_file splits instead of clobbering a modified buffer")
  assert_eq(docs.open_file(open_target), opened_doc_buf, "docs.open_file reuses already-open buffer via canonical path_key")
  pcall(vim.cmd, "only")
  pcall(vim.api.nvim_buf_delete, mod_buf, { force = true })
  pcall(vim.api.nvim_buf_delete, opened_doc_buf, { force = true })

  if vim.fn.has("win32") == 1 or vim.fn.has("win64") == 1 then
    local alt_case = dry_dir:gsub("^%a", function(c) return c == c:upper() and c:lower() or c:upper() end)
    local found_alt = ap.current(alt_case)
    assert_true(found_alt ~= nil and found_alt.id == forced_app.id, "Windows path_key unifies drive/case variants to the same run")
  end

  -- 10. Status panel restores window-local options (number, relativenumber, signcolumn, cursorline) on leave
  vim.cmd("enew!")
  vim.wo.number = true
  vim.wo.relativenumber = true
  vim.wo.signcolumn = "yes"
  vim.wo.cursorline = false
  local panel_buf = ap.status_panel(dry_dir)
  assert_eq(vim.bo[panel_buf].filetype, "agent-powers-status", "status panel opened")
  assert_eq(vim.wo.number, false, "status panel hides line numbers while focused")
  assert_eq(vim.wo.cursorline, true, "status panel enables cursorline while focused")
  vim.cmd("enew")
  vim.wait(100, function() return vim.wo.number == true end, 5)
  assert_eq(vim.wo.number, true, "leaving status panel restores number")
  assert_eq(vim.wo.relativenumber, true, "leaving status panel restores relativenumber")
  assert_eq(vim.wo.signcolumn, "yes", "leaving status panel restores signcolumn")
  assert_eq(vim.wo.cursorline, false, "leaving status panel restores user cursorline=false")

  -- 11. Workflow schema validation: fresh_context requires {round}, valid rework_stage, no unknown stage keys,
  --     bounded round probing on legacy runs, default blind audit prompt, and ui.lua layering isolation
  ap.setup({
    workflows = {
      no_round_audit = {
        stages = {
          { name = "audit", role = "auditor", artifact = "static-audit.md", fresh_context = true },
        },
      },
      bad_rework = {
        stages = {
          { name = "build", role = "main" },
          { name = "audit", role = "auditor", fresh_context = true, rework_stage = "nonexistent" },
        },
      },
      self_rework = {
        stages = {
          { name = "audit", role = "auditor", fresh_context = true, rework_stage = "audit" },
        },
      },
      typo_key = {
        stages = {
          { name = "audit", role = "auditor", fresh_contex = true },
        },
      },
      minimal_audit = {
        stages = {
          { name = "spec", role = "main" },
          { name = "check", role = "auditor", fresh_context = true, repeatable = true, rework_stage = "spec" },
        },
      },
    },
  })
  local wf_nr, err_nr = config.get_workflow("no_round_audit")
  assert_eq(wf_nr, nil, "fresh_context stage without {round} in artifact template rejected")
  assert_true(tostring(err_nr):find("{round}", 1, true) ~= nil, "error mentions missing {round}")

  local wf_br, err_br = config.get_workflow("bad_rework")
  assert_eq(wf_br, nil, "unknown rework_stage rejected")
  assert_true(tostring(err_br):find("rework_stage", 1, true) ~= nil, "error mentions invalid rework_stage")

  local wf_sr, err_sr = config.get_workflow("self_rework")
  assert_eq(wf_sr, nil, "self-referential rework_stage rejected")
  assert_true(tostring(err_sr):find("rework_stage", 1, true) ~= nil, "self rework_stage error descriptive")

  local wf_tk, err_tk = config.get_workflow("typo_key")
  assert_eq(wf_tk, nil, "unknown/misspelled stage key rejected")
  assert_true(tostring(err_tk):find("fresh_contex", 1, true) ~= nil, "error identifies misspelled key")

  -- Default prompt for custom fresh_context stage uses read-only blind audit prompt
  local ma_dir = vim.fn.tempname()
  vim.fn.mkdir(ma_dir, "p")
  local ma_run = ap.start("Minimal blind audit", { root = ma_dir, workflow = "minimal_audit", launch = false })
  local ma_prompt = docs.stage_prompt(ma_run, "check")
  assert_true(ma_prompt:find("STRICTLY READ-ONLY", 1, true) ~= nil, "custom fresh_context stage defaults to read-only blind audit prompt")
  assert_true(ma_prompt:find("zero prior conversation history", 1, true) ~= nil, "custom fresh_context stage enforces zero prior history")

  -- Legacy persisted run with {round}-less template never infinite-loops in plan_audit_round
  local legacy_run = ap.start("Legacy guard", { root = ma_dir, workflow = "audit", launch = false })
  legacy_run.stage_defs[1].artifact = "fixed-audit.md"
  state.save(legacy_run)
  vim.fn.writefile({ "# Existing static report" }, ma_dir .. "/fixed-audit.md")
  local ok_leg, err_leg, leg_plan = ap.run_stage("audit", { root = ma_dir, dry_run = true })
  assert_eq(ok_leg, true, "legacy {round}-less run terminates immediately without hanging: " .. tostring(err_leg))
  assert_true(type(leg_plan) == "table" and leg_plan.artifact:find("fixed-audit.md", 1, true) ~= nil, "legacy plan resolved safely")

  -- 12. state.save failure propagates cleanly without false success or memory/disk divergence
  ap.setup({})
  local persist_run = ap.start("Persist check", { root = ma_dir, workflow = "sdd", no_launch = true })
  assert_true(persist_run ~= nil, "initial run persisted")
  vim.fn.writefile({ "# Spec", "", "- Real requirement" }, ma_dir .. "/spec.md")
  assert_eq(ap.mark_ready({ root = ma_dir }), true, "spec marked ready before simulating disk error")

  local orig_write_atomic = state.write_file_atomic
  local persist_msgs = {}
  local orig_notify_p = vim.notify
  vim.notify = function(msg) persist_msgs[#persist_msgs + 1] = tostring(msg) end
  state.write_file_atomic = function()
    return false, "EACCES: read-only filesystem"
  end
  local app_res, app_err = ap.approve({ root = ma_dir })
  local stop_res, stop_err = ap.stop({ root = ma_dir })
  state.write_file_atomic = orig_write_atomic
  vim.notify = orig_notify_p

  assert_eq(app_res, nil, "approve returns nil when state.save fails")
  assert_true(tostring(app_err):find("read-only filesystem", 1, true) ~= nil, "approve propagates persistence error")
  assert_eq(stop_res, nil, "stop returns nil when state.save fails")
  assert_true(tostring(stop_err):find("read-only filesystem", 1, true) ~= nil, "stop propagates persistence error")
  local joined_pmsgs = table.concat(persist_msgs, "\n")
  assert_true(joined_pmsgs:find("approved ->", 1, true) == nil, "approve does not emit false success notice on save failure")
  assert_true(joined_pmsgs:find("human takeover active", 1, true) == nil, "stop does not emit false success notice on save failure")
  local disk_truth = state.get(ma_dir)
  assert_eq(disk_truth.stage, "spec", "in-memory cache reloaded from disk so stage remains spec")
  assert_eq(disk_truth.stages.spec.status, "awaiting_approval", "spec status matches persisted disk truth")
  assert_eq(disk_truth.status, "active", "run status matches persisted disk truth")

  -- Optimistic revision conflict: a stale in-memory run cannot silently overwrite newer disk state
  local conflict_dir = vim.fn.tempname()
  vim.fn.mkdir(conflict_dir, "p")
  local conflict_a = ap.start("Conflict base", { root = conflict_dir, workflow = "sdd", launch = false })
  assert_true(type(conflict_a.revision) == "number" and conflict_a.revision >= 1, "persisted run carries a monotonic revision")
  local conflict_b = vim.deepcopy(conflict_a)
  conflict_b.goal = "Updated by sibling instance"
  assert_eq(state.save(conflict_b), true, "sibling instance save succeeds")
  assert_eq(conflict_b.revision, conflict_a.revision + 1, "revision increments on successful save")
  conflict_a.goal = "Stale overwrite attempt"
  local ok_conflict, conflict_err = state.save(conflict_a)
  assert_eq(ok_conflict, false, "stale save is rejected when disk revision moved ahead")
  assert_true(tostring(conflict_err):find("changed on disk", 1, true) ~= nil, "conflict error explains disk state changed")
  state._reset_for_test()
  local conflict_truth = state.get(conflict_dir)
  assert_eq(conflict_truth.goal, "Updated by sibling instance", "newer sibling state is preserved after rejected stale save")
  conflict_truth.goal = "Reloaded and saved"
  assert_eq(state.save(conflict_truth), true, "save succeeds again after reloading the fresh run")
  state._reset_for_test()
  assert_eq(state.get(conflict_dir).goal, "Reloaded and saved", "fresh run saves cleanly")

  -- Cross-run conflict: a stale run from an earlier workflow cannot overwrite a brand-new run even if revision numbers coincide
  local stale_prev = ap.start("Earlier run", { root = conflict_dir, workflow = "sdd", launch = false })
  local fresh_next = ap.start("Brand-new sibling run", { root = conflict_dir, workflow = "sdd", launch = false })
  assert_eq(stale_prev.revision, fresh_next.revision, "both runs happen to share the same revision counter")
  assert_true(stale_prev.id ~= fresh_next.id, "replacement run has a distinct run id")
  stale_prev.goal = "Stale cross-run overwrite"
  local ok_xrun, xrun_err = state.save(stale_prev)
  assert_eq(ok_xrun, false, "stale run with different id is rejected even when revision matches")
  assert_true(tostring(xrun_err):find("changed on disk", 1, true) ~= nil, "cross-run conflict reports disk state changed")
  state._reset_for_test()
  assert_eq(state.get(conflict_dir).id, fresh_next.id, "newer replacement run preserved on disk")
  vim.fn.delete(conflict_dir, "rf")

  -- ui.lua stays strictly independent of product-layer modules and filetypes
  local ui_src = table.concat(vim.fn.readfile(ap_root .. "/lua/agent-powers/ui.lua"), "\n")
  assert_true(ui_src:find("avim%.ui%.board") == nil, "agent-powers/ui.lua does not probe avim.ui.board")
  assert_true(ui_src:find("avim%-dashboard") == nil and ui_src:find("avim%-review%-files") == nil, "agent-powers/ui.lua does not hardcode product filetypes")

  -- 13. start() stops live continuous agent from an approved stage when replacing a run,
  --     and reconcile_run rejects untagged reused bufnr
  local orphan_dir = vim.fn.tempname()
  vim.fn.mkdir(orphan_dir, "p")
  local orphan_buf = vim.api.nvim_create_buf(false, true)
  local orig_sp_o, orig_st_o, orig_stop_o = ab.spawn, ab.status, runtime.stop
  local stopped_bufs = {}
  ab.spawn = function() return orphan_buf, nil end
  ab.status = function(b)
    if b == orphan_buf then
      return { bufnr = b, profile = "claude", status = "running", running = true, cwd = orphan_dir }
    end
    return orig_st_o(b)
  end
  runtime.stop = function(b)
    stopped_bufs[#stopped_bufs + 1] = b
    return true
  end
  ap.start("Orphan guard", { root = orphan_dir, workflow = "sdd", launch = false })
  assert_eq(ap.run_stage("spec", { root = orphan_dir }), true, "spec spawned orphan_buf")
  vim.fn.writefile({ "# Spec", "", "- Requirement" }, orphan_dir .. "/spec.md")
  assert_true(ap.approve({ root = orphan_dir, auto_run = false }) ~= nil, "spec approved while keeping continuous buf alive")
  -- Starting a fresh run must stop the still-running continuous buffer carried on approved spec stage
  ap.start("Replacement run", { root = orphan_dir, workflow = "sdd", launch = false })
  assert_eq(#stopped_bufs, 1, "start() stopped live agent buffer from approved stage")
  assert_eq(stopped_bufs[1], orphan_buf, "stopped exact continuous buffer")

  -- Untracked/reused bufnr without matching run_id+stage tags must NOT pass restart reconciliation as live
  local rec_run = ap.start("Reconcile guard", { root = orphan_dir, workflow = "sdd", no_launch = true })
  vim.b[orphan_buf].agent_powers_run_id = nil
  vim.b[orphan_buf].agent_powers_stage = nil
  rec_run.stages.spec.bufnr = orphan_buf
  state.save(rec_run)
  state._reset_for_test()
  local rec_after = ap.current(orphan_dir)
  assert_eq(rec_after.stages.spec.status, "needs_attention", "reconcile_run rejects untagged reused bufnr")

  ab.spawn, ab.status, runtime.stop = orig_sp_o, orig_st_o, orig_stop_o
  pcall(vim.api.nvim_buf_delete, orphan_buf, { force = true })
  vim.fn.delete(orphan_dir, "rf")

  -- 14. Read-only audit working-tree mutation check on mark_ready/approve AND full buffer cleanup on done
  local done_repo = vim.fn.tempname()
  vim.fn.mkdir(done_repo, "p")
  local function gd(args)
    local cmd = { "git", "-C", done_repo }
    for _, a in ipairs(args) do cmd[#cmd + 1] = a end
    assert_eq(vim.system(cmd, { text = true }):wait().code, 0, "git " .. table.concat(args, " "))
  end
  gd({ "init" })
  gd({ "config", "user.email", "test@example.com" })
  gd({ "config", "user.name", "aVim Test" })
  vim.fn.writefile({ "return 1" }, done_repo .. "/app.lua")
  gd({ "add", "app.lua" })
  gd({ "commit", "-m", "init" })

  local main_buf_done = vim.api.nvim_create_buf(false, true)
  local aud_buf_done = vim.api.nvim_create_buf(false, true)
  local done_stopped = {}
  local spawn_n = 0
  local orig_sp_d, orig_sd_d, orig_st_d, orig_stop_d = ab.spawn, ab.send, ab.status, runtime.stop
  ab.spawn = function()
    spawn_n = spawn_n + 1
    return spawn_n == 1 and main_buf_done or aud_buf_done, nil
  end
  ab.send = function() return true end
  ab.status = function(b)
    if b == main_buf_done or b == aud_buf_done then
      return { bufnr = b, profile = b == main_buf_done and "claude" or "codex", status = "running", running = true, cwd = done_repo }
    end
    return orig_st_d(b)
  end
  runtime.stop = function(b)
    done_stopped[b] = true
    return true
  end

  ap.start("Audit gate & done cleanup", { root = done_repo, workflow = "sdd", launch = false })
  assert_eq(ap.run_stage("spec", { root = done_repo }), true, "spec spawned main_buf_done")
  vim.fn.writefile({ "# Spec", "", "- Update app.lua" }, done_repo .. "/spec.md")
  assert_true(ap.approve({ root = done_repo, auto_run = true }) ~= nil, "spec -> implement (reusing main_buf_done)")
  vim.fn.writefile({ "return 2" }, done_repo .. "/app.lua")
  assert_true(ap.approve({ root = done_repo, auto_run = true }) ~= nil, "implement -> audit (main_buf_done still alive)")
  local aud_r1_path = ap.current(done_repo).audit_rounds[1].artifact
  vim.fn.writefile({ "# Audit", "", "- Clean" }, aud_r1_path)
  -- Mutating tracked code during read-only audit MUST block mark_ready and approve even before exit
  vim.fn.writefile({ "return 999 -- mutated during audit" }, done_repo .. "/app.lua")
  local ok_mut_mr, mut_mr_err = ap.mark_ready({ root = done_repo })
  assert_eq(ok_mut_mr, false, "mark_ready blocks read-only audit when working tree mutated")
  assert_true(tostring(mut_mr_err):find("working tree changed", 1, true) ~= nil, "mark_ready explains tree mutation")
  local ok_mut_ap = ap.approve({ root = done_repo })
  assert_eq(ok_mut_ap, nil, "approve blocks read-only audit when working tree mutated")
  -- Restoring working tree back to audit snapshot allows clean approval, and transitioning to done stops BOTH buffers
  vim.fn.writefile({ "return 2" }, done_repo .. "/app.lua")
  assert_eq(ap.mark_ready({ root = done_repo }), true, "mark_ready passes once tree matches audit snapshot")
  local done_res = ap.approve({ root = done_repo })
  assert_true(done_res ~= nil and done_res.status == "done", "workflow completes cleanly")
  assert_eq(done_stopped[main_buf_done], true, "workflow done stops still-running continuous main agent buffer")
  assert_eq(done_stopped[aud_buf_done], true, "workflow done stops audit agent buffer")

  ab.spawn, ab.send, ab.status, runtime.stop = orig_sp_d, orig_sd_d, orig_st_d, orig_stop_d
  pcall(vim.api.nvim_buf_delete, main_buf_done, { force = true })
  pcall(vim.api.nvim_buf_delete, aud_buf_done, { force = true })
  vim.fn.delete(done_repo, "rf")

  -- 15. Physical blind-audit storage isolation (state default vs project opt-in), narrowed audit-log exclusions,
  --     explicit docs trust, pragmatic prompt guardrails, convergence summary parsing, and status board display
  local iso_dir = vim.fn.tempname()
  vim.fn.mkdir(iso_dir, "p")
  vim.fn.writefile({ "# Readme" }, iso_dir .. "/README.md")
  vim.fn.writefile({ "# Log" }, iso_dir .. "/audit-log.md")
  vim.fn.writefile({ "# Plan" }, iso_dir .. "/audit-plan.md")
  vim.fn.writefile({ "# Working plan" }, iso_dir .. "/plan.md")
  vim.fn.writefile({ "# Checklist" }, iso_dir .. "/audit-checklist.md")
  vim.fn.writefile({ "# Sec" }, iso_dir .. "/security-audit.md")
  vim.fn.writefile({ "# Round 1" }, iso_dir .. "/audit-round-1.md")

  -- Default audit_storage = "state" excludes generated round reports & audit logs without hiding real truth docs
  ap.setup({ audit_storage = "state" })
  local iso_docs = table.concat(docs.discover_docs(iso_dir), ",")
  assert_true(iso_docs:find("README.md", 1, true) ~= nil, "discover_docs keeps README.md")
  assert_true(iso_docs:find("audit-checklist.md", 1, true) ~= nil, "discover_docs keeps legitimate truth doc audit-checklist.md")
  assert_true(iso_docs:find("security-audit.md", 1, true) ~= nil, "discover_docs keeps legitimate truth doc security-audit.md")
  assert_true(iso_docs:find("audit-log.md", 1, true) == nil, "discover_docs excludes audit-log.md")
  assert_true(iso_docs:find("audit-plan.md", 1, true) == nil, "discover_docs excludes audit-plan.md")
  assert_true(iso_docs:find("audit-round-1.md", 1, true) == nil, "discover_docs excludes audit-round-1.md")
  assert_true(iso_docs:find("plan.md", 1, true) == nil, "discover_docs skips planning scratch plan.md")

  -- Explicit config.options.docs is trusted for user-selected docs while still excluding generated round reports
  ap.setup({ audit_storage = "state", docs = { "audit-checklist.md", "audit-plan.md", "plan.md", "audit-round-1.md" } })
  local exp_docs = table.concat(docs.discover_docs(iso_dir), ",")
  assert_true(exp_docs:find("audit-checklist.md", 1, true) ~= nil, "explicit docs keeps audit-checklist.md")
  assert_true(exp_docs:find("audit-plan.md", 1, true) ~= nil, "explicit docs honors explicit audit-plan.md")
  assert_true(exp_docs:find(",plan.md", 1, true) ~= nil, "explicit docs honors explicit plan.md")
  assert_true(exp_docs:find("audit-round-1.md", 1, true) == nil, "explicit docs still excludes generated audit-round-1.md")
  ap.setup({ audit_storage = "state" })
  vim.fn.delete(iso_dir .. "/audit-round-1.md")

  local iso_run = ap.start("State isolation check", { root = iso_dir, workflow = "audit", no_launch = true })
  local state_art = iso_run.audit_rounds[1].artifact
  assert_true(state_art:find(state.state_dir_path() .. "/audits/", 1, true) == 1, "default audit_storage='state' writes under state_dir()/audits/")
  assert_eq(vim.fn.filereadable(state_art), 1, "state-isolated audit report created")
  assert_eq(vim.fn.filereadable(iso_dir .. "/audit-round-1.md"), 0, "state-isolated audit leaves project root untouched")
  local untouched_ok, untouched_reason = require("agent-powers.evidence").verify_stage_evidence(iso_run, "audit", { current_snapshot = "nogit" })
  assert_eq(untouched_ok, false, "untouched audit template fails the evidence gate")
  assert_true(tostring(untouched_reason):find("Convergence Assessment", 1, true) ~= nil, "audit evidence failure points at the fields that count")

  -- Prompts embed pragmatic anti-nitpick guardrail, blind context hygiene, and whole-repo caller sweep guidance
  local aud_prompt = docs.stage_prompt(iso_run, "audit")
  assert_true(aud_prompt:find("pragmatic and material", 1, true) ~= nil, "blind audit prompt includes pragmatic anti-nitpick guardrail")
  assert_true(aud_prompt:find("cross-session memory", 1, true) ~= nil, "blind audit prompt enforces cross-session memory hygiene")
  local fix_prompt = docs.stage_prompt(iso_run, "fix")
  assert_true(fix_prompt:find("Sweep the entire repository for stale callers", 1, true) ~= nil, "fix prompt includes whole-repo caller sweep check")
  assert_true(fix_prompt:find("default/nil-argument fallback paths", 1, true) ~= nil, "fix prompt reminds to test default/nil-argument paths")

  -- Convergence summary parsing & status board elapsed + convergence display + nofile window-option restore
  vim.fn.writefile({
    "# Fresh-Context Full Project Audit — Round 1",
    "",
    "## 3. Simplicity, Consistency & Implementation Quality",
    "",
    "- Verified clean across all layers.",
    "",
    "## Convergence Assessment",
    "",
    "- High/Medium real defects: 0",
    "- Remaining items: none",
    "- Verified tests & remaining gaps: 18/18 pass",
    "- Convergence recommendation (engineering decision): [ ] Rework  [x] Converged (ready for human approval)",
  }, state_art)
  assert_eq(docs.read_convergence_summary(state_art), "H/M:0 · converged", "read_convergence_summary parses defects and verdict")
  vim.wo.number = true
  vim.wo.relativenumber = true
  vim.wo.signcolumn = "yes"
  local board_buf = ap.status_panel(iso_dir)
  local board_txt = table.concat(vim.api.nvim_buf_get_lines(board_buf, 0, -1, false), "\n")
  assert_true(board_txt:find("running · ", 1, true) ~= nil, "status board displays elapsed duration for running stage")
  assert_true(board_txt:find("[H/M:0 · converged]", 1, true) ~= nil, "status board displays parsed convergence summary tag")
  assert_eq(vim.wo.number, false, "status board hides line numbers while focused")

  -- Leaving Workflow Board to a generic buftype='nofile' buffer MUST still restore window options
  local generic_nofile = vim.api.nvim_create_buf(false, true)
  vim.bo[generic_nofile].buftype = "nofile"
  vim.bo[generic_nofile].filetype = "help"
  vim.api.nvim_set_current_buf(generic_nofile)
  vim.wait(100, function() return vim.wo.number == true end, 5)
  assert_eq(vim.wo.number, true, "leaving Workflow Board to generic nofile buffer restores number")
  assert_eq(vim.wo.relativenumber, true, "leaving Workflow Board to generic nofile buffer restores relativenumber")
  assert_eq(vim.wo.signcolumn, "yes", "leaving Workflow Board to generic nofile buffer restores signcolumn")
  pcall(vim.api.nvim_buf_delete, generic_nofile, { force = true })

  -- Opt-in audit_storage = "project" places audit reports inside project root
  ap.setup({ audit_storage = "project" })
  local proj_run = ap.start("Project storage check", { root = iso_dir, workflow = "audit", no_launch = true })
  local proj_art = proj_run.audit_rounds[1].artifact
  assert_eq(proj_art, state.normalize(iso_dir) .. "/audit-round-1.md", "audit_storage='project' writes report inside project root")
  assert_eq(vim.fn.filereadable(proj_art), 1, "project-stored audit report created")
  ap.setup({})
  vim.fn.delete(iso_dir, "rf")

  -- 16. Command-vs-docs drift guard: every live :AgentPowers* command (and its bang capability)
  --     must stay documented across README.md, README.zh-CN.md, and doc/agent-powers.txt
  local ap_readme_en = table.concat(vim.fn.readfile(ap_root .. "/README.md"), "\n")
  local ap_readme_zh = table.concat(vim.fn.readfile(ap_root .. "/README.zh-CN.md"), "\n")
  local ap_help_doc = table.concat(vim.fn.readfile(ap_root .. "/doc/agent-powers.txt"), "\n")
  local live_ap_cmds = vim.api.nvim_get_commands({})
  local ap_cmd_count = 0
  for cname, cdef in pairs(live_ap_cmds) do
    if cname:match("^AgentPowers") then
      ap_cmd_count = ap_cmd_count + 1
      for label, doc_txt in pairs({
        ["README.md"] = ap_readme_en,
        ["README.zh-CN.md"] = ap_readme_zh,
        ["doc/agent-powers.txt"] = ap_help_doc,
      }) do
        assert_true(doc_txt:find(":" .. cname, 1, true) ~= nil, label .. " documents command :" .. cname)
        if cdef.bang then
          local has_bang = doc_txt:find(":" .. cname .. "[!]", 1, true) ~= nil
            or doc_txt:find(":" .. cname .. "!", 1, true) ~= nil
          assert_true(has_bang, label .. " documents bang (!) support for :" .. cname)
        end
      end
    end
  end
  assert_true(ap_cmd_count >= 12, "verified all registered :AgentPowers* user commands (" .. ap_cmd_count .. ")")

  vim.fn.delete(ma_dir, "rf")
  runtime.available_profiles = orig_avail
  vim.fn.delete(dry_dir, "rf")
end)

vim.fn.delete(tmp_state, "rf")
vim.fn.delete(tmp_proj, "rf")

if not ok_test then
  error(test_err)
end

print("agent-powers.nvim contracts test PASSED")
