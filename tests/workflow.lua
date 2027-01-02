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

  -- 2. Native Skill invocation formatting across CLIs (data-driven via profile.skill_prefix, defaulting to "/")
  assert_eq(ap.format_invoke("sdd", "claude", nil, "preset"), "/sdd [preset] ", "claude SDD preset invocation")
  assert_eq(ap.format_invoke("sdd", "claude", "add caching", "simple"), "/sdd [simple] add caching", "claude SDD simple with args")
  assert_eq(ap.format_invoke("audit", "codex", nil, "preset"), "$audit [preset] ", "codex Audit preset invocation")
  assert_eq(ap.format_invoke("sdd", "pi", nil, "preset"), "/skill:sdd [preset] ", "pi reads /skill: prefix from agent-buffer profile")
  assert_eq(ap.format_invoke("sdd", "copilot", nil, "preset"), "/sdd [preset] ", "copilot reads / prefix from agent-buffer profile")
  assert_eq(ap.format_invoke("wiki", "claude", nil, "preset"), "/wiki ", "wiki omits mode tag")
  assert_eq(ap.format_invoke("sdd", "custom_cli", "task", "simple"), "/sdd [simple] task", "unknown custom CLI defaults to standard '/' skill invocation")
  ab.ensure_profile("at_cli", { cmd = { "at-cli" }, skill_prefix = "@" })
  assert_eq(ap.format_invoke("sdd", "at_cli", "task", "simple"), "@sdd [simple] task", "custom CLI profile.skill_prefix is honored automatically")
  ab.remove_profile("at_cli")
  ap.configure({ skill_prefixes = { legacy_cli = false } })
  local fallback_inv = ap.format_invoke("sdd", "legacy_cli", "task", "simple")
  assert_true(fallback_inv:find("skills/sdd/SKILL.md", 1, true) ~= nil, "explicit skill_prefix = false falls back to 1-line SKILL.md path")
  ap.configure({ skill_prefixes = { legacy_cli = vim.NIL } })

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

  -- 6b. Data-driven profile.skill_dir targeting for custom CLIs
  local custom_skill_dir = state.normalize(tmp_skills .. "/mycli/skills")
  ab.ensure_profile("mycli", { cmd = { "mycli" }, skill_dir = custom_skill_dir, skill_prefix = "/" })
  assert_eq(skills.target_for_profile("mycli"), custom_skill_dir, "target_for_profile reads profile.skill_dir")
  runtime.available_profiles = function() return { "mycli" }, "mycli" end
  local det_custom = skills.targets("detected")
  local saw_mycli_dir = false
  for _, t in ipairs(det_custom) do
    if state.path_key(t.dir) == state.path_key(custom_skill_dir) then
      saw_mycli_dir = true
    end
  end
  assert_true(saw_mycli_dir, "targets('detected') includes custom profile.skill_dir automatically")
  ab.remove_profile("mycli")

  -- 6c. 1-to-1 per-Agent Dialog Watch (ap.watch / ap.unwatch / ap.watch_status / :AgentPowersWatch)
  do
    runtime.available_profiles = function() return { "agy", "claude", "codex" }, "claude" end
    ap.setup({
      roles = { main = "claude" },
      watch = { watcher = nil, policy = "auto" },
      user_workflows_dir = empty_uwf,
    })

    local w_spawns = {}
    local w_kills = {}
    local orig_ab_spawn = ab.spawn
    local orig_ab_status = ab.status
    local orig_ab_kill = ab.kill
    local orig_ab_list = ab.list
    local orig_ensure_watch_skill = launcher.ensure_skill_ready
    launcher.ensure_skill_ready = function() return true end

    local target_a = vim.api.nvim_create_buf(true, true)
    local target_b = vim.api.nvim_create_buf(true, true)
    local running_set = {
      [target_a] = { bufnr = target_a, profile = "claude", status = "running", cwd = tmp_proj },
      [target_b] = { bufnr = target_b, profile = "agy", status = "running", cwd = tmp_proj },
    }
    ab.spawn = function(prof, sopts)
      local b = vim.api.nvim_create_buf(sopts.visible == true, true)
      w_spawns[#w_spawns + 1] = { profile = prof, opts = vim.deepcopy(sopts), bufnr = b }
      running_set[b] = { bufnr = b, profile = prof, status = "running", cwd = sopts.cwd }
      return b, nil
    end
    ab.status = function(b)
      return running_set[b]
    end
    ab.list = function()
      local out = {}
      for _, info in pairs(running_set) do
        out[#out + 1] = info
      end
      return out
    end
    ab.kill = function(kopts)
      local b = kopts and kopts.bufnr or nil
      if b then
        w_kills[#w_kills + 1] = b
        running_set[b] = nil
      end
      return true
    end

    -- Rejects invalid policy and non-running buffer
    local bad_ok, bad_pol_err = ap.watch(target_a, { policy = "yolo" })
    assert_eq(bad_ok, false, "watch rejects invalid policy")
    assert_true(type(bad_pol_err) == "string" and bad_pol_err:find("invalid watch policy", 1, true) ~= nil, "clear invalid policy error")

    local ghost_buf = vim.api.nvim_create_buf(true, true)
    local ghost_ok, ghost_err = ap.watch(ghost_buf, { policy = "auto" })
    assert_eq(ghost_ok, false, "watch rejects non-running target buffer")
    assert_true(type(ghost_err) == "string" and ghost_err:find("not a running Agent", 1, true) ~= nil, "clear non-running target error")
    pcall(vim.api.nvim_buf_delete, ghost_buf, { force = true })

    -- Starts 1-to-1 Watcher for target_a with heterogeneous CLI and single-target wait prompt
    local watch_events = {}
    local ev_au = vim.api.nvim_create_autocmd("User", {
      pattern = "AgentPowersWatchChanged",
      callback = function(ev)
        watch_events[#watch_events + 1] = ev.data
      end,
    })

    local ok_wa, err_wa, rec_wa = ap.watch(target_a, { policy = "auto" })
    assert_eq(ok_wa, true, "ap.watch starts cleanly on target_a")
    assert_eq(err_wa, nil, "ap.watch returns nil error")
    assert_true(rec_wa.watcher ~= "claude", "watch auto-picks heterogeneous CLI distinct from target_a")
    assert_eq(rec_wa.policy, "auto", "watch records chosen policy")
    assert_eq(rec_wa.target_buf, target_a, "watch binds to target_a")
    assert_eq(#w_spawns, 1, "spawns exactly one hidden Watcher")
    assert_eq(w_spawns[1].opts.visible, false, "Watcher is hidden (buflisted = false)")
    assert_eq(w_spawns[1].opts.fresh, true, "Watcher uses fresh session")
    assert_eq(w_spawns[1].opts.submit, true, "Watcher submits watch prompt immediately")
    assert_true(w_spawns[1].opts.prompt:find('wait "claude@' .. target_a .. '" --stop-on-dialog', 1, true) ~= nil, "Watcher prompt binds strictly to target_a via single-target wait")
    assert_true(w_spawns[1].opts.prompt:find("wait --all", 1, true) == nil, "Watcher prompt never uses project-wide wait --all")
    assert_eq(vim.b[rec_wa.bufnr].agent_powers_role, "watcher", "Watcher marks agent_powers_role = watcher")
    assert_eq(vim.b[rec_wa.bufnr].agent_powers_watch_target, target_a, "Watcher records agent_powers_watch_target")
    vim.api.nvim_set_current_buf(target_a)
    assert_eq(ap.watch_status().bufnr, rec_wa.bufnr, "ap.watch_status() defaults to current buffer")
    assert_eq(ap.is_watcher(rec_wa.bufnr), true, "ap.is_watcher identifies managed Watcher buffer")
    assert_eq(ap.is_watcher(target_a), false, "ap.is_watcher returns false for normal Agent buffer")
    assert_eq(ap.watch_count(), 1, "watch_count reports 1")
    assert_eq(ap.watch_status(target_a).bufnr, rec_wa.bufnr, "watch_status finds target_a Watcher")
    assert_eq(ap.watch_status(target_b), nil, "target_b remains unwatched (1-to-1 isolation)")

    -- Cannot watch a Watcher itself
    local self_ok, self_err = ap.watch(rec_wa.bufnr, { policy = "auto" })
    assert_eq(self_ok, false, "refuses to watch a background Watcher buffer")
    assert_true(type(self_err) == "string" and self_err:find("Watcher", 1, true) ~= nil, "clear self-watch error")

    -- Second independent Watcher on target_b with allow_all policy coexists cleanly
    local ok_wb, err_wb, rec_wb = ap.watch(target_b, { policy = "allow_all" })
    assert_eq(ok_wb, true, "ap.watch starts independent Watcher on target_b")
    assert_eq(err_wb, nil, "target_b watch returns nil error")
    assert_eq(rec_wb.policy, "allow_all", "target_b uses allow_all policy")
    assert_eq(ap.watch_count(), 2, "watch_count reports 2 independent Watchers")

    -- Re-watching target_a with same policy is idempotent; changing policy replaces Watcher cleanly
    local spawns_before_idem = #w_spawns
    local ok_idem, _, rec_idem = ap.watch(target_a, { policy = "auto" })
    assert_eq(ok_idem, true, "idempotent watch returns true")
    assert_eq(#w_spawns, spawns_before_idem, "idempotent watch spawns no duplicate Watcher")
    assert_eq(rec_idem.bufnr, rec_wa.bufnr, "idempotent watch preserves existing Watcher")

    -- Switching policy with invalid watcher keeps existing active Watcher alive
    w_kills = {}
    local ok_bad_swap, bad_swap_err = ap.watch(target_a, { policy = "allow_all", watcher = "nonexistent_cli", silent = true })
    assert_eq(ok_bad_swap, false, "invalid watcher swap fails cleanly")
    assert_true(type(bad_swap_err) == "string", "invalid watcher swap returns error")
    assert_eq(#w_kills, 0, "failed watcher swap preserves running Watcher")
    assert_eq(ap.watch_status(target_a).bufnr, rec_wa.bufnr, "existing Watcher stays attached after failed swap")

    local ok_swap, _, rec_swap = ap.watch(target_a, { policy = "allow_all", silent = true })
    assert_eq(ok_swap, true, "policy switch succeeds")
    assert_true(vim.tbl_contains(w_kills, rec_wa.bufnr), "policy switch kills previous Watcher")
    assert_true(rec_swap.bufnr ~= rec_wa.bufnr and rec_swap.policy == "allow_all", "policy switch attaches fresh Watcher")

    -- Watcher self-exit clears Watch state without killing target_a
    w_kills = {}
    running_set[rec_swap.bufnr] = nil
    vim.api.nvim_exec_autocmds("User", {
      pattern = "AgentBufferExit",
      data = { bufnr = rec_swap.bufnr, profile = rec_swap.watcher, exit_code = 0 },
    })
    assert_eq(ap.watch_status(target_a), nil, "Watcher self-exit clears target_a Watch record")
    assert_eq(#w_kills, 0, "Watcher self-exit never kills target_a")

    -- Re-attach and verify toggle = true turns Watch off cleanly (plus PowerShell CLI hint in prompt)
    local ok_re, _, rec_re = ap.watch(target_a, { policy = "auto", silent = true })
    assert_eq(ok_re, true, "re-attaching Watch after self-exit succeeds")
    local last_prompt = w_spawns[#w_spawns] and w_spawns[#w_spawns].opts and w_spawns[#w_spawns].opts.prompt or ""
    assert_true(last_prompt:find("$env:AGENT_BUFFER_CLI", 1, true) ~= nil, "Watch prompt includes Windows PowerShell invocation hint")
    local ok_tog = ap.watch(target_a, { toggle = true, silent = true })
    assert_eq(ok_tog, false, "toggle = true stops active Watch")
    assert_eq(ap.watch_status(target_a), nil, "toggle = true clears Watch record")

    -- Re-attach for target exit auto-teardown check
    local ok_re2, _, rec_re2 = ap.watch(target_a, { policy = "allow_all", silent = true })
    assert_eq(ok_re2, true, "second re-attach succeeds")

    -- Target AgentBufferExit auto-kills its bound Watcher without touching target_b's Watcher
    w_kills = {}
    running_set[target_a] = nil
    vim.api.nvim_exec_autocmds("User", {
      pattern = "AgentBufferExit",
      data = { bufnr = target_a, profile = "claude", exit_code = 0 },
    })
    assert_true(vim.tbl_contains(w_kills, rec_re2.bufnr), "target_a exit auto-stops its bound Watcher")
    assert_eq(ap.watch_status(target_a), nil, "target_a Watch record cleared on exit")
    assert_eq(ap.watch_count(), 1, "target_b Watcher unaffected by target_a exit")

    -- Explicit unwatch stops target_b Watcher
    w_kills = {}
    assert_eq(ap.unwatch(target_b), true, "ap.unwatch returns true when stopping active Watcher")
    assert_true(vim.tbl_contains(w_kills, rec_wb.bufnr), "ap.unwatch kills target_b Watcher")
    assert_eq(ap.watch_count(), 0, "watch_count returns to 0 after unwatch")
    assert_eq(ap.unwatch(target_b), false, "second ap.unwatch is a no-op")
    assert_true(#watch_events >= 4, "AgentPowersWatchChanged emitted across lifecycle transitions")

    local watch_comp = vim.fn.getcompletion("AgentPowersWatch ", "cmdline")
    assert_true(vim.tbl_contains(watch_comp, "auto") and vim.tbl_contains(watch_comp, "allow_all") and #watch_comp == 2,
      ":AgentPowersWatch completes auto and allow_all")

    pcall(vim.api.nvim_del_autocmd, ev_au)
    pcall(vim.api.nvim_buf_delete, target_a, { force = true })
    pcall(vim.api.nvim_buf_delete, target_b, { force = true })
    launcher.ensure_skill_ready = orig_ensure_watch_skill
    ab.spawn, ab.status, ab.kill, ab.list = orig_ab_spawn, orig_ab_status, orig_ab_kill, orig_ab_list
  end

  -- 7. default_workflow fallback normalizes workflow name (including audit env path)
  do
    local prev_def_wf = ap.configure().default_workflow
    ap.configure({ default_workflow = "audit" })
    local _, def_err, def_plan = ap.launch(nil, { root = tmp_proj, dry_run = true })
    ap.configure({ default_workflow = prev_def_wf })
    assert_eq(def_err, nil, "ap.launch(nil) succeeds with default_workflow fallback")
    assert_eq(def_plan.workflow, "audit", "ap.launch(nil) normalizes plan.workflow to def.name")
    assert_eq(def_plan.env.AVIM_WORKFLOW, "audit", "ap.launch(nil) normalizes AVIM_WORKFLOW env")
    assert_true(type(def_plan.env.AVIM_AUDIT_PATH) == "string" and def_plan.env.AVIM_AUDIT_PATH ~= "", "ap.launch(nil) injects AVIM_AUDIT_PATH when default_workflow is audit")
  end

  runtime.available_profiles = orig_avail
end)

vim.fn.delete(tmp_state, "rf")
vim.fn.delete(tmp_proj, "rf")
vim.fn.delete(tmp_skills, "rf")

if not ok_test then
  error(test_err)
end

print("agent-powers.nvim workflow test PASSED")
