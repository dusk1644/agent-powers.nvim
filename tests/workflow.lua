-- Headless test suite for agent-powers.nvim (strict state machine, spawn runtime, safe skill sync).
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
  local runtime = require("agent-powers.runtime")
  local state = require("agent-powers.state")
  local skills = require("agent-powers.skills")

  ap.setup({
    roles = {
      planner = "claude",
      coder = "claude",
      reviewer = nil,
      tester = "claude",
    },
  })

  -- 1. Profile resolution: heterogeneous reviewer + non-runnable explicit role rejected
  local orig_avail = runtime.available_profiles
  runtime.available_profiles = function()
    return { "claude", "codex" }, "claude"
  end
  local rev_prof, rev_note = runtime.resolve_profile("reviewer", "claude")
  assert_eq(rev_prof, "codex", "reviewer picks different profile from coder")
  assert_eq(rev_note, nil, "no fallback warning when heterogeneous profile exists")
  assert_eq(runtime.resolve_profile("coder"), "claude", "coder uses configured runnable role")

  -- Single-profile fallback warns explicitly
  runtime.available_profiles = function()
    return { "claude" }, "claude"
  end
  local fb_prof, fb_note = runtime.resolve_profile("reviewer", "claude")
  assert_eq(fb_prof, "claude", "single-profile fallback picks available profile")
  assert_true(type(fb_note) == "string" and fb_note:find("single-profile", 1, true) ~= nil, "single-profile fallback emits warning")

  -- Non-runnable explicit role rejected
  runtime.available_profiles = function()
    return { "codex" }, "codex"
  end
  local bad_prof, bad_err = runtime.resolve_profile("planner")
  assert_eq(bad_prof, nil, "non-runnable explicit role returns nil")
  assert_true(type(bad_err) == "string" and bad_err:find("not runnable", 1, true) ~= nil, "clear error for non-runnable role")

  runtime.available_profiles = function()
    return { "claude", "codex" }, "claude"
  end

  -- 2. Strict Human-in-the-Loop gate & stage order enforcement (negative cases!)
  local run = ap.start("Add auth middleware", { root = tmp_proj, launch = false })
  assert_eq(run.stages.plan.status, "pending", "plan starts pending when launch=false")
  local r_pend, e_pend = ap.approve({ root = tmp_proj })
  assert_eq(r_pend, nil, "approve MUST reject pending stage")
  assert_true(type(e_pend) == "string" and e_pend:find("gate blocked", 1, true) ~= nil, "clear gate blocked error")
  assert_eq(ap.current(tmp_proj).stage, "plan", "stage did not advance from pending")

  -- Cannot skip ahead from pending plan to review or implement
  local skip_ok, skip_err = ap.run_stage("review", { root = tmp_proj })
  assert_eq(skip_ok, false, "run_stage MUST reject skipping ahead from plan to review")
  assert_true(type(skip_err) == "string" and skip_err:find("stage order violation", 1, true) ~= nil, "clear order violation message")
  assert_eq(ap.current(tmp_proj).stage, "plan", "run.stage remains plan after rejected skip")
  assert_eq(ap.current(tmp_proj).stages.review.status, "pending", "review remains pending")

  -- Real spawn path check via stubbed ab.spawn (verifies cwd, visible, submit, prompt, buffer token)
  local orig_spawn = ab.spawn
  local spawn_calls = {}
  ab.spawn = function(prof, opts)
    local b = vim.api.nvim_create_buf(false, true)
    spawn_calls[#spawn_calls + 1] = { profile = prof, opts = opts, bufnr = b }
    return b, nil
  end

  local ok_run = ap.run_stage("plan", { root = tmp_proj })
  assert_eq(ok_run, true, "run_stage launched via ab.spawn")
  assert_eq(#spawn_calls, 1, "ab.spawn invoked once")
  assert_eq(spawn_calls[1].opts.cwd, tmp_proj:gsub("\\", "/"), "spawn receives exact run.root as cwd")
  assert_eq(spawn_calls[1].opts.visible, true, "spawn opens visible split")
  assert_eq(spawn_calls[1].opts.submit, true, "spawn submits prompt when ready")
  assert_eq(vim.b[spawn_calls[1].bufnr].agent_powers_run_id, run.id, "agent buffer tagged with run id")

  -- Duplicate run_stage while already running must be rejected (no second spawn)
  local dup_ok = ap.run_stage("plan", { root = tmp_proj })
  assert_eq(dup_ok, false, "duplicate run_stage while running MUST be rejected")
  assert_eq(#spawn_calls, 1, "no second spawn occurred")
  assert_eq(ap.current(tmp_proj).stages.plan.bufnr, spawn_calls[1].bufnr, "original bufnr preserved")

  -- Wiping a running stage buffer transitions stage to needs_attention instead of hanging
  vim.api.nvim_buf_delete(spawn_calls[1].bufnr, { force = true })
  assert_eq(ap.current(tmp_proj).stages.plan.status, "needs_attention", "wiped agent buffer flags needs_attention")

  -- Re-run plan after wipe -> clean exit opens approval gate
  assert_eq(ap.run_stage("plan", { root = tmp_proj }), true, "re-run plan after needs_attention")
  assert_eq(#spawn_calls, 2, "second spawn after previous buffer closed")
  local plan_buf = spawn_calls[2].bufnr

  -- Approve MUST reject running stage
  local r_run = ap.approve({ root = tmp_proj })
  assert_eq(r_run, nil, "approve MUST reject running stage")

  -- Clean AgentBufferExit transitions running -> awaiting_approval
  vim.api.nvim_exec_autocmds("User", {
    pattern = "AgentBufferExit",
    data = { bufnr = plan_buf, profile = "claude", exit_code = 0 },
  })
  assert_eq(ap.current(tmp_proj).stages.plan.status, "awaiting_approval", "clean exit opens approval gate")
  assert_eq(ap.summary(tmp_proj), "plan [gate]", "summary reflects gate")

  -- Now approve succeeds -> implement
  local r_ok = ap.approve({ root = tmp_proj, auto_run = true })
  assert_true(r_ok ~= nil and r_ok.stage == "implement", "approve succeeds at awaiting_approval gate")

  -- Crash exit -> needs_attention; approve MUST reject needs_attention
  vim.api.nvim_exec_autocmds("User", {
    pattern = "AgentBufferExit",
    data = { bufnr = spawn_calls[3].bufnr, profile = "claude", exit_code = 1 },
  })
  assert_eq(ap.current(tmp_proj).stages.implement.status, "needs_attention", "crash flags needs_attention")
  assert_eq(ap.approve({ root = tmp_proj }), nil, "approve MUST reject needs_attention stage")

  -- Pause -> run_stage & approve MUST be rejected until explicit resume()
  ap.stop({ root = tmp_proj })
  assert_eq(ap.current(tmp_proj).status, "paused", "workflow paused")
  assert_eq(ap.run_stage("implement", { root = tmp_proj }), false, "run_stage MUST reject paused workflow")
  assert_eq(ap.approve({ root = tmp_proj }), nil, "approve MUST reject paused workflow")

  -- Explicit resume -> mark_ready -> approve -> review -> verify -> done
  assert_true(ap.resume({ root = tmp_proj }) ~= nil, "explicit resume reactivates paused workflow")
  assert_eq(ap.mark_ready({ root = tmp_proj }), true, "mark_ready transitions needs_attention -> awaiting_approval")
  assert_true(ap.approve({ root = tmp_proj, auto_run = true }) ~= nil, "implement -> review")
  assert_eq(spawn_calls[4].profile, "codex", "review stage automatically spawned heterogeneous codex profile")

  assert_eq(ap.mark_ready({ root = tmp_proj }), true, "review mark_ready")
  assert_true(ap.approve({ root = tmp_proj, auto_run = true }) ~= nil, "review -> verify")

  assert_eq(ap.mark_ready({ root = tmp_proj }), true, "verify mark_ready")
  assert_true(ap.approve({ root = tmp_proj }) ~= nil, "verify -> done")
  assert_eq(ap.current(tmp_proj).status, "done", "workflow completed")

  -- Terminal done state MUST reject run_stage, resume, and approve
  assert_eq(ap.run_stage("plan", { root = tmp_proj }), false, "done workflow MUST reject run_stage")
  assert_eq(ap.resume({ root = tmp_proj }), nil, "done workflow MUST reject resume")
  assert_eq(ap.approve({ root = tmp_proj }), nil, "done workflow MUST reject approve")

  ab.spawn = orig_spawn
  runtime.available_profiles = orig_avail

  -- 3. Visual status panel reuses existing buffer instead of duplicating
  local ui_buf1 = ap.status_panel(tmp_proj)
  local ui_buf2 = ap.status_panel(tmp_proj)
  assert_eq(ui_buf1, ui_buf2, "status_panel reuses existing buffer")

  -- 4. Safe skill sync: does NOT silently overwrite user-modified SKILL.md
  local sync1 = skills.sync({ target_dirs = { tmp_skills } })
  assert_eq(sync1.copied, 4, "initial sync copies 4 skills")

  local custom_skill = tmp_skills .. "/agent-powers-plan/SKILL.md"
  vim.fn.writefile({ "# My custom user skill" }, custom_skill)

  local sync2 = skills.sync({ target_dirs = { tmp_skills } })
  assert_eq(#sync2.conflicts, 1, "modified skill reported as conflict instead of overwritten")
  assert_eq(vim.fn.readfile(custom_skill)[1], "# My custom user skill", "user modification preserved")

  local sync3 = skills.sync({ target_dirs = { tmp_skills }, force = true })
  assert_eq(sync3.copied, 1, "force sync updates conflicting skill")
  assert_eq(#sync3.backed_up, 1, "force sync creates backup before overwriting")

  -- 5. Healthcheck runs cleanly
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
