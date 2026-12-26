-- Thin bridge to agent-buffer.nvim (Stable Runtime).
-- Always launches isolated per-stage Agents via ab.spawn() with explicit cwd and ready-based prompt delivery.

local config = require("agent-powers.config")

local M = {}

local function get_ab()
  local ok, ab = pcall(require, "agent-buffer")
  if not ok then
    return nil, "agent-buffer.nvim is required by agent-powers.nvim"
  end
  return ab, nil
end

---Return runnable profiles known to agent-buffer.nvim.
---@return string[], string|nil default_profile
function M.available_profiles()
  local ok, ab_cfg = pcall(require, "agent-buffer.config")
  if not ok or not ab_cfg.options or type(ab_cfg.options.profiles) ~= "table" then
    return {}, nil
  end
  local runnable = {}
  local default_prof = ab_cfg.options.default_profile
  for name, prof in pairs(ab_cfg.options.profiles) do
    if type(prof) == "table" and type(prof.cmd) == "table" and type(prof.cmd[1]) == "string" then
      if ab_cfg.resolve_cmd and ab_cfg.resolve_cmd(prof.cmd[1], prof.cwd) then
        runnable[#runnable + 1] = name
      end
    end
  end
  table.sort(runnable)
  return runnable, default_prof
end

local function list_contains(list, target)
  for _, item in ipairs(list) do
    if item == target then
      return true
    end
  end
  return false
end

---Resolve a runnable CLI Agent profile for a workflow role.
---Validates explicit roles and default_profile against runnable executables.
---Supports simplified `main`/`auditor` roles while falling back to legacy `coder`/`planner`/`reviewer` keys.
---When `avoid_profile` is set (e.g., independent auditor avoiding main), prefers a different runnable CLI.
---@param role string
---@param avoid_profile? string
---@return string|nil profile, string|nil note_or_err
function M.resolve_profile(role, avoid_profile)
  local runnable, default_prof = M.available_profiles()
  local roles_cfg = config.options.roles or {}
  local explicit = roles_cfg[role]
  if (type(explicit) ~= "string" or explicit == "") and role == "main" then
    explicit = roles_cfg.coder or roles_cfg.planner
  elseif (type(explicit) ~= "string" or explicit == "") and role == "auditor" then
    explicit = roles_cfg.reviewer
  end

  if type(explicit) == "string" and explicit ~= "" then
    if not list_contains(runnable, explicit) then
      return nil, ("configured profile '%s' for role '%s' is not runnable"):format(explicit, role)
    end
    return explicit, nil
  end

  if #runnable == 0 then
    return nil, "no runnable CLI Agent profiles found"
  end

  if avoid_profile then
    for _, name in ipairs(runnable) do
      if name ~= avoid_profile then
        return name, nil
      end
    end
    local fallback = (default_prof and list_contains(runnable, default_prof)) and default_prof or runnable[1]
    return fallback, "single-profile fallback: using fresh-context session on " .. fallback .. " (no alternate CLI profile available)"
  end

  if default_prof and list_contains(runnable, default_prof) then
    return default_prof, nil
  end
  return runnable[1], nil
end

---Capture a short immutable snapshot identifier for the current codebase state (git HEAD + dirty tag).
---Ensures each fresh-context audit round explicitly records which code snapshot it inspected.
---@param root string
---@return string
function M.capture_snapshot(root)
  local git_exe = vim.fn.executable("git") == 1 and vim.fn.exepath("git") or nil
  if not git_exe or git_exe == "" then
    return "fs-" .. os.date("%Y%m%d-%H%M%S")
  end
  local ok_h, proc_h = pcall(vim.system, { git_exe, "-C", root, "rev-parse", "--short", "HEAD" }, { text = true, timeout = 5000 })
  local head = nil
  if ok_h and proc_h then
    local res_h = proc_h:wait()
    if res_h.code == 0 and res_h.stdout then
      local trimmed = vim.trim(res_h.stdout)
      if trimmed ~= "" then
        head = trimmed
      end
    end
  end
  local dirty = ""
  local ok_s, proc_s = pcall(vim.system, { git_exe, "-C", root, "status", "--porcelain=v1" }, { text = true, timeout = 5000 })
  if ok_s and proc_s then
    local res_s = proc_s:wait()
    if res_s.code == 0 and vim.trim(res_s.stdout or "") ~= "" then
      local digest = vim.fn.sha256(res_s.stdout or ""):sub(1, 6)
      dirty = "-dirty-" .. digest
    end
  end
  if head then
    return head .. dirty
  end
  return "uncommitted" .. (dirty ~= "" and dirty or ("-" .. os.date("%H%M%S")))
end

---Spawn an isolated Agent buffer in the project's cwd with ready-driven prompt delivery.
---Never reuses buffers from other projects or stages.
---@param opts { profile?: string, cwd: string, prompt: string, run_id?: string, stage?: string }
---@return integer|nil bufnr, string|nil err
function M.launch_stage_agent(opts)
  local ab, err = get_ab()
  if not ab then
    return nil, err
  end
  if type(ab.spawn) ~= "function" then
    return nil, "agent-buffer.nvim does not expose spawn()"
  end

  local bufnr, spawn_err = ab.spawn(opts.profile, {
    cwd = opts.cwd,
    prompt = opts.prompt,
    submit = true,
    visible = true,
  })
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return nil, spawn_err or ("failed to spawn agent buffer for profile: " .. tostring(opts.profile))
  end

  if opts.run_id then
    vim.b[bufnr].agent_powers_run_id = opts.run_id
  end
  if opts.stage then
    vim.b[bufnr].agent_powers_stage = opts.stage
  end

  return bufnr, nil
end

---Stop a running Agent buffer cleanly (used before explicit retry).
---@param bufnr integer|nil
---@return boolean
function M.stop(bufnr)
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return false
  end
  local ab = get_ab()
  if ab and type(ab.kill) == "function" then
    local ok = pcall(vim.api.nvim_buf_call, bufnr, function()
      ab.kill()
    end)
    if ok then
      return true
    end
  end
  local meta = vim.b[bufnr].agent_buffer
  if type(meta) == "table" and meta.job_id then
    pcall(vim.fn.jobstop, meta.job_id)
    return true
  end
  return false
end

---Focus an existing Agent buffer if still valid.
---@param bufnr integer|nil
---@return boolean
function M.focus(bufnr)
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return false
  end
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_buf(win) == bufnr then
      vim.api.nvim_set_current_win(win)
      return true
    end
  end
  vim.cmd.buffer(bufnr)
  return true
end

return M
