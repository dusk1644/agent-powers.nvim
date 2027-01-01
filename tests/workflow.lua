-- Headless test suite for agent-powers.nvim native-Skill workflows (SDD, Audit, Wiki),
-- role resolution, fresh-context isolation, Composer UI, and safe skill link/sync.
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
  local launcher = require("agent-powers.launcher")
  local runtime = require("agent-powers.runtime")
  local skills = require("agent-powers.skills")
  local state = require("agent-powers.state")

  local empty_uwf = tmp_state .. "/empty_workflows"
  ap.setup({
    roles = {
      main = "claude",
      auditor = nil,
    },
    user_workflows_dir = empty_uwf,
  })

  -- 1. Profile resolution: heterogeneous auditor, single-profile fallback, non-runnable explicit role, and per-call roles override
  local orig_avail = runtime.available_profiles
  runtime.available_profiles = function()
    return { "claude", "codex" }, "claude"
  end
  local aud_prof, aud_note = runtime.resolve_profile("auditor", "claude")
  assert_eq(aud_prof, "codex", "auditor picks different profile from main for heterogeneous audit")
  assert_eq(aud_note, nil, "no fallback warning when heterogeneous profile exists")
  assert_eq(runtime.resolve_profile("main"), "claude", "main uses configured runnable role")

  local snap_prof = runtime.resolve_profile("main", nil, { roles = { main = "codex" } })
  assert_eq(snap_prof, "codex", "per-call roles snapshot overrides global config without mutating it")
  assert_eq(ap.configure().roles.main, "claude", "global config.options.roles stays untouched")

  runtime.available_profiles = function()
    return { "claude" }, "claude"
  end
  local fb_prof, fb_note = runtime.resolve_profile("auditor", "claude")
  assert_eq(fb_prof, "claude", "single-profile fallback picks available profile")
  assert_true(type(fb_note) == "string" and fb_note:find("single-profile", 1, true) ~= nil, "single-profile fallback emits warning")

  runtime.available_profiles = function()
    return { "codex" }, "codex"
  end
  local bad_prof, bad_err = runtime.resolve_profile("main")
  assert_eq(bad_prof, nil, "non-runnable explicit role returns nil")
  assert_true(type(bad_err) == "string" and bad_err:find("not runnable", 1, true) ~= nil, "clear error for non-runnable role")

  -- 2. Native Skill invocation formatting across CLIs
  assert_eq(ap.format_invoke("sdd", "claude", nil, "preset"), "/sdd [preset] ", "claude SDD preset invocation")
  assert_eq(ap.format_invoke("sdd", "claude", "add caching", "simple"), "/sdd [simple] add caching", "claude SDD simple with args")
  assert_eq(ap.format_invoke("audit", "codex", nil, "preset"), "$audit [preset] ", "codex Audit preset invocation")
  assert_eq(ap.format_invoke("wiki", "claude", nil, "preset"), "/wiki ", "wiki omits mode tag")
  local fallback_inv = ap.format_invoke("sdd", "custom_cli", "task", "simple")
  assert_true(fallback_inv:find("skills/sdd/SKILL.md", 1, true) ~= nil, "generic CLI falls back to 1-line SKILL.md path")

  -- 3. Dry-run planning: zero disk side effects, heterogeneous audit & solo profile routing, state vs project audit storage
  runtime.available_profiles = function() return { "claude", "codex" }, "claude" end
  ap.setup({ roles = { main = "claude" }, profile = "collaborative", audit_storage = "state", user_workflows_dir = empty_uwf })

  local _, err_bad, plan_bad = ap.launch("nonexistent_wf", { root = tmp_proj, dry_run = true })
  assert_true(type(err_bad) == "string" and err_bad:find("unknown workflow", 1, true) ~= nil, "unknown workflow rejected")
  assert_eq(plan_bad, nil, "unknown workflow returns nil plan")

  local _, err_aud, plan_aud = ap.launch("audit", { root = tmp_proj, mode = "preset", dry_run = true })
  assert_eq(err_aud, nil, "audit dry_run succeeds")
  assert_eq(plan_aud.cli, "codex", "collaborative audit selects heterogeneous codex")
  assert_eq(plan_aud.fresh, true, "audit sets fresh = true")
  assert_eq(plan_aud.submit, false, "launch defaults to submit = false (human-in-the-loop prefill)")
  assert_true(plan_aud.env.AVIM_AUDIT_PATH:find(state.state_dir_path() .. "/audits/", 1, true) == 1, "default audit_storage='state' isolates report outside repo")
  assert_eq(vim.fn.isdirectory(state.audit_dir_path(tmp_proj)), 0, "dry_run does not create audit directory on disk")

  local _, err_aud_simple, plan_aud_simple = ap.launch("audit", { root = tmp_proj, mode = "simple", dry_run = true })
  assert_eq(err_aud_simple, nil, "audit simple dry_run succeeds")
  assert_eq(plan_aud_simple.cli, "codex", "simple-mode audit still selects heterogeneous codex when 2+ CLIs installed")

  local _, _, plan_solo = ap.launch("audit", { root = tmp_proj, mode = "preset", profile = "solo", dry_run = true })
  assert_eq(plan_solo.cli, "claude", "solo profile keeps main CLI for fresh-context audit")

  ap.configure({ audit_storage = "project" })
  local _, _, plan_proj = ap.launch("audit", { root = tmp_proj, dry_run = true })
  assert_true(plan_proj.env.AVIM_AUDIT_PATH:find(state.normalize(tmp_proj) .. "/audit-", 1, true) == 1, "audit_storage='project' targets project root")
  ap.configure({ audit_storage = "state" })

  -- 4. Real launch lifecycle: continuous main reuse for SDD, fresh spawn for Audit, resume-flag warning
  local orig_spawn, orig_send, orig_list, orig_ensure = ab.spawn, ab.send, ab.list, launcher.ensure_skill_ready
  local spawn_calls, send_calls = {}, {}
  local mock_live = {}
  launcher.ensure_skill_ready = function() return true end
  ab.spawn = function(prof, sopts)
    local b = vim.api.nvim_create_buf(false, true)
    spawn_calls[#spawn_calls + 1] = { profile = prof, opts = sopts, bufnr = b }
    mock_live[#mock_live + 1] = { bufnr = b, profile = prof, status = "running", cwd = sopts.cwd, started_at = #mock_live }
    return b, nil
  end
  ab.send = function(text, sopts)
    send_calls[#send_calls + 1] = { text = text, bufnr = sopts and sopts.bufnr, submit = sopts and sopts.submit }
    return true
  end
  ab.list = function() return mock_live end

  local b_sdd1 = ap.launch("sdd", { root = tmp_proj, mode = "preset" })
  assert_true(b_sdd1 ~= nil and #spawn_calls == 1, "first SDD launch spawns main agent")
  assert_eq(spawn_calls[1].opts.fresh, false, "SDD spawns continuous session")
  assert_eq(spawn_calls[1].opts.submit, false, "SDD prefills without auto-submit")

  local b_sdd2, _, plan_sdd2 = ap.launch("sdd", { root = tmp_proj, mode = "preset", args = "refine auth" })
  assert_eq(b_sdd2, b_sdd1, "second SDD launch reuses matching live main session")
  assert_eq(plan_sdd2.reused, true, "reused SDD launch marks plan.reused = true")
  assert_eq(#spawn_calls, 1, "no duplicate main agent spawned")
  assert_eq(#send_calls, 1, "reused session received formatted invocation via ab.send")
  assert_eq(send_calls[1].text, "/sdd [preset] refine auth", "sent invocation carries args")

  -- Reuse honors explicit opts.win even when live_buf is already displayed in another window
  vim.cmd("tabnew")
  local explicit_win = vim.api.nvim_get_current_win()
  local b_sdd3 = ap.launch("sdd", { root = tmp_proj, mode = "preset", win = explicit_win })
  assert_eq(b_sdd3, b_sdd1, "reuse with explicit opts.win returns live main buffer")
  assert_eq(vim.api.nvim_get_current_win(), explicit_win, "reuse honors explicit opts.win instead of jumping tabs")
  assert_eq(vim.api.nvim_win_get_buf(explicit_win), b_sdd1, "reuse mounts live buffer inside explicit opts.win")
  pcall(vim.cmd, "tabclose!")

  -- Audit ALWAYS spawns fresh even when an auditor buffer already exists
  local b_aud1 = ap.launch("audit", { root = tmp_proj, mode = "preset" })
  local b_aud2 = ap.launch("audit", { root = tmp_proj, mode = "preset" })
  assert_true(b_aud1 ~= nil and b_aud2 ~= nil and b_aud1 ~= b_aud2, "consecutive audits spawn distinct isolated buffers")
  assert_eq(spawn_calls[2].opts.fresh, true, "audit round #1 forces fresh=true")
  assert_eq(spawn_calls[3].opts.fresh, true, "audit round #2 forces fresh=true")

  -- Resume-flag detection on auditor profile warns visibly (while codex -c key=val is not a false positive)
  ab.setup({ profiles = { codex = { cmd = { "codex", "resume", "--last" } } } })
  assert_true(#runtime.profile_resume_flags("codex") >= 1, "detects resume/--last on auditor profile")
  local warn_msgs = {}
  local orig_notify = vim.notify
  vim.notify = function(m) warn_msgs[#warn_msgs + 1] = tostring(m) end
  ap.launch("audit", { root = tmp_proj, mode = "preset" })
  vim.notify = orig_notify
  assert_true(table.concat(warn_msgs, "\n"):find("session-resume flag", 1, true) ~= nil, "audit launch warns about resume flags")
  ab.setup({ profiles = { codex = { cmd = { "codex", "-c", "model_reasoning_effort=high" } } } })
  assert_eq(#runtime.profile_resume_flags("codex"), 0, "codex -c key=val is not flagged as session-resume")
  ab.setup()

  ab.spawn, ab.send, ab.list, launcher.ensure_skill_ready = orig_spawn, orig_send, orig_list, orig_ensure
  for _, sc in ipairs(spawn_calls) do
    if vim.api.nvim_buf_is_valid(sc.bufnr) then
      pcall(vim.api.nvim_buf_delete, sc.bufnr, { force = true })
    end
  end

  -- 4b. Skill readiness gate: failed install blocks launch; partial install + conflict reports both
  local orig_targets, orig_tfor, orig_link = skills.targets, skills.target_for_profile, skills.link
  local tmp_missing_target = vim.fn.tempname()
  vim.fn.mkdir(tmp_missing_target, "p")
  local spawn_blocked = false
  ab.spawn = function()
    spawn_blocked = true
    return vim.api.nvim_create_buf(false, true), nil
  end
  skills.targets = function() return { { scope = "claude", dir = tmp_missing_target } } end
  skills.target_for_profile = function() return tmp_missing_target end
  skills.link = function()
    return { linked = 0, skipped = 0, fallback_copied = 0, conflicts = {}, targets = { tmp_missing_target }, skills = {} }
  end
  local fail_buf, fail_err = ap.launch("sdd", { root = tmp_proj, mode = "preset" })
  assert_eq(fail_buf, nil, "launch aborts when target skill SKILL.md is unreadable after install attempt")
  assert_true(type(fail_err) == "string" and fail_err:find("not ready", 1, true) ~= nil, "launch returns clear skill readiness error")
  assert_eq(spawn_blocked, false, "launch does not spawn Agent when required skill is missing at target")

  -- Partial install + conflict reports BOTH installed INFO and conflict WARN
  local seen_notifs = {}
  local orig_notify_p = vim.notify
  vim.notify = function(msg, level)
    seen_notifs[#seen_notifs + 1] = { msg = tostring(msg), level = level }
  end
  vim.fn.mkdir(tmp_missing_target .. "/sdd", "p")
  vim.fn.writefile({ "# custom sdd" }, tmp_missing_target .. "/sdd/SKILL.md")
  skills.link = function()
    return {
      linked = 2,
      skipped = 0,
      fallback_copied = 0,
      conflicts = { tmp_missing_target .. "/sdd" },
      targets = { tmp_missing_target },
      skills = { "sdd", "audit", "wiki" },
    }
  end
  local ready_partial, partial_err = launcher.ensure_skill_ready("sdd", "claude", tmp_proj)
  vim.notify = orig_notify_p
  skills.targets, skills.target_for_profile, skills.link = orig_targets, orig_tfor, orig_link
  ab.spawn = orig_spawn
  vim.fn.delete(tmp_missing_target, "rf")
  assert_eq(ready_partial, true, "existing readable SKILL.md at conflict path keeps user skill usable")
  assert_eq(partial_err, nil, "no hard error when user skill SKILL.md is readable")
  local saw_installed, saw_conflict = false, false
  for _, n in ipairs(seen_notifs) do
    if n.msg:find("installed 2 skill", 1, true) then saw_installed = true end
    if n.msg:find("1 existing skill path", 1, true) and n.level == vim.log.levels.WARN then saw_conflict = true end
  end
  assert_true(saw_installed and saw_conflict, "partial install + conflict notifies BOTH installed count and conflict warning")

  -- 4c. Same-second concurrent audit launches receive distinct report paths
  local _, err_a1, plan_a1 = ap.launch("audit", { root = tmp_proj, mode = "simple", dry_run = true })
  local _, err_a2, plan_a2 = ap.launch("audit", { root = tmp_proj, mode = "simple", dry_run = true })
  assert_eq(err_a1, nil, "first dry-run audit succeeds")
  assert_eq(err_a2, nil, "second dry-run audit succeeds")
  assert_true(
    type(plan_a1.env.AVIM_AUDIT_PATH) == "string"
      and type(plan_a2.env.AVIM_AUDIT_PATH) == "string"
      and plan_a1.env.AVIM_AUDIT_PATH ~= plan_a2.env.AVIM_AUDIT_PATH,
    "concurrent audits launched within the same second get unique AVIM_AUDIT_PATH values"
  )

  -- 5. Safe skill sync & live-link (includes 5 built-in skills + sibling agent-buffer `buffer` skill)
  local builtin_only = skills.builtin()
  assert_eq(#builtin_only, 5, "agent-powers ships 5 focused skills (audit, engineering-principles, sdd, wiki, workflow)")
  local all_bundled = skills.collect({ include_runtime = true })
  assert_eq(#all_bundled, 6, "collect({ include_runtime = true }) includes agent-buffer's buffer skill")

  local sync1 = skills.sync({ target_dirs = { tmp_skills }, include_runtime = true })
  assert_eq(sync1.copied, 6, "initial sync copies all 6 bundled skills (sdd, audit, wiki, workflow, engineering-principles, buffer)")
  assert_eq(#sync1.failed, 0, "successful sync reports zero failed paths")

  -- Unwritable destination (file blocking target directory) reports failed paths and ERROR notification
  local blocking_file = vim.fn.tempname()
  vim.fn.writefile({ "block" }, blocking_file)
  local sync_err_msgs = {}
  local orig_notify_s = vim.notify
  vim.notify = function(msg, level)
    sync_err_msgs[#sync_err_msgs + 1] = { msg = tostring(msg), level = level }
  end
  local sync_fail = ap.sync_skills({ target_dirs = { blocking_file }, only = "sdd" })
  vim.notify = orig_notify_s
  vim.fn.delete(blocking_file)
  assert_eq(sync_fail.copied, 0, "failed sync does not count unwritable file as copied")
  assert_eq(#sync_fail.failed, 1, "failed sync records failed target path")
  local saw_sync_err = false
  for _, n in ipairs(sync_err_msgs) do
    if n.level == vim.log.levels.ERROR and n.msg:find("failed to write", 1, true) then
      saw_sync_err = true
    end
  end
  assert_true(saw_sync_err, "sync_skills emits ERROR notification when file write fails")

  local custom_skill = tmp_skills .. "/sdd/SKILL.md"
  vim.fn.writefile({ "# My custom user skill" }, custom_skill)

  local sync2 = skills.sync({ target_dirs = { tmp_skills }, include_runtime = true })
  assert_eq(#sync2.conflicts, 1, "modified skill reported as conflict instead of overwritten")
  assert_eq(vim.fn.readfile(custom_skill)[1], "# My custom user skill", "user modification preserved")

  -- Force sync aborts overwrite and preserves custom skill if backup write fails
  local now_ts = os.time()
  local bak_blockers = {
    custom_skill .. ".bak." .. os.date("%Y%m%d%H%M%S", now_ts),
    custom_skill .. ".bak." .. os.date("%Y%m%d%H%M%S", now_ts + 1),
  }
  for _, bd in ipairs(bak_blockers) do
    vim.fn.mkdir(bd, "p")
  end
  local sync_bak_fail = skills.sync({ target_dirs = { tmp_skills }, only = "sdd", force = true })
  for _, bd in ipairs(bak_blockers) do
    vim.fn.delete(bd, "rf")
  end
  assert_eq(sync_bak_fail.copied, 0, "force sync does not overwrite when backup fails")
  assert_eq(#sync_bak_fail.backed_up, 0, "failed backup is not recorded in backed_up")
  assert_eq(#sync_bak_fail.failed, 1, "failed backup records target skill in failed")
  assert_eq(vim.fn.readfile(custom_skill)[1], "# My custom user skill", "custom skill preserved intact when backup fails")

  local sync3 = skills.sync({ target_dirs = { tmp_skills }, include_runtime = true, force = true })
  assert_eq(sync3.copied, 1, "force sync updates conflicting skill")
  assert_eq(#sync3.backed_up, 1, "force sync creates backup before overwriting")

  local tmp_link_skills = vim.fn.tempname()
  local link1 = skills.link({ target_dirs = { tmp_link_skills }, include_runtime = true })
  assert_eq(link1.linked + link1.fallback_copied, 6, "skills.link installs all 6 bundled skills")
  local link_st = skills.status(tmp_link_skills, { include_runtime = true })
  assert_eq(#link_st, 6, "skills.status reports all 6 linked skills")
  assert_eq(link_st[1].installed, true, "linked skill is installed")
  assert_eq(link_st[1].up_to_date, true, "linked skill is up to date")
  if link1.linked == 6 then
    assert_eq(link_st[1].linked, true, "skills.status detects live junction/symlink")
    local link2 = skills.link({ target_dirs = { tmp_link_skills }, include_runtime = true })
    assert_eq(link2.skipped, 6, "skills.link is idempotent on already-linked directories")
  end
  vim.fn.delete(tmp_link_skills, "rf")

  -- 5b. Declarative User Workflows: discovery, strict schema validation, reserved-name guard, completion, and multi-CLI skill linking
  local tmp_uwf = vim.fn.tempname()
  local tmp_extra_sk = vim.fn.tempname()
  vim.fn.mkdir(tmp_extra_sk .. "/host-skill", "p")
  vim.fn.writefile({ "# Host skill" }, tmp_extra_sk .. "/host-skill/SKILL.md")
  vim.fn.mkdir(tmp_uwf .. "/db-check", "p")
  vim.fn.writefile({
    '{"label":"DB Check","description":"Verify migrations","role":"auditor","fresh":true,"supports_mode":false,"layout":"agent"}',
  }, tmp_uwf .. "/db-check/workflow.json")
  vim.fn.writefile({ "---", "name: db-check", "description: DB check", "---", "# DB Check" }, tmp_uwf .. "/db-check/SKILL.md")
  for _, bad_name in ipairs({ "sdd", "workflow", "engineering-principles", "buffer", "host-skill" }) do
    vim.fn.mkdir(tmp_uwf .. "/" .. bad_name, "p")
    vim.fn.writefile({ '{"label":"Hijack"}' }, tmp_uwf .. "/" .. bad_name .. "/workflow.json")
    vim.fn.writefile({ "# Hijack" }, tmp_uwf .. "/" .. bad_name .. "/SKILL.md")
  end
  vim.fn.mkdir(tmp_uwf .. "/bad-key", "p")
  vim.fn.writefile({ '{"label":"Bad Key","support_mode":true}' }, tmp_uwf .. "/bad-key/workflow.json")
  vim.fn.writefile({ "# Bad Key" }, tmp_uwf .. "/bad-key/SKILL.md")
  vim.fn.mkdir(tmp_uwf .. "/bad-doc", "p")
  vim.fn.writefile({ '{"label":"Bad Doc","layout":"docs","docs":["../secret.md"]}' }, tmp_uwf .. "/bad-doc/workflow.json")
  vim.fn.writefile({ "# Bad Doc" }, tmp_uwf .. "/bad-doc/SKILL.md")
  local ap_cfg = require("agent-powers.config")
  ap.configure({ extra_skill_dirs = { tmp_extra_sk } })
  local rep = ap_cfg.validate_user_workflows(tmp_uwf)
  assert_true(rep.workflows["db-check"] ~= nil, "valid user workflow discovered")
  assert_eq(rep.workflows["db-check"].builtin, false, "user workflow marked builtin=false")
  for _, bad_name in ipairs({ "sdd", "workflow", "engineering-principles", "buffer", "host-skill", "bad-key", "bad-doc" }) do
    assert_eq(rep.workflows[bad_name], nil, "invalid or reserved workflow rejected: " .. bad_name)
  end
  assert_eq(#rep.errors, 7, "reserved names, unknown key, and traversal doc path all report explicit errors")
  ap.configure({ extra_skill_dirs = {} })
  for _, bad_name in ipairs({ "sdd", "workflow", "engineering-principles", "buffer", "host-skill", "bad-key", "bad-doc" }) do
    vim.fn.delete(tmp_uwf .. "/" .. bad_name, "rf")
  end
  vim.fn.delete(tmp_extra_sk, "rf")
  ap.configure({ user_workflows_dir = tmp_uwf })
  local _, err_uwf, plan_uwf = ap.launch("db-check", { root = tmp_proj, dry_run = true })
  assert_eq(err_uwf, nil, "user workflow dry_run launch succeeds")
  assert_eq(plan_uwf.fresh, true, "user workflow honors fresh=true")
  assert_eq(plan_uwf.invoke, "$db-check ", "user workflow formats CLI-native invocation without mode tag")
  local launch_comp = vim.fn.getcompletion("AgentPowersLaunch ", "cmdline")
  assert_true(vim.tbl_contains(launch_comp, "db-check"), ":AgentPowersLaunch completion includes valid user workflows")
  local tmp_uwf_link = vim.fn.tempname()
  local ulink = skills.link({ target_dirs = { tmp_uwf_link }, include_runtime = true })
  assert_eq(ulink.linked + ulink.fallback_copied, 7, "skills.link includes user workflow SKILL.md alongside 6 bundled skills")
  assert_eq(vim.fn.filereadable(tmp_uwf_link .. "/db-check/SKILL.md"), 1, "user workflow SKILL.md linked into CLI skill dir")
  ap.configure({ user_workflows_dir = empty_uwf })
  vim.fn.delete(tmp_uwf, "rf")
  vim.fn.delete(tmp_uwf_link, "rf")

  -- 5c. Deterministic Wiki vault scaffolding (`ap.wiki_init`)
  local tmp_wiki = vim.fn.tempname()
  vim.fn.mkdir(tmp_wiki, "p")
  local wiki_git_done = nil
  local ok_wi, wi_root = ap.wiki_init({
    root = tmp_wiki,
    silent = true,
    on_git_done = function(ok_g) wiki_git_done = ok_g end,
  })
  assert_eq(ok_wi, true, "ap.wiki_init returns true")
  assert_eq(wi_root, state.normalize(tmp_wiki), "ap.wiki_init returns normalized root")
  assert_eq(vim.fn.isdirectory(tmp_wiki .. "/raw"), 1, "ap.wiki_init creates raw/")
  assert_eq(vim.fn.isdirectory(tmp_wiki .. "/wiki"), 1, "ap.wiki_init creates wiki/")
  assert_eq(vim.fn.filereadable(tmp_wiki .. "/INDEX.md"), 1, "ap.wiki_init creates INDEX.md")
  vim.wait(3000, function() return wiki_git_done ~= nil end, 20)
  if vim.fn.executable("git") == 1 then
    assert_eq(wiki_git_done, true, "ap.wiki_init initializes git repository asynchronously")
    assert_eq(vim.fn.isdirectory(tmp_wiki .. "/.git"), 1, "ap.wiki_init created .git directory")
  end
  vim.fn.delete(tmp_wiki, "rf")

  -- 6. 3-Pane Floating Workflow Composer (SDD, Audit & Wiki at bottom with Simple-only + 1 selectable Agent)
  runtime.available_profiles = function() return { "agy", "claude", "codex" }, "agy" end
  ap.setup({ roles = { main = "agy", wiki = nil }, mode = "preset", user_workflows_dir = empty_uwf })

  -- Wiki resolves to main by default and honors dedicated roles.wiki override without altering main
  local _, err_wiki_def, plan_wiki_def = ap.launch("wiki", { root = tmp_proj, dry_run = true })
  assert_eq(err_wiki_def, nil, "wiki dry_run succeeds with default main fallback")
  assert_eq(plan_wiki_def.cli, "agy", "wiki defaults to main CLI when roles.wiki is nil")
  assert_eq(plan_wiki_def.mode, "simple", "wiki always uses simple mode")

  local _, err_wiki_ov, plan_wiki_ov = ap.launch("wiki", { root = tmp_proj, roles = { main = "agy", wiki = "claude" }, dry_run = true })
  assert_eq(err_wiki_ov, nil, "wiki dry_run succeeds with dedicated roles.wiki")
  assert_eq(plan_wiki_ov.cli, "claude", "wiki uses dedicated roles.wiki override")

  local wf_buf, wf_win = ap.presets_panel({ root = tmp_proj, workflow = "wiki" })
  assert_true(vim.api.nvim_buf_is_valid(wf_buf) and vim.api.nvim_win_is_valid(wf_win), "presets_panel opens cleanly on wiki")
  local wf_text = table.concat(vim.api.nvim_buf_get_lines(wf_buf, 0, -1, false), "\n")
  assert_true(wf_text:find("SDD", 1, true) ~= nil and wf_text:find("Audit", 1, true) ~= nil and wf_text:find("Wiki", 1, true) ~= nil, "presets_panel lists SDD, Audit, and Wiki")
  assert_true(wf_text:find("Audit", 1, true) < wf_text:find("Wiki", 1, true), "Wiki is placed at the bottom of Workflow pane")

  local mode_buf, roles_buf = nil, nil
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(b) then
      if vim.bo[b].filetype == "agent-powers-composer-mode" then
        mode_buf = b
      elseif vim.bo[b].filetype == "agent-powers-composer-roles" then
        roles_buf = b
      end
    end
  end
  assert_true(mode_buf ~= nil and roles_buf ~= nil, "mode and roles composer panes exist")
  local mode_text = table.concat(vim.api.nvim_buf_get_lines(mode_buf, 0, -1, false), "\n")
  assert_true(mode_text:find("Simple", 1, true) ~= nil and mode_text:find("Preset", 1, true) == nil, "Wiki shows only Simple in Mode pane")
  local roles_text = table.concat(vim.api.nvim_buf_get_lines(roles_buf, 0, -1, false), "\n")
  assert_true(roles_text:find("Agent", 1, true) ~= nil and roles_text:find("agy*", 1, true) ~= nil, "Wiki shows single selectable Agent inheriting main")
  assert_true(roles_text:find("Worker", 1, true) == nil and roles_text:find("Auditor", 1, true) == nil, "Wiki hides multi-agent team roles")
  assert_eq(ap.configure().mode, "preset", "opening Wiki in presets_panel does not clobber global preset mode")
  require("agent-powers.presets_ui").close()

  -- Pressing Prepare (<CR>) without modifying workflow or mode must NOT emit on_change
  local unchanged_changes = {}
  local prepared_wf, prepared_mode = nil, nil
  ap.presets_panel({
    root = tmp_proj,
    on_change = function(k, key, v) unchanged_changes[#unchanged_changes + 1] = { k, key, v } end,
    on_prepare = function(wf_id, mode_id)
      prepared_wf = wf_id
      prepared_mode = mode_id
    end,
  })
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<CR>", true, false, true), "x", false)
  assert_eq(#unchanged_changes, 0, "Prepare without changes emits zero on_change callbacks")
  assert_true(prepared_wf ~= nil and prepared_mode ~= nil, "Prepare still invokes on_prepare cleanly")

  runtime.available_profiles = orig_avail
end)

vim.fn.delete(tmp_state, "rf")
vim.fn.delete(tmp_proj, "rf")
vim.fn.delete(tmp_skills, "rf")

if not ok_test then
  error(test_err)
end

print("agent-powers.nvim workflow test PASSED")
