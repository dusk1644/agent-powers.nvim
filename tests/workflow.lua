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

  -- 1. Profile resolution: heterogeneous auditor + legacy role fallback + non-runnable explicit role rejected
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

  -- Legacy roles.reviewer fallback still works for backward compatibility
  ap.setup({ roles = { main = nil, auditor = nil, coder = "claude", reviewer = "codex" } })
  runtime.available_profiles = function() return { "claude", "codex" }, "claude" end
  assert_eq(runtime.resolve_profile("main"), "claude", "legacy roles.coder fallback resolves main")
  assert_eq(runtime.resolve_profile("auditor", "claude"), "codex", "legacy roles.reviewer fallback resolves auditor")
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

  -- Re-run spec -> clean exit -> approve -> implement
  assert_eq(ap.run_stage("spec", { root = tmp_proj }), true, "re-run spec after needs_attention")
  local spec_buf = spawn_calls[2].bufnr
  assert_eq(ap.approve({ root = tmp_proj }), nil, "approve MUST reject running stage")
  vim.api.nvim_exec_autocmds("User", {
    pattern = "AgentBufferExit",
    data = { bufnr = spec_buf, profile = "claude", exit_code = 0 },
  })
  assert_eq(ap.current(tmp_proj).stages.spec.status, "awaiting_approval", "clean exit opens approval gate")
  assert_eq(ap.summary(tmp_proj), "spec [gate]", "summary reflects spec gate")
  local r_impl = ap.approve({ root = tmp_proj, auto_run = true })
  assert_true(r_impl ~= nil and r_impl.stage == "implement", "spec approved -> implement")

  -- Crash exit -> needs_attention; pause blocks run/approve; explicit resume recovers
  vim.api.nvim_exec_autocmds("User", {
    pattern = "AgentBufferExit",
    data = { bufnr = spawn_calls[3].bufnr, profile = "claude", exit_code = 1 },
  })
  assert_eq(ap.current(tmp_proj).stages.implement.status, "needs_attention", "crash flags needs_attention")
  assert_eq(ap.approve({ root = tmp_proj }), nil, "approve MUST reject needs_attention stage")
  ap.stop({ root = tmp_proj })
  assert_eq(ap.run_stage("implement", { root = tmp_proj }), false, "paused workflow rejects run_stage")
  assert_eq(ap.approve({ root = tmp_proj }), nil, "paused workflow rejects approve")
  assert_true(ap.resume({ root = tmp_proj }) ~= nil, "explicit resume reactivates paused workflow")
  assert_eq(ap.mark_ready({ root = tmp_proj }), true, "implement mark_ready")

  -- 3. Multi-round Fresh-Context Audit + Rework Convergence Loop!
  assert_true(ap.approve({ root = tmp_proj, auto_run = true }) ~= nil, "implement -> audit (Round #1)")
  assert_eq(spawn_calls[4].profile, "codex", "audit Round #1 spawns heterogeneous codex profile")
  assert_true(spawn_calls[4].opts.prompt:find("Round #1", 1, true) ~= nil, "audit Round #1 prompt includes round number")
  assert_true(spawn_calls[4].opts.prompt:find("STRICTLY READ-ONLY", 1, true) ~= nil, "audit prompt enforces read-only posture")
  assert_eq(vim.fn.filereadable(tmp_proj .. "/audit-round-1.md"), 1, "Round #1 creates audit-round-1.md")
  assert_eq(ap.summary(tmp_proj), "audit#1 [running]", "summary shows audit round #1")

  -- Launch a second Fresh-Context Audit round with a targeted focus angle (`security`)
  assert_eq(ap.audit_round({ root = tmp_proj, angle = "security" }), true, "audit_round launches Round #2 with fresh context")
  assert_eq(#spawn_calls, 5, "Round #2 spawned a brand-new isolated buffer")
  assert_true(spawn_calls[5].bufnr ~= spawn_calls[4].bufnr, "Round #2 buffer is distinct from Round #1")
  assert_true(spawn_calls[5].opts.prompt:find("Round #2", 1, true) ~= nil, "Round #2 prompt shows Round #2")
  assert_true(spawn_calls[5].opts.prompt:find("Security & safety", 1, true) ~= nil, "Round #2 prompt includes security focus")
  assert_eq(vim.fn.filereadable(tmp_proj .. "/audit-round-2.md"), 1, "Round #2 creates audit-round-2.md")
  assert_eq(#ap.current(tmp_proj).audit_rounds, 2, "run tracks both fresh-context audit rounds")

  -- Findings found -> Rework sends run back to `implement` with audit-round-2.md as feedback, preserving audit history!
  local rw_run = ap.rework({ root = tmp_proj, auto_run = true })
  assert_true(rw_run ~= nil and rw_run.stage == "implement", "rework returns workflow to implement stage")
  assert_eq(rw_run.rework_count, 1, "rework_count incremented to 1")
  assert_eq(#rw_run.audit_rounds, 2, "prior audit rounds preserved across rework")
  assert_true(spawn_calls[6].opts.prompt:find("audit-round-2.md", 1, true) ~= nil, "rework implement prompt references latest audit artifact")

  -- Finish rework -> return to audit (Round #3 fresh context) -> converged -> approve -> done!
  assert_eq(ap.mark_ready({ root = tmp_proj }), true, "reworked implement mark_ready")
  assert_true(ap.approve({ root = tmp_proj, auto_run = true }) ~= nil, "reworked implement -> audit Round #3")
  assert_eq(ap.current(tmp_proj).stages.audit.round, 3, "audit advanced cleanly to Round #3")
  assert_eq(vim.fn.filereadable(tmp_proj .. "/audit-round-3.md"), 1, "Round #3 creates audit-round-3.md")
  assert_eq(ap.mark_ready({ root = tmp_proj }), true, "audit Round #3 mark_ready")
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

  -- 5. Safe skill sync: ships 3 focused skills and never silently overwrites user-modified SKILL.md
  local sync1 = skills.sync({ target_dirs = { tmp_skills } })
  assert_eq(sync1.copied, 3, "initial sync copies 3 focused skills (spec, implement, audit)")

  local custom_skill = tmp_skills .. "/agent-powers-spec/SKILL.md"
  vim.fn.writefile({ "# My custom user skill" }, custom_skill)

  local sync2 = skills.sync({ target_dirs = { tmp_skills } })
  assert_eq(#sync2.conflicts, 1, "modified skill reported as conflict instead of overwritten")
  assert_eq(vim.fn.readfile(custom_skill)[1], "# My custom user skill", "user modification preserved")

  local sync3 = skills.sync({ target_dirs = { tmp_skills }, force = true })
  assert_eq(sync3.copied, 1, "force sync updates conflicting skill")
  assert_eq(#sync3.backed_up, 1, "force sync creates backup before overwriting")

  -- 6. Built-in `audit` preset (`audit -> fix -> reaudit`) & declarative custom linear workflows
  local wf_list = ap.workflows()
  assert_true(#wf_list >= 2, "exposes built-in sdd and audit presets")
  local bad_run, bad_err = ap.start("nope", { root = tmp_proj, workflow = "nonexistent_flow", launch = false })
  assert_eq(bad_run, nil, "unknown workflow name rejected")
  assert_true(type(bad_err) == "string" and bad_err:find("unknown workflow", 1, true) ~= nil, "clear error for unknown workflow")

  local aud_run = ap.start("Audit existing auth module", { root = tmp_proj, workflow = "audit", dry_run = true })
  assert_eq(aud_run.workflow, "audit", "standalone audit preset recorded on run")
  assert_eq(aud_run.stage, "audit", "audit preset starts at audit stage")
  assert_eq(ap.summary(tmp_proj), "audit:audit#1 [running]", "summary prefixes non-default workflow & round")
  assert_eq(ap.run_stage("reaudit", { root = tmp_proj, dry_run = true }), false, "audit preset enforces strict linear order")
  assert_eq(ap.mark_ready({ root = tmp_proj }), true, "audit mark_ready")
  assert_true(ap.approve({ root = tmp_proj, auto_run = true, dry_run = true }) ~= nil, "audit -> fix")
  assert_eq(ap.mark_ready({ root = tmp_proj }), true, "fix mark_ready")
  assert_true(ap.approve({ root = tmp_proj, auto_run = true, dry_run = true }) ~= nil, "fix -> reaudit")
  assert_eq(ap.mark_ready({ root = tmp_proj }), true, "reaudit mark_ready")
  assert_true(ap.approve({ root = tmp_proj }) ~= nil, "reaudit -> done")
  assert_eq(ap.current(tmp_proj).status, "done", "standalone audit workflow completed")

  -- Every stage prompt across BOTH built-in presets replaces every placeholder
  for _, preset_name in ipairs({ "sdd", "audit" }) do
    local p_run = ap.start("Check placeholders", { root = tmp_proj, workflow = preset_name, launch = false })
    for _, st_name in ipairs(config.stage_names(p_run)) do
      local rendered = ap.stage_prompt(p_run, st_name)
      assert_true(
        rendered:find("{", 1, true) == nil,
        ("preset '%s' stage '%s' has unreplaced placeholder: %s"):format(preset_name, st_name, rendered)
      )
    end
  end

  -- Invalid workflow name in start() MUST NOT stop/kill the currently running Agent
  local live_run = ap.start("Live task", { root = tmp_proj, workflow = "sdd", dry_run = true })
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
  assert_eq(ap.run_stage("draft", { root = tmp_proj, dry_run = true }), true, "run ungated stage")
  assert_true(ap.approve({ root = tmp_proj }) ~= nil, "gate=false permits approval once stage has started running")
  assert_eq(ap.current(tmp_proj).stage, "audit", "advanced to audit stage")

  -- Per-root bounded history preserved across busy project churn
  local proj_quiet = tmp_proj .. "/quiet"
  local proj_busy = tmp_proj .. "/busy"
  vim.fn.mkdir(proj_quiet, "p")
  vim.fn.mkdir(proj_busy, "p")
  ap.start("Quiet 1", { root = proj_quiet, workflow = "audit", launch = false })
  ap.start("Quiet 2", { root = proj_quiet, workflow = "audit", launch = false })
  for i = 1, 25 do
    ap.start("Busy " .. i, { root = proj_busy, workflow = "audit", launch = false })
  end
  assert_eq(#state.history(proj_quiet), 1, "quiet project history preserved despite busy project churn")
  assert_eq(#state.history(proj_busy), 20, "busy project history capped at 20 per root")

  -- 7. Healthcheck runs cleanly
  local h_ok, h_err = pcall(require("agent-powers.health").check)
  assert_true(h_ok, "health check succeeded: " .. tostring(h_err))
end)

vim.fn.delete(tmp_state, "rf")
vim.fn.delete(tmp_proj, "rf")
vim.fn.delete(tmp_skills, "rf")

if not ok_test then
  error(test_err)
end

print("agent-powers.nvim workflow test PASSED")
