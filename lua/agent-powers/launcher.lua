-- Native-Skill Workflow Launcher for agent-powers.nvim.
-- Formats concise CLI-native Skill invocations (`/sdd`, `$sdd`, or 1-line path fallback),
-- ensures core skills are installed for detected CLI Agents, injects per-session Agent
-- Context env vars, and launches or reuses an Agent via agent-buffer's public API.

local config = require("agent-powers.config")
local runtime = require("agent-powers.runtime")
local skills = require("agent-powers.skills")
local state = require("agent-powers.state")

local M = {}

M.WORKFLOWS = config.WORKFLOWS

M.DEFAULT_SKILL_PREFIX = "/"

---Resolve the native skill invocation prefix for `cli_profile` without hardcoding CLI lists.
---Precedence:
---  1. `config.options.skill_prefixes[cli_profile]` (string prefix, or `false` to force SKILL.md path fallback)
---  2. `agent-buffer.profile(cli_profile).skill_prefix` (profile-level syntax metadata, or `false`)
---  3. `M.DEFAULT_SKILL_PREFIX` (`"/"`, standard across Agent Skills CLIs)
---@param cli_profile? string
---@return string|nil prefix
function M.resolve_skill_prefix(cli_profile)
  if type(cli_profile) == "string" and cli_profile ~= "" then
    local overrides = type(config.options.skill_prefixes) == "table" and config.options.skill_prefixes or nil
    if overrides and overrides[cli_profile] ~= nil then
      local ov = overrides[cli_profile]
      if ov == false then
        return nil
      end
      if type(ov) == "string" and ov ~= "" then
        return ov
      end
    end

    local ok_ab, ab = pcall(require, "agent-buffer")
    if ok_ab and type(ab) == "table" and type(ab.profile) == "function" then
      local prof = ab.profile(cli_profile)
      if type(prof) == "table" and prof.skill_prefix ~= nil then
        if prof.skill_prefix == false then
          return nil
        end
        if type(prof.skill_prefix) == "string" and prof.skill_prefix ~= "" then
          return prof.skill_prefix
        end
      end
    end
  end
  return M.DEFAULT_SKILL_PREFIX
end

local function skill_file(skill_name, def)
  if type(def) == "table" and type(def.skill_path) == "string" and def.skill_path ~= "" then
    return def.skill_path
  end
  return skills.plugin_root() .. "/skills/" .. skill_name .. "/SKILL.md"
end

local VALID_POLICIES = {
  auto = true,
  allow_all = true,
  conservative = true,
}

---Format the shortest native Skill invocation for `cli_profile`.
---When `mode` (`"simple"` | `"preset"`, or `"auto"` | `"allow_all"` | `"conservative"` for policy-driven
---workflows like `latchkey`) is supplied, includes `[...]` inline so both the user and Agent see the
---exact collaboration posture immediately.
---When `args` is omitted/empty, includes a trailing space so prefill leaves the cursor ready to type.
---@param workflow string
---@param cli_profile? string
---@param args? string
---@param mode? string
---@return string
function M.format_invoke(workflow, cli_profile, args, mode)
  local def = config.get_workflow(workflow)
  local skill_name = def and def.skill or tostring(workflow)
  local trimmed = type(args) == "string" and vim.trim(args) or ""
  local tag = ""
  if def and def.supports_policy == true then
    if type(mode) == "string" and VALID_POLICIES[mode] then
      tag = "[" .. mode .. "]"
    end
  else
    local allow_tag = (not def) or def.supports_mode ~= false
    if allow_tag and (mode == "preset" or mode == "simple") then
      tag = "[" .. mode .. "]"
    end
  end
  local body
  if tag ~= "" and trimmed ~= "" then
    body = tag .. " " .. trimmed
  elseif tag ~= "" then
    body = tag .. " "
  elseif trimmed ~= "" then
    body = trimmed
  else
    body = ""
  end
  local prefix = M.resolve_skill_prefix(cli_profile)
  if prefix then
    if body ~= "" then
      return ("%s%s %s"):format(prefix, skill_name, body)
    end
    return prefix .. skill_name .. " "
  end
  local path = skill_file(skill_name, def)
  if body ~= "" then
    return ("Use skill `%s` (%s): %s"):format(skill_name, path, body)
  end
  return ("Use skill `%s` (%s): "):format(skill_name, path)
end

---Ensure mandatory bundled skills are installed for detected CLI Agents (and the active `cli_profile`)
---before invoking `/skill`. Emits independent notifications for newly installed skills and conflicts,
---and verifies that the active CLI's actual target `SKILL.md` is readable on disk.
---@param skill_name string
---@param cli_profile? string
---@param project_root? string
---@return boolean ready, string|nil err
function M.ensure_skill_ready(skill_name, cli_profile, project_root)
  local targets = skills.targets("detected", project_root)
  local target_dirs = {}
  local seen_dirs = {}
  local function add_dir(d)
    local key = state.path_key(d)
    if not seen_dirs[key] then
      seen_dirs[key] = true
      target_dirs[#target_dirs + 1] = d
    end
  end
  for _, t in ipairs(targets) do
    add_dir(t.dir)
  end
  local active_dir = cli_profile and skills.target_for_profile(cli_profile, project_root) or nil
  if active_dir then
    add_dir(active_dir)
  end

  local required = skills.collect({ include_runtime = true })
  local missing = false
  for _, dir in ipairs(target_dirs) do
    for _, sk in ipairs(required) do
      if vim.fn.filereadable(dir .. "/" .. sk.name .. "/SKILL.md") ~= 1 then
        missing = true
        break
      end
    end
    if missing then
      break
    end
  end

  local link_err = nil
  if missing then
    local ok_link, res = pcall(skills.link, { target_dirs = target_dirs, include_runtime = true })
    if not ok_link then
      link_err = tostring(res)
      vim.notify("agent-powers: skill install failed: " .. link_err, vim.log.levels.ERROR)
    elseif type(res) == "table" then
      local installed = (res.linked or 0) + (res.fallback_copied or 0)
      if installed > 0 then
        vim.notify(
          ("agent-powers: installed %d skill(s) for detected CLI Agent(s)"):format(installed),
          vim.log.levels.INFO
        )
      end
      if type(res.conflicts) == "table" and #res.conflicts > 0 then
        vim.notify(
          ("agent-powers: %d existing skill path(s) skipped (run :AgentPowersLinkSkills! to replace)"):format(#res.conflicts),
          vim.log.levels.WARN
        )
      end
      if type(res.failed) == "table" and #res.failed > 0 then
        link_err = "write failed: " .. table.concat(res.failed, ", ")
        vim.notify("agent-powers: failed to write skill file(s): " .. table.concat(res.failed, ", "), vim.log.levels.ERROR)
      end
    end
  end

  local check_dirs = active_dir and { active_dir } or target_dirs
  for _, dir in ipairs(check_dirs) do
    local dest_file = dir .. "/" .. skill_name .. "/SKILL.md"
    if vim.fn.filereadable(dest_file) ~= 1 then
      local msg = ("skill '%s' is not ready at %s%s (run :AgentPowersLinkSkills! to install)"):format(
        tostring(skill_name),
        dest_file,
        link_err and (": " .. link_err) or ""
      )
      return false, msg
    end
  end

  return true, nil
end

---Resolve the effective execution mode (`simple` | `preset`) for `workflow`.
---@param workflow string
---@param explicit_mode? "simple"|"preset"
---@return "simple"|"preset"
function M.effective_mode(workflow, explicit_mode)
  if explicit_mode == "simple" or explicit_mode == "preset" then
    return explicit_mode
  end
  local wm = type(config.options.workflow_modes) == "table" and config.options.workflow_modes or {}
  local m = wm[workflow]
  if m == "simple" or m == "preset" then
    return m
  end
  return config.options.mode == "simple" and "simple" or "preset"
end

---Resolve the effective approval policy (`auto` | `allow_all` | `conservative`) for Latchkey.
---@param explicit_policy? string
---@return "auto"|"allow_all"|"conservative"
function M.effective_policy(explicit_policy)
  if type(explicit_policy) == "string" and VALID_POLICIES[explicit_policy] then
    return explicit_policy
  end
  local lk = type(config.options.latchkey) == "table" and config.options.latchkey or {}
  if type(lk.policy) == "string" and VALID_POLICIES[lk.policy] then
    return lk.policy
  end
  return "auto"
end

local function find_matching_live_buf(workflow, cli_profile, root, mode, role)
  local ok_ab, ab = pcall(require, "agent-buffer")
  if not (ok_ab and type(ab.list) == "function") then
    return nil
  end
  local want_key = state.path_key(root)
  local best = nil
  for _, item in ipairs(ab.list()) do
    if item.status == "running" and item.profile == cli_profile and vim.api.nvim_buf_is_valid(item.bufnr) then
      local same_wf = vim.b[item.bufnr].avim_workflow == workflow
      local same_root = item.cwd and state.path_key(item.cwd) == want_key
      local same_mode = vim.b[item.bufnr].avim_workflow_mode == mode
      local same_role = vim.b[item.bufnr].avim_agent_role == role
      if same_wf and same_root and same_mode and same_role then
        if not best or (item.started_at or 0) > (best.started_at or 0) then
          best = item
        end
      end
    end
  end
  return best and best.bufnr or nil
end

local reserved_audit_paths = {}
local reserved_latchkey_paths = {}
local ephemeral_latchkey_logs = {}
local handled_latchkey_logs = {}
local latchkey_leave_wired = false

local function wipe_file_buf(path)
  local b = vim.fn.bufnr(path)
  if b ~= -1 and vim.api.nvim_buf_is_valid(b) then
    pcall(vim.api.nvim_buf_delete, b, { force = true })
  end
end

local function delete_ephemeral_log(path)
  if type(path) ~= "string" or path == "" then
    return
  end
  local key = state.path_key(path)
  ephemeral_latchkey_logs[key] = nil
  if vim.fn.filereadable(path) == 1 then
    pcall(vim.fn.delete, path)
  end
  wipe_file_buf(path)
end

local function wire_latchkey_leave_cleanup()
  if latchkey_leave_wired then
    return
  end
  latchkey_leave_wired = true
  local grp = vim.api.nvim_create_augroup("agent_powers_latchkey_leave", { clear = true })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = grp,
    callback = function()
      for _, path in pairs(vim.deepcopy(ephemeral_latchkey_logs)) do
        delete_ephemeral_log(path)
      end
    end,
  })
end

---Handle an ephemeral Latchkey Handoff Log when its session exits:
---  - If never written on disk, does nothing silently.
---  - If Neovim is exiting or headless, deletes the temp log without blocking.
---  - In interactive UI, asks once whether to discard (delete) or Save as...
---@param log_path string|nil
---@param root? string
---@param opts? { interactive?: boolean, sync?: boolean, force_prompt?: boolean, on_done?: fun(action: string, dest?: string) }
---@return string|nil status
function M.cleanup_latchkey_log(log_path, root, opts)
  opts = opts or {}
  if type(log_path) ~= "string" or log_path == "" then
    return "missing"
  end
  local key = state.path_key(log_path)
  if handled_latchkey_logs[key] and opts.force_prompt ~= true then
    return "already_handled"
  end
  if vim.fn.filereadable(log_path) ~= 1 then
    ephemeral_latchkey_logs[key] = nil
    return "missing"
  end
  handled_latchkey_logs[key] = true

  local exiting = type(vim.v.exiting) == "number" and vim.v.exiting ~= 0
  local interactive = opts.interactive == true or (#vim.api.nvim_list_uis() > 0 and not exiting)
  if not interactive then
    delete_ephemeral_log(log_path)
    if type(opts.on_done) == "function" then
      opts.on_done("deleted")
    end
    return "deleted"
  end

  local function ask()
    if vim.fn.filereadable(log_path) ~= 1 then
      ephemeral_latchkey_logs[key] = nil
      if type(opts.on_done) == "function" then
        opts.on_done("missing")
      end
      return
    end
    vim.ui.select({ "Discard (delete)", "Save as..." }, {
      prompt = "Latchkey Handoff Log:",
    }, function(choice)
      if choice == "Save as..." then
        local default_dest = state.normalize((root or vim.fn.getcwd()) .. "/latchkey-handoff.md")
        vim.ui.input({ prompt = "Save Handoff Log as: ", default = default_dest }, function(dest)
          local trimmed = type(dest) == "string" and vim.trim(dest) or ""
          if trimmed == "" then
            vim.notify("agent-powers: save cancelled; Handoff Log kept at " .. log_path, vim.log.levels.INFO)
            if type(opts.on_done) == "function" then
              opts.on_done("kept", log_path)
            end
            return
          end
          local target = state.normalize(vim.fn.expand(trimmed))
          local ok_r, lines = pcall(vim.fn.readfile, log_path)
          if not ok_r or type(lines) ~= "table" then
            vim.notify("agent-powers: failed to read Handoff Log: " .. tostring(lines), vim.log.levels.ERROR)
            if type(opts.on_done) == "function" then
              opts.on_done("error")
            end
            return
          end
          local dir = vim.fs.dirname(target)
          if dir and dir ~= "" and vim.fn.isdirectory(dir) == 0 then
            pcall(vim.fn.mkdir, dir, "p")
          end
          local ok_w, w_err = state.write_file_atomic(target, lines)
          if not ok_w then
            vim.notify("agent-powers: failed to save Handoff Log: " .. tostring(w_err), vim.log.levels.ERROR)
            if type(opts.on_done) == "function" then
              opts.on_done("error")
            end
            return
          end
          if state.path_key(target) ~= key then
            delete_ephemeral_log(log_path)
          else
            ephemeral_latchkey_logs[key] = nil
          end
          vim.notify("agent-powers: saved Handoff Log to " .. target, vim.log.levels.INFO)
          if type(opts.on_done) == "function" then
            opts.on_done("saved", target)
          end
        end)
      else
        delete_ephemeral_log(log_path)
        if type(opts.on_done) == "function" then
          opts.on_done("deleted")
        end
      end
    end)
  end

  if opts.sync then
    ask()
  else
    vim.schedule(ask)
  end
  return "prompted"
end

---Build the self-contained supervision prompt sent to the pre-warmed background Watcher.
---Never embeds literal completion markers so Watcher's own prompt cannot trigger false matches.
---@param plan table
---@param doer_label string
---@return string
function M.build_watcher_prompt(plan, doer_label)
  return table.concat({
    ("You are the background Latchkey Watcher supervising Doer %s in %s."):format(doer_label, plan.root),
    ("Policy: %s | Handoff log (you are the sole writer): %s | Max steps: %d (max 2 retries/step)"):format(
      tostring(plan.policy or "auto"),
      tostring(plan.log_path or "./latchkey-log.md"),
      tonumber(plan.max_steps) or 10
    ),
    "",
    "Supervision loop (start immediately and run until all steps pass or you must hold for human):",
    ('1. Wait and capture the Doer screen in ONE command: "$AGENT_BUFFER_CLI" wait "%s" --stop-on-dialog --idle-ms 15000 --timeout 60000 --print'):format(doer_label),
    "2. Act directly on the printed screen tail (no extra read call needed unless you want more lines):",
    "   - Final completion marker (LATCHKEY + ALL + DONE joined with underscores): verify git status/diff & tests, write Status: COMPLETED to the Handoff log, and stop.",
    "   - Step completion marker (LATCHKEY + STEP + N joined with underscores): verify real files/tests, update the Handoff log, and tell the Doer to proceed to Step N+1 (or fix concrete failures; after 2 retries set Status: HOLDING_FOR_HUMAN and stop).",
    "   - Permission prompt or interactive choice dialog:",
    "       * NON-NEGOTIABLE: ONLY choose 'Allow once' / 'Yes' — NEVER choose 'Always allow' or permanent rules.",
    "       * FAIL-CLOSED: If truncated, unclear, or hits a redline, leave it for the human, record the exact prompt + reason in the Handoff log (Status: HOLDING_FOR_HUMAN), and stop.",
    "       * SKILL READ ALLOWLIST (all policies): Read-only access to SKILL.md under ~/.agents/skills/, ~/.claude/skills/, or ~/.gemini/config/skills/ is ALWAYS allowed so the Doer can load /latchkey.",
    "       * auto: Approve once for skill reads, read/edit inside cwd, local build/test/lint/typecheck, read-only git/search, and choice menus settled by the user's request or spec.md. NEVER approve rm -rf, del /s, git push, git reset --hard, git clean -fd, writes outside cwd, .env/secrets/credentials, global installs, external publishing, or ambiguous architecture forks.",
    "       * allow_all: Approve permission prompts once and pick the goal-aligned/recommended choice on menus.",
    "       * conservative: Approve ONLY read-only SKILL.md reads, read-only inspection inside cwd, and local test/build/typecheck commands; hold everything else for human.",
    ('       * Answer allowed prompts immediately via "$AGENT_BUFFER_CLI" key "%s" <enter|up|down|left|right|space|tab|esc> or "$AGENT_BUFFER_CLI" tell "%s" --raw <choice>, then go straight back to Step 1 (do not stall on log writes between rapid consecutive dialogs; batch dialog notes into the Handoff log at step completion, hold, or final summary).'):format(doer_label, doer_label),
    "   - Doer still working with no dialog: resume Step 1.",
  }, "\n")
end

local function deliver_when_watcher_ready(ab, watcher_buf, watcher_prompt, on_timer)
  if not (watcher_buf and vim.api.nvim_buf_is_valid(watcher_buf)) then
    return false
  end
  local st = type(ab.status) == "function" and ab.status(watcher_buf) or nil
  if st and st.status ~= "running" then
    return false
  end
  local uv = vim.uv or vim.loop
  local now = uv and uv.now() or (os.time() * 1000)
  local alive_ms = (st and type(st.started_at) == "number") and (now - st.started_at) or 2000
  local has_read = type(ab.read) == "function"
  if not has_read then
    return ab.send(watcher_prompt, { bufnr = watcher_buf, submit = true }) == true
  end
  local initial_txt = ab.read(watcher_buf, { lines = 20 })
  if alive_ms >= 1200 and type(initial_txt) == "string" and initial_txt:find("%S") ~= nil then
    return ab.send(watcher_prompt, { bufnr = watcher_buf, submit = true }) == true
  end

  local started = now
  local last_txt = initial_txt or ""
  local last_change = now
  local tid
  tid = vim.fn.timer_start(150, function()
    if not (watcher_buf and vim.api.nvim_buf_is_valid(watcher_buf)) then
      pcall(vim.fn.timer_stop, tid)
      return
    end
    local cur = type(ab.status) == "function" and ab.status(watcher_buf) or nil
    if cur and cur.status ~= "running" then
      pcall(vim.fn.timer_stop, tid)
      return
    end
    local cur_now = uv and uv.now() or (os.time() * 1000)
    local txt = ab.read(watcher_buf, { lines = 20 }) or ""
    if txt ~= last_txt then
      last_txt = txt
      last_change = cur_now
    end
    local settled = txt:find("%S") ~= nil and (cur_now - last_change) >= 300
    if settled or (cur_now - started) >= 4000 then
      pcall(vim.fn.timer_stop, tid)
      ab.send(watcher_prompt, { bufnr = watcher_buf, submit = true })
    end
  end, { ["repeat"] = -1 })
  if type(on_timer) == "function" then
    on_timer(tid)
  end
  return true
end

local function wire_latchkey_pair(ab, doer_buf, watcher_buf, plan, watcher_prompt, already_armed)
  local log_path = plan.log_path
  if type(log_path) == "string" and log_path ~= "" then
    ephemeral_latchkey_logs[state.path_key(log_path)] = log_path
    wire_latchkey_leave_cleanup()
  end

  local armed = already_armed == true
  local boot_timer = nil

  local function cancel_boot_timer()
    if boot_timer then
      pcall(vim.fn.timer_stop, boot_timer)
      boot_timer = nil
    end
  end

  local function stop_watcher()
    cancel_boot_timer()
    if not (watcher_buf and vim.api.nvim_buf_is_valid(watcher_buf)) then
      return
    end
    local wst = type(ab.status) == "function" and ab.status(watcher_buf) or nil
    if wst and wst.status == "running" and type(ab.kill) == "function" then
      pcall(ab.kill, { bufnr = watcher_buf })
    end
    if not vim.bo[watcher_buf].buflisted then
      pcall(vim.api.nvim_buf_delete, watcher_buf, { force = true })
    end
  end

  local function arm_watcher()
    if armed then
      return false
    end
    armed = true
    if vim.api.nvim_buf_is_valid(doer_buf) then
      pcall(vim.keymap.del, "t", "<CR>", { buffer = doer_buf })
    end
    return deliver_when_watcher_ready(ab, watcher_buf, watcher_prompt, function(tid)
      boot_timer = tid
    end)
  end

  plan.arm_watcher = arm_watcher

  if not armed and watcher_buf and vim.api.nvim_buf_is_valid(watcher_buf) then
    vim.keymap.set("t", "<CR>", function()
      arm_watcher()
      ab.send("", { bufnr = doer_buf, submit = true })
    end, {
      buffer = doer_buf,
      silent = true,
      nowait = true,
      desc = "agent-powers: arm pre-warmed Latchkey Watcher on Turn-1 Enter",
    })
  end

  local grp = vim.api.nvim_create_augroup("agent_powers_latchkey_" .. doer_buf, { clear = true })
  vim.api.nvim_create_autocmd("User", {
    group = grp,
    pattern = "AgentBufferExit",
    callback = function(ev)
      local data = ev.data or {}
      if data.bufnr ~= doer_buf then
        return
      end
      if vim.api.nvim_buf_is_valid(doer_buf) then
        pcall(vim.keymap.del, "t", "<CR>", { buffer = doer_buf })
      end
      if not armed then
        stop_watcher()
      end
      M.cleanup_latchkey_log(log_path, plan.root)
    end,
  })
  vim.api.nvim_create_autocmd({ "BufDelete", "BufWipeout" }, {
    group = grp,
    buffer = doer_buf,
    once = true,
    callback = function()
      pcall(vim.api.nvim_del_augroup_by_id, grp)
      stop_watcher()
      M.cleanup_latchkey_log(log_path, plan.root)
    end,
  })
end

local function next_audit_report_path(root, opts)
  opts = opts or {}
  local storage = config.options.audit_storage or config.defaults.audit_storage or "state"
  local dir = storage == "project" and state.normalize(root) or state.audit_dir_path(root)
  if opts.mkdir ~= false and vim.fn.isdirectory(dir) == 0 then
    vim.fn.mkdir(dir, "p")
  end
  local stem = dir .. "/audit-" .. os.date("%Y%m%d-%H%M%S")
  local cand = stem .. ".md"
  local seq = 1
  while reserved_audit_paths[state.path_key(cand)] or vim.fn.filereadable(cand) == 1 do
    seq = seq + 1
    cand = ("%s-%d.md"):format(stem, seq)
  end
  reserved_audit_paths[state.path_key(cand)] = true
  return cand
end

local function next_latchkey_log_path(root, opts)
  opts = opts or {}
  local dir = state.latchkey_dir_path(root)
  if opts.mkdir ~= false and vim.fn.isdirectory(dir) == 0 then
    vim.fn.mkdir(dir, "p")
  end
  local stem = dir .. "/latchkey-" .. os.date("%Y%m%d-%H%M%S")
  local cand = stem .. ".md"
  local seq = 1
  while reserved_latchkey_paths[state.path_key(cand)] or vim.fn.filereadable(cand) == 1 do
    seq = seq + 1
    cand = ("%s-%d.md"):format(stem, seq)
  end
  reserved_latchkey_paths[state.path_key(cand)] = true
  return cand
end

---Launch a workflow using a concise CLI-native Skill invocation (`/sdd`, `$sdd`, `/audit`, `/latchkey`, `/wiki`).
---@param workflow string
---@param opts? { root?: string, mode?: string, policy?: string, latchkey?: table, max_steps?: integer, profile?: string, roles?: table, cli?: string, args?: string, fresh?: boolean, reuse?: boolean, submit?: boolean, dry_run?: boolean, win?: integer }
---@return integer|nil bufnr, string|nil err, table|nil plan
function M.launch(workflow, opts)
  opts = opts or {}
  local def, def_err = config.get_workflow(workflow)
  if not def then
    local msg = def_err or ("unknown workflow '%s'"):format(tostring(workflow))
    vim.notify("agent-powers: " .. msg, vim.log.levels.ERROR)
    return nil, msg, nil
  end

  local root = state.normalize(opts.root or state.project_root())
  local is_latchkey = def.supports_policy == true or workflow == "latchkey"
  local role = def.role
  local is_fresh = def.fresh == true or opts.fresh == true
  local active_profile = tostring(opts.profile or config.options.profile or "collaborative")
  local resolve_opts = {
    roles = opts.roles,
    profile = active_profile,
    latchkey = opts.latchkey,
    policy = opts.policy or (is_latchkey and opts.mode or nil),
    max_steps = opts.max_steps,
  }

  local main_cli = runtime.resolve_profile("main", nil, resolve_opts)
  local avoid_for_auditor = (active_profile ~= "solo") and main_cli or nil
  local cli_profile, prof_note
  local lk_resolved = nil
  local mode

  if is_latchkey then
    local lk, lk_err = runtime.resolve_latchkey(resolve_opts)
    if not lk then
      local msg = lk_err or "no runnable CLI Agent profile found for latchkey"
      vim.notify("agent-powers: " .. msg, vim.log.levels.WARN)
      return nil, msg, nil
    end
    lk_resolved = lk
    mode = lk.policy
    cli_profile = (type(opts.cli) == "string" and opts.cli ~= "") and opts.cli or lk.doer
  else
    mode = def.supports_mode == false and "simple" or M.effective_mode(workflow, opts.mode)
    if type(opts.cli) == "string" and opts.cli ~= "" then
      cli_profile = opts.cli
    elseif role == "auditor" then
      cli_profile, prof_note = runtime.resolve_profile("auditor", avoid_for_auditor, resolve_opts)
    else
      cli_profile, prof_note = runtime.resolve_profile(role, nil, resolve_opts)
    end
  end

  if not cli_profile then
    local msg = prof_note or "no runnable CLI Agent profile found"
    vim.notify("agent-powers: " .. msg, vim.log.levels.WARN)
    return nil, msg, nil
  end

  local env = {
    AVIM_AGENT_ROLE = role,
    AVIM_WORKFLOW = workflow,
    AVIM_WORKFLOW_MODE = mode,
    AVIM_PROFILE = active_profile,
  }
  local resolved_roles = {
    MAIN = main_cli,
    WORKER = runtime.resolve_profile("worker", nil, resolve_opts),
    HELPER = runtime.resolve_profile("helper", nil, resolve_opts),
    AUDITOR = runtime.resolve_profile("auditor", avoid_for_auditor, resolve_opts),
    WIKI = runtime.resolve_profile("wiki", nil, resolve_opts),
  }
  for k, v in pairs(resolved_roles) do
    if type(v) == "string" and v ~= "" then
      env["AVIM_ROLE_" .. k] = v
    end
  end
  if workflow == "audit" then
    env.AVIM_AUDIT_PATH = next_audit_report_path(root, { mkdir = not opts.dry_run })
  end
  local latchkey_log = nil
  if is_latchkey and lk_resolved then
    latchkey_log = next_latchkey_log_path(root, { mkdir = not opts.dry_run })
    env.AVIM_LATCHKEY_DOER = cli_profile
    env.AVIM_LATCHKEY_WATCHER = lk_resolved.watcher
    env.AVIM_LATCHKEY_POLICY = lk_resolved.policy
    env.AVIM_LATCHKEY_MAX_STEPS = tostring(lk_resolved.max_steps)
    env.AVIM_LATCHKEY_LOG = latchkey_log
  end

  local should_submit = opts.submit == true
  local invoke = M.format_invoke(workflow, cli_profile, opts.args, mode)
  local plan = {
    workflow = workflow,
    skill = def.skill,
    mode = mode,
    policy = lk_resolved and lk_resolved.policy or nil,
    doer = lk_resolved and cli_profile or nil,
    watcher = lk_resolved and lk_resolved.watcher or nil,
    max_steps = lk_resolved and lk_resolved.max_steps or nil,
    log_path = latchkey_log,
    profile = active_profile,
    cli = cli_profile,
    role = role,
    fresh = is_fresh,
    reused = false,
    submit = should_submit,
    invoke = invoke,
    env = env,
    root = root,
    note = prof_note,
  }

  if opts.dry_run then
    return nil, nil, plan
  end

  if prof_note then
    vim.notify("agent-powers: " .. prof_note, vim.log.levels.WARN)
  end
  if is_fresh then
    local resume_flags = runtime.profile_resume_flags(cli_profile)
    if #resume_flags > 0 then
      vim.notify(
        ("agent-powers: auditor profile '%s' includes session-resume flag(s) (%s); stripped automatically for fresh-context audit"):format(
          tostring(cli_profile),
          table.concat(resume_flags, ", ")
        ),
        vim.log.levels.WARN
      )
    end
  end

  local skill_ok, skill_err = M.ensure_skill_ready(def.skill, cli_profile, root)
  if not skill_ok then
    local msg = skill_err or ("required skill '" .. tostring(def.skill) .. "' is not installed")
    vim.notify("agent-powers: " .. msg, vim.log.levels.ERROR)
    return nil, msg, plan
  end

  local ok_ab, ab = pcall(require, "agent-buffer")
  if not (ok_ab and type(ab) == "table" and type(ab.spawn) == "function") then
    local msg = "agent-buffer.nvim is required to launch workflows"
    vim.notify("agent-powers: " .. msg, vim.log.levels.ERROR)
    return nil, msg, plan
  end

  -- Reuse a matching live main session (same cwd, mode & role) so repeated workflow calls stay continuous.
  -- Default `submit = false` prefills the Skill command and waits for the user to type their request and press Enter.
  if not is_fresh and opts.reuse ~= false then
    local live_buf = find_matching_live_buf(workflow, cli_profile, root, mode, role)
    if live_buf then
      plan.reused = true
      vim.b[live_buf].avim_workflow = workflow
      ab.send(invoke, { bufnr = live_buf, submit = should_submit })
      if type(opts.win) == "number" and vim.api.nvim_win_is_valid(opts.win) then
        vim.api.nvim_set_current_win(opts.win)
        if vim.api.nvim_win_get_buf(opts.win) ~= live_buf then
          vim.api.nvim_win_set_buf(opts.win, live_buf)
        end
      else
        local shown = false
        for _, w in ipairs(vim.api.nvim_list_wins()) do
          if vim.api.nvim_win_get_buf(w) == live_buf then
            vim.api.nvim_set_current_win(w)
            shown = true
            break
          end
        end
        if not shown then
          local cur_buf = vim.api.nvim_get_current_buf()
          local is_real_file = vim.api.nvim_buf_is_valid(cur_buf)
            and vim.bo[cur_buf].buftype == ""
            and (vim.api.nvim_buf_get_name(cur_buf) ~= "" or vim.bo[cur_buf].modified)
          if is_real_file then
            pcall(vim.cmd, "botright vertical sbuffer " .. live_buf)
          else
            runtime.focus(live_buf)
          end
        end
      end
      if opts.defer_insert ~= true and #vim.api.nvim_list_uis() > 0 then
        pcall(vim.cmd, "startinsert")
      end
      return live_buf, nil, plan
    end
  end

  local bufnr, spawn_err = ab.spawn(cli_profile, {
    cwd = root,
    prompt = invoke,
    submit = should_submit,
    visible = true,
    win = opts.win,
    fresh = is_fresh,
    env = env,
  })
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    local msg = spawn_err or ("failed to launch " .. cli_profile)
    vim.notify("agent-powers: " .. msg, vim.log.levels.ERROR)
    return nil, msg, plan
  end

  vim.b[bufnr].avim_workflow_mode = mode
  vim.b[bufnr].avim_agent_role = role
  vim.b[bufnr].avim_workflow = workflow

  -- Pre-warm Latchkey's background Watcher immediately so it is ready before Doer's Turn-1
  -- skill/tool permission dialogs, while burning zero LLM tokens until the user submits Turn 1.
  if is_latchkey and lk_resolved then
    local doer_label = ("%s@%d"):format(cli_profile, bufnr)
    local watcher_prompt = M.build_watcher_prompt(plan, doer_label)
    local watcher_env = vim.tbl_extend("force", {}, env, {
      AVIM_AGENT_ROLE = "watcher",
      AVIM_LATCHKEY_DOER_TARGET = doer_label,
    })
    local watcher_buf, w_err = ab.spawn(lk_resolved.watcher, {
      cwd = root,
      prompt = should_submit and watcher_prompt or nil,
      submit = should_submit,
      visible = false,
      fresh = true,
      env = watcher_env,
    })
    if watcher_buf and vim.api.nvim_buf_is_valid(watcher_buf) then
      vim.b[watcher_buf].avim_workflow_mode = mode
      vim.b[watcher_buf].avim_agent_role = "watcher"
      vim.b[watcher_buf].avim_workflow = workflow
      plan.watcher_bufnr = watcher_buf
      wire_latchkey_pair(ab, bufnr, watcher_buf, plan, watcher_prompt, should_submit)
    else
      vim.notify(
        ("agent-powers: failed to pre-warm Latchkey Watcher '%s': %s"):format(
          tostring(lk_resolved.watcher),
          tostring(w_err)
        ),
        vim.log.levels.WARN
      )
      wire_latchkey_pair(ab, bufnr, nil, plan, watcher_prompt, should_submit)
    end
  end

  if opts.defer_insert ~= true and #vim.api.nvim_list_uis() > 0 then
    pcall(vim.cmd, "startinsert")
  end
  return bufnr, nil, plan
end

return M
