-- 1-to-1 background interactive permission-dialog Watch for agent-powers.nvim.
-- Each watched target Agent buffer owns at most one hidden unlisted Watcher buffer (`watchers[target_buf]`).
-- When the target exits or closes (or the user turns Watch off), its Watcher is torn down immediately.

local config = require("agent-powers.config")
local runtime = require("agent-powers.runtime")
local state = require("agent-powers.state")

local M = {}

-- target_buf -> { target_buf, bufnr, watcher, policy, root, augroup }
local watchers = {}

local function emit_changed(payload)
  if type(vim.v.exiting) == "number" then
    return
  end
  pcall(vim.api.nvim_exec_autocmds, "User", {
    pattern = "AgentPowersWatchChanged",
    data = payload,
    modeline = false,
  })
end

local function is_buf_running(ab, bufnr)
  if type(bufnr) ~= "number" or not vim.api.nvim_buf_is_valid(bufnr) then
    return false
  end
  if ab and type(ab.status) == "function" then
    local st = ab.status(bufnr)
    return st ~= nil and st.status == "running"
  end
  return true
end

local function stop_entry(target_buf, ab, stop_watcher_proc)
  local entry = watchers[target_buf]
  if not entry then
    return false
  end
  watchers[target_buf] = nil
  if entry.augroup then
    pcall(vim.api.nvim_del_augroup_by_id, entry.augroup)
  end
  local wbuf = entry.bufnr
  if stop_watcher_proc ~= false and wbuf and vim.api.nvim_buf_is_valid(wbuf) then
    if ab and type(ab.kill) == "function" then
      local st = type(ab.status) == "function" and ab.status(wbuf) or nil
      if type(ab.status) ~= "function" or (st and st.status == "running") then
        pcall(ab.kill, { bufnr = wbuf })
      end
    end
    if not vim.bo[wbuf].buflisted and #vim.fn.win_findbuf(wbuf) == 0 then
      pcall(vim.api.nvim_buf_delete, wbuf, { force = true })
    end
  end
  emit_changed({ target_buf = target_buf, active = false })
  return true
end

local function resolve_bufnr(bufnr)
  if bufnr == nil or bufnr == 0 then
    return vim.api.nvim_get_current_buf()
  end
  return bufnr
end

local function prune_dead()
  local ok_ab, ab = pcall(require, "agent-buffer")
  ab = ok_ab and ab or nil
  local dead = {}
  for target_buf, entry in pairs(watchers) do
    local target_alive = is_buf_running(ab, target_buf)
    local watcher_alive = is_buf_running(ab, entry.bufnr)
    if not target_alive or not watcher_alive then
      dead[#dead + 1] = { target_buf = target_buf, watcher_alive = watcher_alive }
    end
  end
  for _, item in ipairs(dead) do
    stop_entry(item.target_buf, ab, item.watcher_alive)
  end
end

---Resolve the effective approval policy (`auto` | `allow_all`) for dialog Watch.
---@param explicit_policy? string
---@return "auto"|"allow_all"
function M.effective_policy(explicit_policy)
  if config.is_valid_policy(explicit_policy) then
    return explicit_policy
  end
  local w = type(config.options.watch) == "table" and config.options.watch or {}
  if config.is_valid_policy(w.policy) then
    return w.policy
  end
  return "auto"
end

---Build the self-contained 1-to-1 dialog Watch prompt scoped strictly to `target_label`.
---Never replies to normal conversation prompts or makes architecture/design decisions.
---@param target_label string
---@param root string
---@param policy "auto"|"allow_all"
---@return string
function M.build_watcher_prompt(target_label, root, policy)
  return table.concat({
    ("You are the background Dialog Watcher for a single target agent: %s (project: %s)."):format(
      tostring(target_label),
      tostring(root or ".")
    ),
    ("Policy: %s"):format(tostring(policy or "auto")),
    "",
    "Strict boundary: you ONLY handle interactive permission / tool-approval dialogs for this target agent. NEVER reply to normal conversation prompts, open-ended questions, or design/architecture decisions — always leave human decisions to the human.",
    "",
    "Watch loop (start immediately and repeat until the target exits or you must hold for human):",
    ('1. Wait for a dialog in ONE command: "$AGENT_BUFFER_CLI" wait "%s" --stop-on-dialog --timeout 60000 --print (on Windows PowerShell, invoke `& $env:AGENT_BUFFER_CLI` instead of `"$AGENT_BUFFER_CLI"`).'):format(
      tostring(target_label)
    ),
    "2. Inspect the output:",
    "   - First line starts with `exited`: target has finished; print `[watch] target exited` and stop cleanly.",
    "   - First line is `dialog` (followed by `---` and screen tail):",
    "       * Confirm it is a genuine interactive permission or tool-approval dialog (not a normal chat question or design choice).",
    "       * NON-NEGOTIABLE: ONLY choose 'Allow once' / 'Yes' — NEVER choose 'Always allow' or permanent rules.",
    "       * FAIL-CLOSED: If the prompt is truncated, unclear, or is an open-ended architecture/design choice menu, do NOT guess — print `[watch] HOLD: <short reason>`, leave the dialog untouched for the human, and stop.",
    "       * SKILL READ ALLOWLIST (all policies): Read-only access to SKILL.md under ~/.agents/skills/, ~/.claude/skills/, or ~/.gemini/config/skills/ is ALWAYS allowed.",
    "       * auto: Approve once for read-only SKILL.md, read/edit inside `cwd`, local build/test/lint/typecheck, and read-only git/search. Hold destructive redlines (`rm -rf`, `del /s`, `git push`, `git reset --hard`, `git clean -fd`, writes outside `cwd`, `.env`/secrets/credentials, global installs, external publishing) and anything else by printing `[watch] HOLD: <short reason>` and stopping.",
    "       * allow_all: Approve all genuine tool/permission dialogs once (still fail-closed on truncated/unclear prompts and never answer normal conversation questions or open-ended design forks).",
    ('       * Answer allowed dialogs via `"$AGENT_BUFFER_CLI" key "%s" <enter|up|down|left|right|space|tab|esc>` or `"$AGENT_BUFFER_CLI" tell "%s" --raw <choice>`, print `[watch] allowed once: <short summary>`, and immediately return to Step 1.'):format(
      tostring(target_label),
      tostring(target_label)
    ),
    "   - Otherwise (including timeout exit code 1 with `timed out after ...`, which is normal while the target works): immediately return to Step 1.",
  }, "\n")
end

---Return active Watch status for `target_buf` (defaults to current buffer; nil if not watched).
---@param target_buf? integer
---@return { target_buf: integer, bufnr: integer, watcher: string, policy: string, root: string }|nil
function M.status(target_buf)
  target_buf = resolve_bufnr(target_buf)
  if not target_buf then
    return nil
  end
  prune_dead()
  local entry = watchers[target_buf]
  if not entry then
    return nil
  end
  return {
    target_buf = entry.target_buf,
    bufnr = entry.bufnr,
    watcher = entry.watcher,
    policy = entry.policy,
    root = entry.root,
  }
end

---Return all active 1-to-1 Watch entries.
---@return table[]
function M.list()
  prune_dead()
  local out = {}
  for _, entry in pairs(watchers) do
    out[#out + 1] = {
      target_buf = entry.target_buf,
      bufnr = entry.bufnr,
      watcher = entry.watcher,
      policy = entry.policy,
      root = entry.root,
    }
  end
  table.sort(out, function(a, b)
    return a.target_buf < b.target_buf
  end)
  return out
end

---Return count of currently active 1-to-1 Watchers.
---@return integer
function M.count()
  prune_dead()
  local n = 0
  for _ in pairs(watchers) do
    n = n + 1
  end
  return n
end

---Return true if `bufnr` (defaulting to current buffer) is a background Dialog Watcher managed by agent-powers.
---@param bufnr? integer
---@return boolean
function M.is_watcher(bufnr)
  bufnr = resolve_bufnr(bufnr)
  if type(bufnr) ~= "number" or not vim.api.nvim_buf_is_valid(bufnr) then
    return false
  end
  if vim.b[bufnr].agent_powers_role == "watcher" then
    return true
  end
  for _, entry in pairs(watchers) do
    if entry.bufnr == bufnr then
      return true
    end
  end
  return false
end

---Stop the background dialog Watcher attached to `target_buf` (defaults to current buffer).
---@param target_buf? integer|table
---@param opts? { silent?: boolean }
---@return boolean stopped
function M.unwatch(target_buf, opts)
  if type(target_buf) == "table" and opts == nil then
    opts = target_buf
    target_buf = opts.bufnr
  end
  opts = opts or {}
  target_buf = resolve_bufnr((type(target_buf) == "number") and target_buf or nil)
  prune_dead()
  local ok_ab, ab = pcall(require, "agent-buffer")
  local stopped = stop_entry(target_buf, ok_ab and ab or nil, true)
  if stopped and not opts.silent then
    vim.notify("agent-powers: Watch stopped", vim.log.levels.INFO)
  end
  return stopped
end

---Start (or toggle) a 1-to-1 background dialog Watcher dedicated to `target_buf`.
---@param target_buf? integer
---@param opts? { policy?: "auto"|"allow_all", watcher?: string, roles?: table, watch?: table, toggle?: boolean, silent?: boolean, ensure_skill_ready?: fun(skill: string, cli: string, root: string): boolean, string|nil }
---@return boolean active, string|nil err, table|nil info
function M.watch(target_buf, opts)
  if type(target_buf) == "table" and opts == nil then
    opts = target_buf
    target_buf = opts.bufnr
  end
  opts = opts or {}
  target_buf = resolve_bufnr((type(target_buf) == "number") and target_buf or nil)

  prune_dead()

  if watchers[target_buf] and opts.toggle == true then
    M.unwatch(target_buf, { silent = opts.silent })
    return false, nil, nil
  end

  local ok_ab, ab = pcall(require, "agent-buffer")
  if not (ok_ab and type(ab) == "table" and type(ab.spawn) == "function" and type(ab.status) == "function") then
    local msg = "agent-buffer.nvim is required to start Watch"
    if not opts.silent then
      vim.notify("agent-powers: " .. msg, vim.log.levels.ERROR)
    end
    return false, msg, nil
  end

  if not vim.api.nvim_buf_is_valid(target_buf) then
    local msg = "target buffer is not valid"
    if not opts.silent then
      vim.notify("agent-powers: " .. msg, vim.log.levels.WARN)
    end
    return false, msg, nil
  end

  if M.is_watcher(target_buf) then
    local msg = "cannot watch another Watcher buffer"
    if not opts.silent then
      vim.notify("agent-powers: " .. msg, vim.log.levels.WARN)
    end
    return false, msg, nil
  end

  local target_st = ab.status(target_buf)
  if not target_st or target_st.status ~= "running" then
    local msg = "target buffer is not a running Agent"
    if not opts.silent then
      vim.notify("agent-powers: " .. msg, vim.log.levels.WARN)
    end
    return false, msg, nil
  end

  local policy = opts.policy
    or (type(opts.watch) == "table" and opts.watch.policy)
    or M.effective_policy()
  if not config.is_valid_policy(policy) then
    local msg = ("invalid watch policy '%s' (expected 'auto' or 'allow_all')"):format(tostring(policy))
    if not opts.silent then
      vim.notify("agent-powers: " .. msg, vim.log.levels.ERROR)
    end
    return false, msg, nil
  end

  local root = state.normalize(target_st.cwd or state.project_root())
  local watcher, w_err = runtime.resolve_watcher(target_st.profile, opts)
  if not watcher then
    local msg = w_err or "no runnable CLI Agent profile found for Watcher"
    if not opts.silent then
      vim.notify("agent-powers: " .. msg, vim.log.levels.WARN)
    end
    return false, msg, nil
  end

  local existing = watchers[target_buf]
  if existing and existing.policy == policy and existing.watcher == watcher then
    if not opts.silent then
      vim.notify(
        ("agent-powers: Watch already active (%s · %s)"):format(watcher, policy),
        vim.log.levels.INFO
      )
    end
    return true, nil, vim.tbl_extend("force", {}, M.status(target_buf) or {}, { already_active = true })
  end

  local ensure_ready = opts.ensure_skill_ready or require("agent-powers.launcher").ensure_skill_ready
  local skill_ok, skill_err = ensure_ready("buffer", watcher, root)
  if not skill_ok then
    local msg = skill_err or "required skill 'buffer' is not installed"
    if not opts.silent then
      vim.notify("agent-powers: " .. msg, vim.log.levels.ERROR)
    end
    return false, msg, nil
  end

  if existing then
    stop_entry(target_buf, ab, true)
  end

  local target_label = ("%s@%d"):format(tostring(target_st.profile or "agent"), target_buf)
  local prompt = M.build_watcher_prompt(target_label, root, policy)
  local wbuf, spawn_err = ab.spawn(watcher, {
    cwd = root,
    prompt = prompt,
    submit = true,
    visible = false,
    fresh = true,
    env = {
      AVIM_AGENT_ROLE = "watcher",
      AVIM_WATCH_TARGET = target_label,
      AVIM_WATCH_POLICY = policy,
    },
  })
  if not wbuf or not vim.api.nvim_buf_is_valid(wbuf) then
    local msg = spawn_err or ("failed to spawn Watcher '%s'"):format(watcher)
    if not opts.silent then
      vim.notify("agent-powers: " .. msg, vim.log.levels.ERROR)
    end
    return false, msg, nil
  end

  vim.b[wbuf].agent_powers_role = "watcher"
  vim.b[wbuf].agent_powers_watch_target = target_buf

  local grp = vim.api.nvim_create_augroup("agent_powers_watch_" .. target_buf, { clear = true })
  local entry = {
    target_buf = target_buf,
    bufnr = wbuf,
    watcher = watcher,
    policy = policy,
    root = root,
    augroup = grp,
  }
  watchers[target_buf] = entry

  vim.api.nvim_create_autocmd("User", {
    group = grp,
    pattern = "AgentBufferExit",
    callback = function(ev)
      local b = ev.data and ev.data.bufnr or nil
      if b == target_buf then
        stop_entry(target_buf, ab, true)
      elseif b == wbuf then
        stop_entry(target_buf, ab, false)
      end
    end,
  })
  vim.api.nvim_create_autocmd({ "BufDelete", "BufWipeout" }, {
    group = grp,
    buffer = target_buf,
    once = true,
    callback = function()
      stop_entry(target_buf, ab, true)
    end,
  })
  vim.api.nvim_create_autocmd({ "BufDelete", "BufWipeout" }, {
    group = grp,
    buffer = wbuf,
    once = true,
    callback = function()
      stop_entry(target_buf, ab, false)
    end,
  })

  emit_changed({
    target_buf = target_buf,
    active = true,
    watcher = watcher,
    policy = policy,
    bufnr = wbuf,
  })
  if not opts.silent then
    vim.notify(("agent-powers: Watch active on %s (%s · %s)"):format(target_label, watcher, policy), vim.log.levels.INFO)
  end
  return true, nil, M.status(target_buf)
end

return M
