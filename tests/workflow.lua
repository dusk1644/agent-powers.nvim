-- Headless test suite for agent-powers.nvim (SDD, Fresh-Context Audit rounds, Rework convergence loop, strict gates, safe skill sync).
-- Run: nvim --headless -u NONE -l agent-powers.nvim/tests/workflow.lua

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
local ap_root = script:match("^(.*)/tests/workflow%.lua$")
assert_true(ap_root ~= nil, "resolve agent-powers.nvim root")
local parent = vim.fs.dirname(ap_root)
local ab_root = parent .. "/agent-buffer.nvim"

vim.opt.rtp:prepend(ab_root)
vim.opt.rtp:prepend(ap_root)

local tmp_state = vim.fn.tempname()
local tmp_proj = vim.fn.tempname()
local tmp_skills = vim.fn.tempname()
vim.fn.mkdir(tmp_proj, "p")
vim.g.agent_powers_state_dir = tmp_state

local ok_test, test_err = pcall(function()
  local ab = require("agent-buffer")
  ab.setup()

  local ap = require("agent-powers")
  local config = require("agent-powers.config")
  local runtime = require("agent-powers.runtime")
  local state = require("agent-powers.state")
  local skills = require("agent-powers.skills")

  ap.setup({
    roles = {
      main = "claude",
      auditor = nil,
    },
  })

  -- 1. Profile resolution: heterogeneous auditor + non-runnable explicit role rejected
  local orig_avail = runtime.available_profiles
  runtime.available_profiles = function()
    return { "claude", "codex" }, "claude"
  end
  local aud_prof, aud_note = runtime.resolve_profile("auditor", "claude")
  assert_eq(aud_prof, "codex", "auditor picks different profile from main for heterogeneous audit")
  assert_eq(aud_note, nil, "no fallback warning when heterogeneous profile exists")
  assert_eq(runtime.resolve_profile("main"), "claude", "main uses configured runnable role")

  -- Single-profile fallback warns clearly that fresh-context session still runs on same CLI
  runtime.available_profiles = function()
    return { "claude" }, "claude"
  end
  local fb_prof, fb_note = runtime.resolve_profile("auditor", "claude")
  assert_eq(fb_prof, "claude", "single-profile fallback picks available profile")
  assert_true(type(fb_note) == "string" and fb_note:find("single-profile", 1, true) ~= nil, "single-profile fallback emits warning")

  -- Non-runnable explicit role rejected
  runtime.available_profiles = function()
    return { "codex" }, "codex"
  end
  local bad_prof, bad_err = runtime.resolve_profile("main")
  assert_eq(bad_prof, nil, "non-runnable explicit role returns nil")
  assert_true(type(bad_err) == "string" and bad_err:find("not runnable", 1, true) ~= nil, "clear error for non-runnable role")

  runtime.available_profiles = function() return { "claude", "codex" }, "claude" end
  ap.setup({ roles = { main = "claude", auditor = nil } })

  -- 2. Default SDD workflow (`spec -> implement -> audit`) with strict Human-in-the-Loop gates
  local run = ap.start("Add token expiration checks", { root = tmp_proj, launch = false })
  assert_eq(run.workflow, "sdd", "default workflow is sdd")
  assert_eq(run.stage, "spec", "sdd starts at spec stage")
  assert_eq(run.stages.spec.status, "pending", "spec starts pending when launch=false")
  assert_eq(vim.fn.filereadable(tmp_proj .. "/spec.md"), 1, "sdd seeds spec.md")
  local spec_txt = table.concat(vim.fn.readfile(tmp_proj .. "/spec.md"), "\n")
  assert_true(spec_txt:find("Non-Goals & Boundaries", 1, true) ~= nil, "spec.md template includes Non-Goals & Boundaries")

  -- Cannot approve pending stage or skip ahead to audit
  local r_pend, e_pend = ap.approve({ root = tmp_proj })
  assert_eq(r_pend, nil, "approve MUST reject pending stage")
  assert_true(type(e_pend) == "string" and e_pend:find("gate blocked", 1, true) ~= nil, "clear gate blocked error")
  local skip_ok, skip_err = ap.run_stage("audit", { root = tmp_proj })
  assert_eq(skip_ok, false, "run_stage MUST reject skipping ahead from spec to audit")
  assert_true(type(skip_err) == "string" and skip_err:find("stage order violation", 1, true) ~= nil, "clear order violation message")

  -- Real spawn path check via stubbed ab.spawn
  local orig_spawn = ab.spawn
  local spawn_calls = {}
  ab.spawn = function(prof, opts)
    local b = vim.api.nvim_create_buf(false, true)
    spawn_calls[#spawn_calls + 1] = { profile = prof, opts = opts, bufnr = b }
    return b, nil
  end

  assert_eq(ap.run_stage("spec", { root = tmp_proj }), true, "spec stage launched via ab.spawn")
  assert_eq(#spawn_calls, 1, "ab.spawn invoked once")
  assert_eq(spawn_calls[1].opts.cwd, tmp_proj:gsub("\\", "/"), "spawn receives exact run.root as cwd")
  assert_eq(vim.b[spawn_calls[1].bufnr].agent_powers_run_id, run.id, "agent buffer tagged with run id")

  -- Duplicate run_stage while already running rejected
  assert_eq(ap.run_stage("spec", { root = tmp_proj }), false, "duplicate run_stage while running MUST be rejected")
  assert_eq(#spawn_calls, 1, "no second spawn occurred")

  -- Wiping running stage buffer flags needs_attention
  vim.api.nvim_buf_delete(spawn_calls[1].bufnr, { force = true })
  assert_eq(ap.current(tmp_proj).stages.spec.status, "needs_attention", "wiped agent buffer flags needs_attention")

  local function write_evidence(path, text)
    vim.fn.writefile({ "# Evidence", "", "- " .. text }, path)
  end

  -- Re-run spec -> clean exit WITHOUT evidence flags needs_attention (no split-brain awaiting_approval!) ->
  -- whitespace-only edit rejected -> real spec evidence -> clean exit opens approval gate -> approve -> implement
  assert_eq(ap.run_stage("spec", { root = tmp_proj }), true, "re-run spec after needs_attention")
  local spec_buf = spawn_calls[2].bufnr
  assert_eq(ap.approve({ root = tmp_proj }), nil, "approve MUST reject running stage")
  vim.api.nvim_exec_autocmds("User", {
    pattern = "AgentBufferExit",
    data = { bufnr = spec_buf, profile = "claude", exit_code = 0 },
  })
  assert_eq(ap.current(tmp_proj).stages.spec.status, "needs_attention", "clean exit without evidence flags needs_attention instead of fake awaiting_approval")
  assert_eq(ap.capabilities(tmp_proj).can_approve, false, "capabilities does not advertise can_approve when evidence is missing")
  -- Whitespace-only or blank-bullet edit to seeded spec.md MUST NOT spoof substantive evidence gate
  local orig_spec_lines = vim.fn.readfile(tmp_proj .. "/spec.md")
  orig_spec_lines[#orig_spec_lines + 1] = "   "
  orig_spec_lines[#orig_spec_lines + 1] = "- [ ]   "
  vim.fn.writefile(orig_spec_lines, tmp_proj .. "/spec.md")
  assert_eq(ap.mark_ready({ root = tmp_proj }), false, "whitespace/empty-bullet edit MUST NOT spoof spec evidence gate")
  assert_eq(ap.run_stage("spec", { root = tmp_proj }), true, "re-run spec to verify clean exit with real evidence")
  local spec_buf2 = spawn_calls[3].bufnr
  write_evidence(tmp_proj .. "/spec.md", "Token expiration MUST reject timestamps older than TTL")
  vim.api.nvim_exec_autocmds("User", {
    pattern = "AgentBufferExit",
    data = { bufnr = spec_buf2, profile = "claude", exit_code = 0 },
  })
  assert_eq(ap.current(tmp_proj).stages.spec.status, "awaiting_approval", "clean exit WITH real evidence opens approval gate")
  assert_eq(ap.summary(tmp_proj), "spec [gate]", "summary reflects spec gate")
  local r_impl = ap.approve({ root = tmp_proj, auto_run = true })
  assert_true(r_impl ~= nil and r_impl.stage == "implement", "spec approved -> implement")

  -- Crash exit -> needs_attention; pause blocks run/approve; explicit resume recovers
  vim.api.nvim_exec_autocmds("User", {
    pattern = "AgentBufferExit",
    data = { bufnr = spawn_calls[4].bufnr, profile = "claude", exit_code = 1 },
  })
  assert_eq(ap.current(tmp_proj).stages.implement.status, "needs_attention", "crash flags needs_attention")
  assert_eq(ap.approve({ root = tmp_proj }), nil, "approve MUST reject needs_attention stage")
  ap.stop({ root = tmp_proj })
  assert_eq(ap.run_stage("implement", { root = tmp_proj }), false, "paused workflow rejects run_stage")
  assert_eq(ap.approve({ root = tmp_proj }), nil, "paused workflow rejects approve")
  assert_true(ap.resume({ root = tmp_proj }) ~= nil, "explicit resume reactivates paused workflow")
  write_evidence(tmp_proj .. "/spec.md", "Implemented token expiry checks in auth.lua")
  assert_eq(ap.mark_ready({ root = tmp_proj }), true, "implement mark_ready")

  -- 3. Multi-round Fresh-Context Audit + Rework Convergence Loop!
  assert_true(ap.approve({ root = tmp_proj, auto_run = true }) ~= nil, "implement -> audit (Round #1)")
  assert_eq(spawn_calls[5].profile, "codex", "audit Round #1 spawns heterogeneous codex profile")
  assert_true(spawn_calls[5].opts.prompt:find("Round #1", 1, true) ~= nil, "audit Round #1 prompt includes round number")
  assert_true(spawn_calls[5].opts.prompt:find("STRICTLY READ-ONLY", 1, true) ~= nil, "audit prompt enforces read-only posture")
  assert_eq(vim.fn.filereadable(ap.artifact_path("audit", tmp_proj, nil, 1)), 1, "Round #1 creates audit-round-1.md in isolated audit storage")
  assert_eq(vim.fn.filereadable(tmp_proj .. "/audit-round-1.md"), 0, "default audit_storage='state' does not pollute project root")
  assert_eq(ap.summary(tmp_proj), "audit#1 [running]", "summary shows audit round #1")

  -- Launch a second Fresh-Context Audit round with a targeted focus angle (`security`)
  assert_eq(ap.audit_round({ root = tmp_proj, angle = "security" }), true, "audit_round launches Round #2 with fresh context")
  assert_eq(#spawn_calls, 6, "Round #2 spawned a brand-new isolated buffer")
  assert_true(spawn_calls[6].bufnr ~= spawn_calls[5].bufnr, "Round #2 buffer is distinct from Round #1")
  assert_true(spawn_calls[6].opts.prompt:find("Round #2", 1, true) ~= nil, "Round #2 prompt shows Round #2")
  assert_true(spawn_calls[6].opts.prompt:find("Security & safety", 1, true) ~= nil, "Round #2 prompt includes security focus")
  assert_eq(vim.fn.filereadable(ap.artifact_path("audit", tmp_proj, nil, 2)), 1, "Round #2 creates audit-round-2.md")
  assert_eq(#ap.current(tmp_proj).audit_rounds, 2, "run tracks both fresh-context audit rounds")

  -- Findings found -> Rework sends run back to `implement` with audit-round-2.md as feedback, preserving audit history!
  local rw_run = ap.rework({ root = tmp_proj, auto_run = true })
  assert_true(rw_run ~= nil and rw_run.stage == "implement", "rework returns workflow to implement stage")
  assert_eq(rw_run.rework_count, 1, "rework_count incremented to 1")
  assert_eq(#rw_run.audit_rounds, 2, "prior audit rounds preserved across rework")
  assert_true(spawn_calls[7].opts.prompt:find("audit-round-2.md", 1, true) ~= nil, "rework implement prompt references latest audit artifact")

  -- Finish rework -> return to audit (Round #3 fresh context) -> untouched audit blocked -> real findings -> approve -> done!
  write_evidence(tmp_proj .. "/spec.md", "Rework addressed audit-round-2 findings")
  assert_eq(ap.mark_ready({ root = tmp_proj }), true, "reworked implement mark_ready")
  assert_true(ap.approve({ root = tmp_proj, auto_run = true }) ~= nil, "reworked implement -> audit Round #3")
  assert_eq(ap.current(tmp_proj).stages.audit.round, 3, "audit advanced cleanly to Round #3")
  local aud3_path = ap.artifact_path("audit", tmp_proj, nil, 3)
  assert_eq(vim.fn.filereadable(aud3_path), 1, "Round #3 creates audit-round-3.md")
  local ok_empty_aud, err_empty_aud = ap.mark_ready({ root = tmp_proj })
  assert_eq(ok_empty_aud, false, "mark_ready blocks untouched audit-round-3.md template")
  assert_true(tostring(err_empty_aud):find("evidence required", 1, true) ~= nil, "clear audit evidence error")
  write_evidence(aud3_path, "Converged: no high/medium findings across all 3 layers; tests green.")
  assert_eq(ap.mark_ready({ root = tmp_proj }), true, "audit Round #3 mark_ready after writing real report")
  assert_true(ap.approve({ root = tmp_proj }) ~= nil, "converged audit approved -> done")
  assert_eq(ap.current(tmp_proj).status, "done", "workflow completed after convergence")

  -- Terminal done state MUST reject run_stage, audit_round, rework, resume, and approve
  assert_eq(ap.run_stage("spec", { root = tmp_proj }), false, "done workflow rejects run_stage")
  assert_eq(ap.audit_round({ root = tmp_proj }), false, "done workflow rejects audit_round")
  assert_eq(ap.rework({ root = tmp_proj }), nil, "done workflow rejects rework")
  assert_eq(ap.resume({ root = tmp_proj }), nil, "done workflow rejects resume")
  assert_eq(ap.approve({ root = tmp_proj }), nil, "done workflow rejects approve")

  ab.spawn = orig_spawn
  runtime.available_profiles = orig_avail

  -- 4. Visual status panel displays audit round history & reuses buffer
  local ui_buf1 = ap.status_panel(tmp_proj)
  local ui_buf2 = ap.status_panel(tmp_proj)
  assert_eq(ui_buf1, ui_buf2, "status_panel reuses existing buffer")
  local ui_txt = table.concat(vim.api.nvim_buf_get_lines(ui_buf1, 0, -1, false), "\n")
  assert_true(ui_txt:find("Fresh-Context Audit History (3 rounds)", 1, true) ~= nil, "status board displays audit round convergence history")

  -- 5. Safe skill sync: ships 4 focused skills and never silently overwrites user-modified SKILL.md
  local sync1 = skills.sync({ target_dirs = { tmp_skills } })
  assert_eq(sync1.copied, 4, "initial sync copies 4 focused skills (spec, implement, audit, wiki)")

  local custom_skill = tmp_skills .. "/agent-powers-spec/SKILL.md"
  vim.fn.writefile({ "# My custom user skill" }, custom_skill)

  local sync2 = skills.sync({ target_dirs = { tmp_skills } })
  assert_eq(#sync2.conflicts, 1, "modified skill reported as conflict instead of overwritten")
  assert_eq(vim.fn.readfile(custom_skill)[1], "# My custom user skill", "user modification preserved")

  local sync3 = skills.sync({ target_dirs = { tmp_skills }, force = true })
  assert_eq(sync3.copied, 1, "force sync updates conflicting skill")
  assert_eq(#sync3.backed_up, 1, "force sync creates backup before overwriting")

  -- 6. Built-in `audit` & `wiki` presets and declarative custom linear workflows
  local wf_list = ap.workflows()
  assert_true(#wf_list >= 3, "exposes built-in sdd, audit, and wiki presets")
  local bad_run, bad_err = ap.start("nope", { root = tmp_proj, workflow = "nonexistent_flow", launch = false })
  assert_eq(bad_run, nil, "unknown workflow name rejected")
  assert_true(type(bad_err) == "string" and bad_err:find("unknown workflow", 1, true) ~= nil, "clear error for unknown workflow")

  local aud_run = ap.start("Audit existing auth module", { root = tmp_proj, workflow = "audit", no_launch = true })
  assert_eq(aud_run.workflow, "audit", "standalone audit preset recorded on run")
  assert_eq(aud_run.stage, "audit", "audit preset starts at audit stage")
  assert_true(ap.summary(tmp_proj):match("^audit:audit#%d+ %[running%]$") ~= nil, "summary prefixes non-default workflow & round")
  local aud_round1_path = ap.current(tmp_proj).audit_rounds[1].artifact
  assert_eq(ap.run_stage("reaudit", { root = tmp_proj, no_launch = true }), false, "audit preset enforces strict linear order")
  write_evidence(aud_round1_path, "Round 1 found missing rate limit on auth endpoint")
  assert_eq(ap.mark_ready({ root = tmp_proj }), true, "audit mark_ready")
  assert_true(ap.approve({ root = tmp_proj, auto_run = true, no_launch = true }) ~= nil, "audit -> fix")
  write_evidence(ap.artifact_path("fix", tmp_proj), "Added token bucket rate limit and unit tests")
  assert_eq(ap.mark_ready({ root = tmp_proj }), true, "fix mark_ready")
  assert_true(ap.approve({ root = tmp_proj, auto_run = true, no_launch = true }) ~= nil, "fix -> reaudit")
  local aud_round2_path = ap.current(tmp_proj).audit_rounds[2].artifact
  assert_true(aud_round1_path ~= aud_round2_path, "reaudit writes a distinct report file instead of overwriting round 1")
  write_evidence(aud_round2_path, "Verified rate limit fix; no new issues.")
  assert_eq(ap.mark_ready({ root = tmp_proj }), true, "reaudit mark_ready")
  assert_true(ap.approve({ root = tmp_proj }) ~= nil, "reaudit -> done")
  assert_eq(ap.current(tmp_proj).status, "done", "standalone audit workflow completed")

  -- New run in the same project skips existing audit-round-*.md files so prior run reports are never overwritten
  local second_aud = ap.start("Second run", { root = tmp_proj, workflow = "audit", no_launch = true })
  local second_path = second_aud.audit_rounds[1].artifact
  assert_true(second_path ~= aud_round1_path and second_path ~= aud_round2_path, "new run skips existing audit reports on disk")

  -- Simulated Neovim restart reconciles orphaned 'running' stage from disk to 'needs_attention'
  state._reset_for_test()
  local reloaded = ap.current(tmp_proj)
  assert_eq(reloaded.stages.audit.status, "needs_attention", "orphaned running stage reconciled to needs_attention after restart")
  assert_eq(ap.run_stage("audit", { root = tmp_proj, no_launch = true }), true, "reconciled stage can be re-run without force")
  -- Forced override (:AgentPowersMarkReady!) allows bypassing missing evidence AND records persistent audit trail
  assert_eq(ap.mark_ready({ root = tmp_proj, force = true, note = "manual waiver" }), true, "forced mark_ready succeeds")
  local forced_run = ap.current(tmp_proj)
  assert_true(type(forced_run.stages.audit.forced_evidence) == "table", "forced_evidence recorded on stage")
  assert_eq(forced_run.stages.audit.forced_evidence.note, "manual waiver", "forced override records note")
  assert_true(type(forced_run.gate_overrides) == "table" and #forced_run.gate_overrides == 1, "run.gate_overrides tracks forced override")
  local ov_buf = ap.status_panel(tmp_proj)
  local ov_txt = table.concat(vim.api.nvim_buf_get_lines(ov_buf, 0, -1, false), "\n")
  assert_true(ov_txt:find("Gate Overrides (1 forced)", 1, true) ~= nil, "status board displays forced gate override section")
  assert_true(ov_txt:find("[!FORCED]", 1, true) ~= nil and ov_txt:find("manual waiver", 1, true) ~= nil, "status board shows override actor/note")
  assert_true(ap.approve({ root = tmp_proj }) ~= nil, "approve after restart recovery with recorded forced override")

  -- Every stage prompt across BOTH built-in presets replaces every placeholder,
  -- discovers multi-dimensional truth docs while excluding prior audit reports, and keeps blind audits unanchored
  vim.fn.writefile({ "# Product" }, tmp_proj .. "/product.md")
  vim.fn.writefile({ "# Agents" }, tmp_proj .. "/AGENTS.md")
  vim.fn.writefile({ "# Checklist" }, tmp_proj .. "/checklist.md")
  vim.fn.mkdir(tmp_proj .. "/.avim/audits", "p")
  vim.fn.writefile({ "# Arch" }, tmp_proj .. "/.avim/architecture.md")
  vim.fn.writefile({ "# Old audit" }, tmp_proj .. "/audit-round-1.md")
  vim.fn.writefile({ "# Old nested audit" }, tmp_proj .. "/.avim/audits/round-001.md")
  local disc = ap.discover_docs(tmp_proj)
  local disc_joined = table.concat(disc, ",")
  assert_true(disc_joined:find("product.md", 1, true) ~= nil, "discover_docs finds product.md")
  assert_true(disc_joined:find("AGENTS.md", 1, true) ~= nil, "discover_docs finds AGENTS.md")
  assert_true(disc_joined:find("checklist.md", 1, true) ~= nil, "discover_docs finds checklist.md")
  assert_true(disc_joined:find(".avim/architecture.md", 1, true) ~= nil, "discover_docs finds .avim/architecture.md")
  assert_true(disc_joined:find("audit-round-1.md", 1, true) == nil, "discover_docs excludes root audit-round reports")
  assert_true(disc_joined:find("round-001.md", 1, true) == nil, "discover_docs excludes .avim/audits reports")

  vim.fn.mkdir(tmp_proj .. "/reviews", "p")
  vim.fn.writefile({ "# Custom old audit" }, tmp_proj .. "/reviews/check-2.md")
  ap.setup({ artifacts = { audit = "reviews/check-{round}.md" } })
  local disc_custom = table.concat(ap.discover_docs(tmp_proj), ",")
  assert_true(disc_custom:find("check-2.md", 1, true) == nil, "discover_docs excludes custom artifacts.audit template files")
  ap.setup({ artifacts = { audit = "audit-round-{round}.md" } })

  ap.setup({ audit_brief = "CUSTOM_NORTH_STAR_BRIEF" })
  for _, preset_name in ipairs({ "sdd", "audit", "wiki" }) do
    local p_run = ap.start("Check placeholders", { root = tmp_proj, workflow = preset_name, launch = false })
    for _, st_name in ipairs(config.stage_names(p_run)) do
      local rendered = ap.stage_prompt(p_run, st_name)
      assert_true(
        rendered:find("{", 1, true) == nil,
        ("preset '%s' stage '%s' has unreplaced placeholder: %s"):format(preset_name, st_name, rendered)
      )
      if st_name == "audit" or st_name == "reaudit" then
        assert_true(rendered:find("CUSTOM_NORTH_STAR_BRIEF", 1, true) ~= nil, st_name .. " injects custom audit_brief")
        assert_true(rendered:find("AGENTS.md", 1, true) ~= nil, st_name .. " injects discovered truth docs")
        assert_true(rendered:find("prior findings in", 1, true) == nil, st_name .. " does not anchor auditor on prior audit report")
      elseif st_name == "lint" then
        assert_true(rendered:find("STRICTLY READ-ONLY", 1, true) ~= nil, "wiki lint enforces read-only posture")
        assert_true(rendered:find("raw/", 1, true) ~= nil, "wiki lint checks raw/ immutability")
      end
    end
  end
  ap.setup({ audit_brief = config.defaults.audit_brief })

  -- Invalid workflow name in start() MUST NOT stop/kill the currently running Agent
  local live_run = ap.start("Live task", { root = tmp_proj, workflow = "sdd", no_launch = true })
  local fake_buf = vim.api.nvim_create_buf(false, true)
  live_run.stages.spec.bufnr = fake_buf
  state.save(live_run)
  local orig_stop = runtime.stop
  local stop_calls = 0
  runtime.stop = function()
    stop_calls = stop_calls + 1
    return true
  end
  local invalid_start = ap.start("Oops", { root = tmp_proj, workflow = "invalid_wf_xyz" })
  runtime.stop = orig_stop
  assert_eq(invalid_start, nil, "invalid workflow rejected")
  assert_eq(stop_calls, 0, "invalid workflow in start() MUST NOT stop running Agent of previous run")
  assert_eq(ap.current(tmp_proj).id, live_run.id, "previous run remains active and intact after invalid start()")

  -- Custom linear workflow + gate=false still rejects pending stage
  ap.setup({
    workflows = {
      fast = {
        description = "Fast lane with ungated first step",
        stages = {
          { name = "draft", role = "main", artifact = "fast.md", gate = false },
          { name = "audit", role = "auditor", artifact_key = "audit", avoid_role = "main", fresh_context = true, repeatable = true },
        },
      },
    },
  })
  local fast_run = ap.start("Quick task", { root = tmp_proj, workflow = "fast", launch = false })
  assert_eq(ap.approve({ root = tmp_proj }), nil, "gate=false MUST NOT approve an unexecuted pending stage")
  assert_eq(ap.approve({ root = tmp_proj, force = true }), nil, "force=true MUST NOT approve an unexecuted pending stage")
  assert_eq(ap.run_stage("draft", { root = tmp_proj, no_launch = true }), true, "run ungated stage")
  write_evidence(tmp_proj .. "/fast.md", "Fast draft notes")
  assert_true(ap.approve({ root = tmp_proj }) ~= nil, "gate=false permits approval once stage has started running with evidence")
  assert_eq(ap.current(tmp_proj).stage, "audit", "advanced to audit stage")

  -- capabilities() exposes declarative UI flags without leaking internal stage definitions
  local caps_audit = ap.capabilities(tmp_proj)
  assert_eq(caps_audit.active, true, "capabilities reports active workflow")
  assert_eq(caps_audit.can_audit_round, true, "capabilities exposes fresh-context audit round support")
  assert_eq(caps_audit.can_rework, false, "fast workflow audit stage has no rework_stage")
  assert_eq(caps_audit.can_approve, false, "pending audit stage cannot be approved yet")
  ap.start("Capabilities check", { root = tmp_proj, workflow = "sdd", launch = false })
  local caps_spec = ap.capabilities(tmp_proj)
  assert_eq(caps_spec.can_audit_round, false, "spec stage does not advertise fresh audit round")
  assert_eq(caps_spec.can_rework, false, "spec stage does not advertise rework")
  ap.stop({ root = tmp_proj })
  assert_eq(ap.capabilities(tmp_proj).can_resume, true, "paused workflow advertises can_resume")
  ap.resume({ root = tmp_proj })
  ap.run_stage("spec", { root = tmp_proj, no_launch = true })
  write_evidence(tmp_proj .. "/spec.md", "Capabilities spec update")
  ap.mark_ready({ root = tmp_proj })
  ap.approve({ root = tmp_proj, auto_run = true, no_launch = true })
  write_evidence(tmp_proj .. "/spec.md", "Capabilities impl update")
  ap.mark_ready({ root = tmp_proj })
  ap.approve({ root = tmp_proj, auto_run = true, no_launch = true })
  local caps_sdd_audit = ap.capabilities(tmp_proj)
  assert_eq(caps_sdd_audit.can_audit_round, true, "sdd audit stage advertises can_audit_round")
  assert_eq(caps_sdd_audit.can_rework, true, "sdd audit stage advertises can_rework")
  assert_eq(caps_sdd_audit.rework_stage, "implement", "sdd audit stage advertises rework_stage=implement")
  assert_eq(caps_sdd_audit.can_approve, true, "running audit stage advertises can_approve (evidence verified on approve)")
  write_evidence(ap.current(tmp_proj).audit_rounds[1].artifact, "Capabilities audit findings")
  assert_eq(ap.mark_ready({ root = tmp_proj }), true, "mark sdd audit ready")
  assert_eq(ap.capabilities(tmp_proj).can_approve, true, "awaiting_approval audit stage advertises can_approve=true")

  -- 7. Healthcheck runs cleanly
  local h_ok, h_err = pcall(require("agent-powers.health").check)
  assert_true(h_ok, "health check succeeded: " .. tostring(h_err))

  -- 8. Snapshot digest excludes audit-round-*.md so identical code produces identical snapshots across rounds,
  --    standalone `audit` preset Round #1 picks heterogeneous CLI, and corrupted runs.json is backed up before reset
  local snap_repo = vim.fn.tempname()
  vim.fn.mkdir(snap_repo, "p")
  local function gs(args)
    local cmd = { "git", "-C", snap_repo }
    for _, a in ipairs(args) do cmd[#cmd + 1] = a end
    local res = vim.system(cmd, { text = true }):wait()
    assert_eq(res.code, 0, "git " .. table.concat(args, " "))
  end
  gs({ "init" })
  gs({ "config", "user.email", "test@example.com" })
  gs({ "config", "user.name", "aVim Test" })
  vim.fn.writefile({ "x = 1" }, snap_repo .. "/app.lua")
  gs({ "add", "app.lua" })
  gs({ "commit", "-m", "init" })
  vim.fn.writefile({ "x = 2" }, snap_repo .. "/app.lua")
  local ignore_audit = function(rel) return rel:lower():match("^audit%-round%-%d+%.md$") ~= nil end
  local snap_before = runtime.capture_snapshot(snap_repo, ignore_audit)
  vim.fn.writefile({ "# Round 1 findings" }, snap_repo .. "/audit-round-1.md")
  local snap_after = runtime.capture_snapshot(snap_repo, ignore_audit)
  assert_eq(snap_after, snap_before, "audit-round-1.md does not pollute snapshot digest between audit rounds")
  vim.fn.writefile({ "x = 999" }, snap_repo .. "/app.lua")
  local snap_changed = runtime.capture_snapshot(snap_repo, ignore_audit)
  assert_true(snap_changed ~= snap_before, "modifying tracked file content changes snapshot digest even when filename list is unchanged")
  vim.fn.delete(snap_repo, "rf")

  -- Standalone `audit` Round #1 avoids main's default profile when 2+ CLIs are runnable
  -- (stub available_profiles across Sections 8-13 so CI runners with zero installed CLIs stay 100% deterministic);
  -- launching Round #2 while Round #1 is still running marks Round #1 'superseded'
  local orig_avail_h = runtime.available_profiles
  runtime.available_profiles = function()
    return { "claude", "codex" }, "claude"
  end
  local main_prof = runtime.resolve_profile("main")
  local hetero_run = ap.start("Hetero check", { root = tmp_proj, workflow = "audit", no_launch = true })
  assert_true(
    hetero_run.stages.audit.profile ~= nil and hetero_run.stages.audit.profile ~= main_prof,
    "standalone audit Round #1 resolves heterogeneous auditor avoiding main (" .. tostring(main_prof) .. "), got " .. tostring(hetero_run.stages.audit.profile)
  )
  assert_eq(ap.audit_round({ root = tmp_proj, no_launch = true }), true, "launch Round #2 superseding running Round #1")
  local after_r2 = ap.current(tmp_proj)
  assert_eq(after_r2.audit_rounds[1].status, "superseded", "superseded audit round marked 'superseded' instead of stuck 'running'")
  assert_eq(after_r2.audit_rounds[2].status, "running", "newest audit round marked 'running'")

  -- Read-only audit observability: modifying tracked code during an audit flags modified_tree=true on exit
  local ro_repo = vim.fn.tempname()
  vim.fn.mkdir(ro_repo, "p")
  local function gr(args)
    local cmd = { "git", "-C", ro_repo }
    for _, a in ipairs(args) do cmd[#cmd + 1] = a end
    local res = vim.system(cmd, { text = true }):wait()
    assert_eq(res.code, 0, "git " .. table.concat(args, " "))
  end
  gr({ "init" })
  gr({ "config", "user.email", "test@example.com" })
  gr({ "config", "user.name", "aVim Test" })
  vim.fn.writefile({ "v = 1" }, ro_repo .. "/mod.lua")
  gr({ "add", "mod.lua" })
  gr({ "commit", "-m", "init" })
  local orig_spawn_ro = ab.spawn
  local orig_status_ro = ab.status
  local ro_mock_status = {}
  ab.spawn = function(prof, sopts)
    local b = vim.api.nvim_create_buf(false, true)
    ro_mock_status[b] = { bufnr = b, profile = prof, status = "running", running = true, cwd = sopts and sopts.cwd }
    return b, nil
  end
  ab.status = function(b)
    return ro_mock_status[b] or orig_status_ro(b)
  end
  local ro_run = ap.start("Read-only check", { root = ro_repo, workflow = "audit", launch = false })
  assert_eq(ap.run_stage("audit", { root = ro_repo }), true, "launch live audit stage in temp git repo")
  local ro_cur = ap.current(ro_repo)
  local ro_buf = ro_cur.stages.audit.bufnr
  vim.fn.writefile({ "v = 999 -- mutated during audit" }, ro_repo .. "/mod.lua")
  vim.api.nvim_exec_autocmds("User", { pattern = "AgentBufferExit", data = { bufnr = ro_buf, exit_code = 0 } })
  assert_true(
    vim.wait(4000, function()
      local cur = ap.current(ro_repo)
      return cur and cur.stages and cur.stages.audit and cur.stages.audit.status ~= "running"
    end, 15),
    "async audit exit snapshot & state transition completed"
  )
  ab.spawn = orig_spawn_ro
  ab.status = orig_status_ro
  pcall(vim.api.nvim_buf_delete, ro_buf, { force = true })
  local ro_after = ap.current(ro_repo)
  assert_eq(ro_after.audit_rounds[1].modified_tree, true, "audit exit detects working-tree mutation during read-only audit")
  assert_eq(ro_after.stages.audit.status, "needs_attention", "working-tree mutation during read-only audit demotes stage to needs_attention (blocks approval)")
  assert_true(tostring(ro_after.stages.audit.note):find("WARNING", 1, true) ~= nil, "stage note warns about tree mutation")
  vim.fn.delete(ro_repo, "rf")

  -- 9. Continuous main Agent reuse: spec -> implement -> rework reuses the SAME live main buffer via ab.send,
  --    while every fresh-context audit round ALWAYS spawns a brand-new isolated buffer!
  local cont_proj = vim.fn.tempname()
  vim.fn.mkdir(cont_proj, "p")
  local orig_spawn_c = ab.spawn
  local orig_send_c = ab.send
  local orig_status_c = ab.status
  local c_mock_status = {}
  local c_spawns = {}
  local c_sends = {}
  ab.spawn = function(prof, sopts)
    local b = vim.api.nvim_create_buf(false, true)
    c_mock_status[b] = { bufnr = b, profile = prof, status = "running", running = true, cwd = sopts and sopts.cwd }
    c_spawns[#c_spawns + 1] = { profile = prof, bufnr = b, prompt = sopts and sopts.prompt or "" }
    return b, nil
  end
  ab.status = function(b)
    return c_mock_status[b] or orig_status_c(b)
  end
  ab.send = function(text, sopts)
    c_sends[#c_sends + 1] = { bufnr = sopts and sopts.bufnr, text = text, submit = sopts and sopts.submit }
    return true
  end

  local cont_run = ap.start("Continuous main test", { root = cont_proj, workflow = "sdd", launch = false })
  assert_eq(ap.run_stage("spec", { root = cont_proj }), true, "spec spawns live main buffer")
  assert_eq(#c_spawns, 1, "1 spawn for spec")
  local main_live_buf = c_spawns[1].bufnr
  -- Direct one-step approve on running interactive CLI stage: blocked before evidence, succeeds & keeps live buffer alive after evidence!
  assert_eq(ap.approve({ root = cont_proj, auto_run = true }), nil, "direct approve on running stage still blocks without real evidence")
  write_evidence(cont_proj .. "/spec.md", "Continuous spec requirements")
  assert_true(ap.approve({ root = cont_proj, auto_run = true }) ~= nil, "spec -> implement directly approves running stage and reuses live main buffer")
  assert_eq(#c_spawns, 1, "implement did NOT spawn a second main buffer")
  assert_eq(#c_sends, 1, "implement delivered prompt via ab.send to live main buffer")
  assert_eq(c_sends[1].bufnr, main_live_buf, "implement reused exact spec main bufnr")
  assert_eq(ap.current(cont_proj).stages.implement.bufnr, main_live_buf, "implement stage tracks reused main bufnr")

  write_evidence(cont_proj .. "/spec.md", "Continuous impl done")
  assert_eq(ap.mark_ready({ root = cont_proj }), true, "implement mark_ready while main stays alive")
  assert_true(ap.approve({ root = cont_proj, auto_run = true }) ~= nil, "implement -> audit MUST spawn brand-new buffer")

  -- Stage-specific evidence check: implement stage in a git repo passes via real code change WITHOUT editing spec.md
  local impl_repo = vim.fn.tempname()
  vim.fn.mkdir(impl_repo, "p")
  local function gi(args)
    local cmd = { "git", "-C", impl_repo }
    for _, a in ipairs(args) do cmd[#cmd + 1] = a end
    assert_eq(vim.system(cmd, { text = true }):wait().code, 0, "git " .. table.concat(args, " "))
  end
  gi({ "init" })
  gi({ "config", "user.email", "test@example.com" })
  gi({ "config", "user.name", "aVim Test" })
  vim.fn.writefile({ "return 1" }, impl_repo .. "/code.lua")
  gi({ "add", "code.lua" })
  gi({ "commit", "-m", "init" })
  ap.start("Code-only evidence", { root = impl_repo, workflow = "sdd", no_launch = true })
  write_evidence(impl_repo .. "/spec.md", "Update code.lua to return 2")
  assert_eq(ap.mark_ready({ root = impl_repo }), true, "spec ready")
  assert_true(ap.approve({ root = impl_repo, auto_run = true, no_launch = true }) ~= nil, "enter implement")
  assert_eq(ap.mark_ready({ root = impl_repo }), false, "implement blocked before any code or doc change")
  vim.fn.writefile({ "return 2" }, impl_repo .. "/code.lua")
  assert_eq(ap.mark_ready({ root = impl_repo }), true, "implement passes via real git code diff without touching spec.md")
  vim.fn.delete(impl_repo, "rf")
  assert_eq(#c_spawns, 2, "fresh-context audit spawned a brand-new buffer (never reuses main)")
  assert_true(c_spawns[2].bufnr ~= main_live_buf, "audit buffer is physically distinct from main buffer")
  local audit_art = ap.current(cont_proj).audit_rounds[1].artifact

  -- Rework sends audit-round-1.md straight into the SAME still-alive main buffer (zero copy-paste, continuous context!)
  assert_true(ap.rework({ root = cont_proj, auto_run = true }) ~= nil, "rework delivers findings to live main buffer")
  assert_eq(#c_spawns, 2, "rework did NOT respawn main buffer")
  assert_eq(#c_sends, 2, "rework delivered prompt via ab.send")
  assert_eq(c_sends[2].bufnr, main_live_buf, "rework targeted exact same live main bufnr")
  assert_true(c_sends[2].text:find(vim.fs.basename(audit_art), 1, true) ~= nil, "rework prompt references latest audit report")

  -- Explicit retry (:AgentPowersRun!) forces a fresh spawn even when buffer is still alive
  assert_eq(ap.run_stage("implement", { root = cont_proj, retry = true }), true, "explicit retry forces new spawn")
  assert_eq(#c_spawns, 3, "retry spawned a fresh buffer as requested")

  ab.spawn = orig_spawn_c
  ab.send = orig_send_c
  ab.status = orig_status_c
  vim.fn.delete(cont_proj, "rf")

  -- Corrupted runs.json is backed up to runs.json.corrupt-* instead of silently discarded
  state._reset_for_test()
  vim.fn.writefile({ "{broken_json" }, tmp_state .. "/runs.json")
  local _ = state.get(tmp_proj)
  local corrupt_baks = vim.fn.glob(tmp_state .. "/runs.json.corrupt-*", false, true)
  assert_true(#corrupt_baks >= 1, "corrupted runs.json preserved as timestamped backup")

  -- 10. Adversarial regressions:
  -- (a) Standalone `audit` preset `fix` stage passes via REAL code diff without mutating audit-round-1.md
  local fix_repo = vim.fn.tempname()
  vim.fn.mkdir(fix_repo, "p")
  local function gf(args)
    local cmd = { "git", "-C", fix_repo }
    for _, a in ipairs(args) do cmd[#cmd + 1] = a end
    assert_eq(vim.system(cmd, { text = true }):wait().code, 0, "git " .. table.concat(args, " "))
  end
  gf({ "init" })
  gf({ "config", "user.email", "test@example.com" })
  gf({ "config", "user.name", "aVim Test" })
  vim.fn.writefile({ "return 1" }, fix_repo .. "/app.lua")
  gf({ "add", "app.lua" })
  gf({ "commit", "-m", "init" })

  ap.start("Fix code only", { root = fix_repo, workflow = "audit", no_launch = true })
  write_evidence(ap.current(fix_repo).audit_rounds[1].artifact, "High finding: app.lua returns 1 instead of 2")
  assert_eq(ap.mark_ready({ root = fix_repo }), true, "audit round 1 ready")
  assert_true(ap.approve({ root = fix_repo, auto_run = true, no_launch = true }) ~= nil, "audit -> fix")
  assert_eq(ap.mark_ready({ root = fix_repo }), false, "fix stage blocked before any code or doc change")
  vim.fn.writefile({ "return 2" }, fix_repo .. "/app.lua")
  assert_eq(ap.mark_ready({ root = fix_repo }), true, "audit preset fix stage accepts real code diff without modifying audit-round-1.md")
  assert_true(ap.approve({ root = fix_repo, auto_run = true, no_launch = true }) ~= nil, "fix -> reaudit")

  -- (b) Untracked file content changes (including CJK/non-ASCII filenames) also update git snapshot digest
  vim.fn.writefile({ "v1" }, fix_repo .. "/brand_new.lua")
  local snap_u1 = runtime.capture_snapshot(fix_repo)
  vim.fn.writefile({ "v2_edited" }, fix_repo .. "/brand_new.lua")
  local snap_u2 = runtime.capture_snapshot(fix_repo)
  assert_true(snap_u1 ~= snap_u2, "editing untracked file content changes snapshot digest")
  vim.fn.writefile({ "v1" }, fix_repo .. "/中文.lua")
  local snap_cjk1 = runtime.capture_snapshot(fix_repo)
  vim.fn.writefile({ "v2_modified" }, fix_repo .. "/中文.lua")
  local snap_cjk2 = runtime.capture_snapshot(fix_repo)
  assert_true(snap_cjk1 ~= snap_cjk2, "editing CJK untracked file content changes snapshot digest")
  vim.fn.delete(fix_repo, "rf")

  -- (c) Non-git dir & unborn git repo produce deterministic snapshots (no wall-clock drift)
  local nongit_dir = vim.fn.tempname()
  local unborn_dir = vim.fn.tempname()
  vim.fn.mkdir(nongit_dir, "p")
  vim.fn.mkdir(unborn_dir, "p")
  assert_eq(vim.system({ "git", "-C", unborn_dir, "init" }, { text = true }):wait().code, 0, "git init unborn")
  assert_eq(runtime.capture_snapshot(nongit_dir), "nogit", "non-git directory snapshot is deterministic 'nogit'")
  assert_eq(runtime.capture_snapshot(unborn_dir), "unborn-clean", "empty unborn git repo snapshot is deterministic 'unborn-clean'")
  ap.start("Non-git evidence check", { root = nongit_dir, workflow = "sdd", no_launch = true })
  write_evidence(nongit_dir .. "/spec.md", "Non-git spec")
  assert_eq(ap.mark_ready({ root = nongit_dir }), true, "non-git spec ready")
  assert_true(ap.approve({ root = nongit_dir, auto_run = true, no_launch = true }) ~= nil, "non-git -> implement")
  assert_eq(ap.mark_ready({ root = nongit_dir }), false, "non-git implement does NOT falsely pass via timestamp drift")
  vim.fn.delete(nongit_dir, "rf")
  vim.fn.delete(unborn_dir, "rf")

  -- (d) Continuous buffer reuse + invalidated buffer on exit still routes AgentBufferExit to running `implement` (not approved `spec`)
  local reuse_dir = vim.fn.tempname()
  vim.fn.mkdir(reuse_dir, "p")
  local r_buf = vim.api.nvim_create_buf(false, true)
  local prev_sp, prev_sd, prev_st = ab.spawn, ab.send, ab.status
  ab.spawn = function() return r_buf, nil end
  ab.send = function() return true end
  ab.status = function(b)
    if b == r_buf then
      return { bufnr = b, profile = "claude", status = "running", running = true, cwd = reuse_dir }
    end
    return prev_st(b)
  end
  ap.start("Reuse exit routing", { root = reuse_dir, workflow = "sdd", launch = false })
  assert_eq(ap.run_stage("spec", { root = reuse_dir }), true, "spec spawned r_buf")
  write_evidence(reuse_dir .. "/spec.md", "Reuse spec")
  assert_eq(ap.mark_ready({ root = reuse_dir }), true, "spec ready")
  assert_true(ap.approve({ root = reuse_dir, auto_run = true }) ~= nil, "implement reused r_buf")
  assert_eq(ap.current(reuse_dir).stages.spec.bufnr, nil, "buffer ownership transferred off approved spec stage")
  write_evidence(reuse_dir .. "/spec.md", "Reuse impl output")
  vim.api.nvim_exec_autocmds("User", { pattern = "AgentBufferExit", data = { bufnr = r_buf, profile = "claude", exit_code = 0 } })
  assert_eq(ap.current(reuse_dir).stages.implement.status, "awaiting_approval", "reused buffer exit routed cleanly to running implement stage")
  ab.spawn, ab.send, ab.status = prev_sp, prev_sd, prev_st
  pcall(vim.api.nvim_buf_delete, r_buf, { force = true })
  vim.fn.delete(reuse_dir, "rf")

  -- 11. Custom non-builtin stage names: explicit evidence="artifact" & dynamic fresh_context report exclusion
  local custom_repo = vim.fn.tempname()
  vim.fn.mkdir(custom_repo, "p")
  local function gc(args)
    local cmd = { "git", "-C", custom_repo }
    for _, a in ipairs(args) do cmd[#cmd + 1] = a end
    assert_eq(vim.system(cmd, { text = true }):wait().code, 0, "git " .. table.concat(args, " "))
  end
  gc({ "init" })
  gc({ "config", "user.email", "test@example.com" })
  gc({ "config", "user.name", "aVim Test" })
  vim.fn.writefile({ "return 1" }, custom_repo .. "/lib.lua")
  vim.fn.writefile({ "# Readme" }, custom_repo .. "/README.md")
  gc({ "add", "." })
  gc({ "commit", "-m", "init" })

  ap.setup({
    workflows = {
      sec_flow = {
        description = "Design -> Build -> Security Blind Audit",
        stages = {
          { name = "design", role = "main", artifact = "design.md", evidence = "artifact" },
          { name = "build", role = "main", artifact = "design.md", evidence = "code_or_artifact" },
          {
            name = "security_audit",
            role = "auditor",
            artifact = "security-review-round-{round}.md",
            fresh_context = true,
            repeatable = true,
            rework_stage = "build",
          },
        },
      },
    },
  })
  ap.start("Security hardening", { root = custom_repo, workflow = "sec_flow", no_launch = true })
  -- Modifying code MUST NOT bypass a custom `design` stage with evidence="artifact"
  vim.fn.writefile({ "return 2" }, custom_repo .. "/lib.lua")
  assert_eq(ap.mark_ready({ root = custom_repo }), false, "custom design stage (evidence='artifact') cannot be bypassed via code diff alone")
  write_evidence(custom_repo .. "/design.md", "Threat model & design decisions")
  assert_eq(ap.mark_ready({ root = custom_repo }), true, "custom design stage passes once design.md has substantive update")
  assert_true(ap.approve({ root = custom_repo, auto_run = true, no_launch = true }) ~= nil, "design -> build")
  vim.fn.writefile({ "return 3" }, custom_repo .. "/lib.lua")
  assert_eq(ap.mark_ready({ root = custom_repo }), true, "custom build stage passes via real code diff")
  assert_true(ap.approve({ root = custom_repo, auto_run = true, no_launch = true }) ~= nil, "build -> security_audit")
  local sec_run = ap.current(custom_repo)
  write_evidence(custom_repo .. "/security-review-round-1.md", "Round 1 security findings")
  local docs = require("agent-powers.docs")
  local sec_docs = table.concat(docs.discover_docs(custom_repo, sec_run), ",")
  assert_true(sec_docs:find("README.md", 1, true) ~= nil, "discover_docs includes truth doc README.md")
  assert_true(sec_docs:find("security-review-round-1.md", 1, true) == nil, "discover_docs dynamically excludes custom fresh_context report template")
  vim.fn.delete(custom_repo, "rf")

  -- 12. Auditor resume-flag warning & explicit fresh-session notice when previous main buffer exited
  local warn_dir = vim.fn.tempname()
  vim.fn.mkdir(warn_dir, "p")
  ab.setup({ profiles = { codex = { cmd = { "codex", "resume", "--last" } } } })
  assert_true(#runtime.profile_resume_flags("codex") >= 1, "profile_resume_flags detects resume/--last on auditor profile")

  local captured_warns = {}
  local orig_notify_w = vim.notify
  vim.notify = function(msg) captured_warns[#captured_warns + 1] = tostring(msg) end
  local prev_sp2, prev_sd2, prev_st2 = ab.spawn, ab.send, ab.status
  local spawned_bufs = {}
  local w_mock_status = {}
  ab.spawn = function(prof, sopts)
    local b = vim.api.nvim_create_buf(false, true)
    w_mock_status[b] = { bufnr = b, profile = prof, status = "running", running = true, cwd = sopts and sopts.cwd }
    spawned_bufs[#spawned_bufs + 1] = b
    return b, nil
  end
  ab.status = function(b)
    return w_mock_status[b] or prev_st2(b)
  end
  ab.send = function() return true end

  ap.setup({})
  ap.start("Session honesty test", { root = warn_dir, workflow = "sdd", launch = false })
  assert_eq(ap.run_stage("spec", { root = warn_dir, profile = "claude" }), true, "spec starts")
  -- Simulate main agent exiting before implement
  w_mock_status[spawned_bufs[1]] = { bufnr = spawned_bufs[1], profile = "claude", status = "exited", running = false, cwd = warn_dir }
  write_evidence(warn_dir .. "/spec.md", "Honest spec")
  assert_eq(ap.mark_ready({ root = warn_dir }), true, "spec ready")
  assert_true(ap.approve({ root = warn_dir, auto_run = true }) ~= nil, "implement starts fresh session")
  local joined_w = table.concat(captured_warns, "\n")
  assert_true(joined_w:find("previous main session exited", 1, true) ~= nil, "notifies explicitly when previous main session exited and a fresh session starts")
  write_evidence(warn_dir .. "/spec.md", "Honest impl")
  assert_eq(ap.mark_ready({ root = warn_dir }), true, "implement ready")
  captured_warns = {}
  assert_true(ap.approve({ root = warn_dir, auto_run = false }) ~= nil, "approve implement")
  assert_eq(ap.run_stage("audit", { root = warn_dir, profile = "codex" }), true, "audit starts with resume-flagged profile")
  local joined_aud = table.concat(captured_warns, "\n")
  assert_true(joined_aud:find("session-resume flag", 1, true) ~= nil, "warns when auditor profile contains session-resume flags")

  -- Same-root external disk update to per-project state file is picked up by state.get() via mtime check
  local cur_w = state.get(warn_dir)
  local rfile = tmp_state .. "/runs/" .. vim.fn.sha256(state.path_key(cur_w.root)):sub(1, 16) .. ".json"
  local disk_run = vim.json.decode(table.concat(vim.fn.readfile(rfile), "\n"))
  disk_run.goal = "Updated from sibling nvim"
  vim.fn.writefile({ vim.json.encode(disk_run) }, rfile)
  assert_eq(state.get(warn_dir).goal, "Updated from sibling nvim", "state.get() reloads when per-project state file changes on disk")

  vim.notify = orig_notify_w
  ab.spawn, ab.send, ab.status = prev_sp2, prev_sd2, prev_st2
  ab.setup()
  for _, b in ipairs(spawned_bufs) do pcall(vim.api.nvim_buf_delete, b, { force = true }) end
  vim.fn.delete(warn_dir, "rf")

  -- 13. Dead owner_pid reconciliation, reaudit->rework->fix points to Round 2, codex -c config not false-positive,
  --     zero-doc blind audit does not list its own blank template, and function prompts are rejected cleanly
  local dead_dir = vim.fn.tempname()
  vim.fn.mkdir(dead_dir, "p")
  local dead_run = ap.start("Dead pid test", { root = dead_dir, workflow = "sdd", no_launch = true })
  dead_run.stages.spec.owner_pid = 99999999
  dead_run.stages.spec.bufnr = 999999
  state.save(dead_run)
  state._reset_for_test()
  local recon = ap.current(dead_dir)
  assert_eq(recon.stages.spec.status, "needs_attention", "dead owner_pid from crashed Neovim is reconciled to needs_attention")
  assert_eq(recon.stages.spec.owner_pid, nil, "dead owner_pid cleared after reconciliation")

  -- Reaudit Round 2 -> rework -> fix prompt targets audit-round-2.md (not round 1) and marks Round 2 reworked
  local rw2_dir = vim.fn.tempname()
  vim.fn.mkdir(rw2_dir, "p")
  ap.start("Reaudit rework test", { root = rw2_dir, workflow = "audit", no_launch = true })
  local r1_file = ap.current(rw2_dir).audit_rounds[1].artifact
  write_evidence(r1_file, "Round 1 issue")
  assert_eq(ap.mark_ready({ root = rw2_dir }), true, "audit r1 ready")
  assert_true(ap.approve({ root = rw2_dir, auto_run = true, no_launch = true }) ~= nil, "r1 -> fix")
  write_evidence(r1_file, "Fix applied")
  assert_eq(ap.mark_ready({ root = rw2_dir }), true, "fix ready")
  assert_true(ap.approve({ root = rw2_dir, auto_run = true, no_launch = true }) ~= nil, "fix -> reaudit r2")
  local r2_file = ap.current(rw2_dir).audit_rounds[2].artifact
  write_evidence(r2_file, "Round 2 remaining issue")
  assert_eq(ap.mark_ready({ root = rw2_dir }), true, "reaudit r2 ready")
  assert_true(ap.rework({ root = rw2_dir, auto_run = true, no_launch = true }) ~= nil, "reaudit r2 -> rework -> fix")
  local rw2_after = ap.current(rw2_dir)
  assert_eq(rw2_after.audit_rounds[2].status, "reworked", "rework marks latest audit round as reworked")
  local fix_prompt = ap.stage_prompt(rw2_after, "fix")
  assert_true(fix_prompt:find(vim.fs.basename(r2_file), 1, true) ~= nil, "fix prompt after reaudit targets latest round: " .. fix_prompt)

  -- Zero-doc directory blind audit prompt must NOT fall back to reading its own blank audit-round-1.md
  local empty_doc_dir = vim.fn.tempname()
  vim.fn.mkdir(empty_doc_dir, "p")
  local ed_run = ap.start("Zero doc check", { root = empty_doc_dir, workflow = "audit", no_launch = true })
  local ed_prompt = ap.stage_prompt(ed_run, "audit")
  assert_true(ed_prompt:find("Project truth docs to read: audit-round-1.md", 1, true) == nil, "zero-doc audit does not tell auditor to read its own blank report")

  -- codex -c key=val is a config flag, NOT a session-resume flag
  ab.setup({ profiles = { codex = { cmd = { "codex", "-c", "model_reasoning_effort=high" } } } })
  assert_eq(#runtime.profile_resume_flags("codex"), 0, "codex -c key=val is not falsely flagged as session-resume")
  ab.setup()

  -- Non-serializable function prompt rejected cleanly by schema validation
  ap.setup({
    workflows = {
      bad_fn_wf = {
        stages = { { name = "s1", role = "main", prompt = function() return "x" end } },
      },
    },
  })
  local bad_fn_wf, bad_fn_err = config.get_workflow("bad_fn_wf")
  assert_eq(bad_fn_wf, nil, "function prompt rejected cleanly so runs.json is always JSON-serializable")
  assert_true(type(bad_fn_err) == "string", "invalid function prompt returns descriptive error")
  ap.setup({})

  -- 14. Built-in `wiki` preset (LLM Wiki: ingest -> query -> blind lint + rework to ingest)
  local wiki_dir = vim.fn.tempname()
  vim.fn.mkdir(wiki_dir .. "/raw", "p")
  vim.fn.mkdir(wiki_dir .. "/wiki", "p")
  vim.fn.writefile({ "# Vault Schema", "", "- Prefer relative Markdown links for Vim gf compatibility." }, wiki_dir .. "/wiki/schema.md")
  vim.fn.writefile({ "# Source Paper", "", "Compiled markdown wikis avoid stateless RAG chunk drift." }, wiki_dir .. "/raw/paper.md")

  local w_run = ap.start("Ingest paper.md and synthesize RAG comparison", { root = wiki_dir, workflow = "wiki", no_launch = true })
  assert_eq(w_run.workflow, "wiki", "wiki preset recorded on run")
  assert_eq(w_run.stage, "ingest", "wiki preset starts at ingest stage")
  assert_eq(vim.fn.filereadable(wiki_dir .. "/wiki/log.md"), 1, "ingest seeds wiki/log.md")
  assert_eq(ap.mark_ready({ root = wiki_dir }), false, "untouched wiki/log.md template blocked by evidence gate")
  vim.fn.writefile({
    "# Wiki Log",
    "",
    "## [2026-12-28] ingest | paper.md",
    "- Compiled raw/paper.md into wiki/sources/paper.md and wiki/concepts/llm-wiki.md.",
  }, wiki_dir .. "/wiki/log.md")
  assert_eq(ap.mark_ready({ root = wiki_dir }), true, "ingest mark_ready after substantive wiki/log.md update")
  assert_true(ap.approve({ root = wiki_dir, auto_run = true, no_launch = true }) ~= nil, "ingest -> query")
  assert_eq(ap.current(wiki_dir).stage, "query", "advanced to query stage")
  assert_eq(vim.fn.filereadable(wiki_dir .. "/wiki/index.md"), 1, "query seeds wiki/index.md")
  local idx_tpl = table.concat(vim.fn.readfile(wiki_dir .. "/wiki/index.md"), "\n")
  assert_true(idx_tpl:find("## Sources", 1, true) ~= nil and idx_tpl:find("## Synthesis", 1, true) ~= nil, "wiki/index.md template includes standard taxonomy sections")
  assert_eq(ap.mark_ready({ root = wiki_dir }), false, "untouched wiki/index.md template blocked by evidence gate")
  vim.fn.writefile({
    "# Wiki Index",
    "",
    "## Sources",
    "- [paper.md](sources/paper.md) — Core LLM Wiki principles from raw/paper.md",
    "",
    "## Synthesis",
    "- [rag-vs-wiki.md](synthesis/rag-vs-wiki.md) — Why compiled wikis outperform stateless RAG for personal vaults",
  }, wiki_dir .. "/wiki/index.md")
  assert_eq(ap.mark_ready({ root = wiki_dir }), true, "query mark_ready after updating wiki/index.md")
  assert_true(ap.approve({ root = wiki_dir, auto_run = true, no_launch = true }) ~= nil, "query -> lint")
  local lint_cur = ap.current(wiki_dir)
  assert_eq(lint_cur.stage, "lint", "advanced to blind lint stage")
  assert_eq(ap.capabilities(wiki_dir).can_audit_round, true, "wiki lint supports repeatable fresh-context rounds")
  assert_eq(ap.capabilities(wiki_dir).rework_stage, "ingest", "wiki lint reworks back to ingest")
  local lint_r1 = lint_cur.audit_rounds[1].artifact
  assert_eq(vim.fn.filereadable(lint_r1), 1, "lint writes isolated report in state storage")
  assert_eq(vim.fn.filereadable(wiki_dir .. "/audit-round-1.md"), 0, "wiki lint does not pollute vault root with audit-round-1.md")
  local lint_prompt = ap.stage_prompt(lint_cur, "lint")
  assert_true(lint_prompt:find("wiki/schema.md", 1, true) ~= nil, "wiki lint discovers wiki/schema.md")
  assert_true(lint_prompt:find("wiki/index.md", 1, true) ~= nil, "wiki lint discovers wiki/index.md")
  write_evidence(lint_r1, "Medium: wiki/concepts/llm-wiki.md is missing from wiki/index.md")
  assert_eq(ap.mark_ready({ root = wiki_dir }), true, "lint mark_ready after writing findings")
  local w_rw = ap.rework({ root = wiki_dir, auto_run = true, no_launch = true })
  assert_true(w_rw ~= nil and w_rw.stage == "ingest", "wiki lint rework routes cleanly back to ingest")
  assert_eq(ap.stage_prompt(w_rw, "ingest"):find(vim.fs.basename(lint_r1), 1, true) ~= nil, true, "rework ingest prompt references latest lint report")
  vim.fn.delete(wiki_dir, "rf")

  -- 15. Planning scratch docs (plan.md, roadmap.md) excluded from auto-discovery unless explicitly opted in,
  --     and all built-in prompt templates resolve cleanly with zero unexpanded placeholders
  local scratch_dir = vim.fn.tempname()
  vim.fn.mkdir(scratch_dir, "p")
  vim.fn.writefile({ "# Product" }, scratch_dir .. "/product.md")
  vim.fn.writefile({ "# Draft Plan" }, scratch_dir .. "/plan.md")
  vim.fn.writefile({ "# Draft Roadmap" }, scratch_dir .. "/roadmap.md")
  local docs_mod = require("agent-powers.docs")
  local auto_docs = table.concat(docs_mod.discover_docs(scratch_dir), ",")
  assert_true(auto_docs:find("product.md", 1, true) ~= nil, "auto-discovery keeps truth doc product.md")
  assert_true(auto_docs:find("plan.md", 1, true) == nil, "auto-discovery excludes planning scratch file plan.md")
  assert_true(auto_docs:find("roadmap.md", 1, true) == nil, "auto-discovery excludes planning scratch file roadmap.md")
  ap.setup({ docs = { "product.md", "plan.md" } })
  local optin_docs = table.concat(docs_mod.discover_docs(scratch_dir), ",")
  assert_true(optin_docs:find("plan.md", 1, true) ~= nil, "explicit docs option still allows opting into plan.md")
  ap.setup({})

  local prompts_mod = require("agent-powers.prompts")
  local prompt_files = vim.fn.glob(ap_root .. "/prompts/*.md", false, true)
  assert_true(#prompt_files >= 6, "bundled prompt templates exist under prompts/")
  for _, pfile in ipairs(prompt_files) do
    local pname = vim.fn.fnamemodify(pfile, ":t:r")
    local raw_tpl = prompts_mod.read(pname)
    assert_true(type(raw_tpl) == "string" and vim.trim(raw_tpl) ~= "", "prompt template non-empty: " .. pname)
  end
  for _, wf_name in ipairs({ "sdd", "audit", "wiki" }) do
    local r_tpl = ap.start("Check prompt templates", { root = scratch_dir, workflow = wf_name, launch = false })
    for _, st_name in ipairs(config.stage_names(r_tpl)) do
      local rendered = ap.stage_prompt(r_tpl, st_name)
      assert_true(rendered:find("{[%w_]+}") == nil, ("rendered prompt for %s/%s has no unexpanded placeholders"):format(wf_name, st_name))
      local sdef = config.stage_def(r_tpl, st_name)
      if sdef and sdef.fresh_context then
        assert_true(
          rendered:find("Convergence Assessment", 1, true) ~= nil,
          ("fresh-context prompt for %s/%s reminds auditor to fill Convergence Assessment"):format(wf_name, st_name)
        )
      end
    end
  end
  vim.fn.delete(scratch_dir, "rf")

  runtime.available_profiles = orig_avail_h
  vim.fn.delete(dead_dir, "rf")
  vim.fn.delete(rw2_dir, "rf")
  vim.fn.delete(empty_doc_dir, "rf")
end)

vim.fn.delete(tmp_state, "rf")
vim.fn.delete(tmp_proj, "rf")
vim.fn.delete(tmp_skills, "rf")

if not ok_test then
  error(test_err)
end

print("agent-powers.nvim workflow test PASSED")
