-- Thin bridge to agent-buffer.nvim's public runtime API.

local config = require("agent-powers.config")

local M = {}

local function get_ab()
  local ok, ab = pcall(require, "agent-buffer")
  if not ok then
    return nil, "agent-buffer.nvim is required by agent-powers.nvim"
  end
  return ab, nil
end

---Return runnable profiles known to agent-buffer.nvim via its public runtime API.
---@return string[], string|nil default_profile
function M.available_profiles()
  local ab = get_ab()
  if ab and type(ab.runnable_profiles) == "function" then
    return ab.runnable_profiles()
  end
  return {}, nil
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
---When `avoid_profile` is set (e.g. independent auditor avoiding main), prefers a different runnable CLI.
---@param role string
---@param avoid_profile? string
---@param opts? { roles?: table, profile?: string }
---@return string|nil profile, string|nil note_or_err
function M.resolve_profile(role, avoid_profile, opts)
  opts = opts or {}
  local runnable, default_prof = M.available_profiles()
  local roles_cfg = type(opts.roles) == "table" and opts.roles or (config.options.roles or {})
  local explicit = roles_cfg[role]
  if (type(explicit) ~= "string" or explicit == "") and role == "wiki" then
    explicit = roles_cfg.main
  end

  if type(explicit) == "string" and explicit ~= "" then
    if not list_contains(runnable, explicit) then
      return nil, ("configured profile '%s' for role '%s' is not runnable"):format(explicit, role)
    end
    if avoid_profile and explicit == avoid_profile then
      return explicit, ("configured profile '%s' for role '%s' matches '%s' (using fresh-context homogeneous session)"):format(
        explicit,
        role,
        avoid_profile
      )
    end
    return explicit, nil
  end

  if #runnable == 0 then
    return nil, "no runnable CLI Agent profiles found"
  end

  local active_profile = opts.profile or config.options.profile or "collaborative"
  local prof_def = config.PROFILES and config.PROFILES[active_profile]
  local allow_heterogeneous = not (prof_def and prof_def.heterogeneous_audit == false)

  if avoid_profile and allow_heterogeneous then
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

local VALID_LATCHKEY_POLICIES = {
  auto = true,
  allow_all = true,
  conservative = true,
}

---Resolve Latchkey's dedicated pair (`doer`, `watcher`), approval `policy`, and `max_steps`.
---Unspecified `doer` falls back to `roles.main`; unspecified `watcher` falls back to `roles.helper`
---(which in turn resolves to `default_profile` / runnable CLI when unset).
---@param opts? { roles?: table, profile?: string, latchkey?: table, policy?: string, max_steps?: integer }
---@return { doer: string, watcher: string, policy: string, max_steps: integer, doer_inherited: boolean, watcher_inherited: boolean }|nil, string|nil err
function M.resolve_latchkey(opts)
  opts = opts or {}
  local cfg_lk = type(config.options.latchkey) == "table" and config.options.latchkey or {}
  local ov_lk = type(opts.latchkey) == "table" and opts.latchkey or {}

  local raw_policy = opts.policy or ov_lk.policy or cfg_lk.policy or "auto"
  if type(raw_policy) ~= "string" or not VALID_LATCHKEY_POLICIES[raw_policy] then
    return nil,
      ("invalid latchkey policy '%s' (expected 'auto', 'allow_all', or 'conservative')"):format(
        tostring(raw_policy)
      )
  end

  local raw_steps = opts.max_steps or ov_lk.max_steps or cfg_lk.max_steps or 10
  local max_steps = math.max(1, math.floor(tonumber(raw_steps) or 10))

  local runnable = M.available_profiles()
  local explicit_doer = (type(ov_lk.doer) == "string" and ov_lk.doer ~= "") and ov_lk.doer
    or ((type(cfg_lk.doer) == "string" and cfg_lk.doer ~= "") and cfg_lk.doer or nil)
  local explicit_watcher = (type(ov_lk.watcher) == "string" and ov_lk.watcher ~= "") and ov_lk.watcher
    or ((type(cfg_lk.watcher) == "string" and cfg_lk.watcher ~= "") and cfg_lk.watcher or nil)

  local doer, doer_err
  if explicit_doer then
    if not list_contains(runnable, explicit_doer) then
      return nil, ("configured profile '%s' for latchkey doer is not runnable"):format(explicit_doer)
    end
    doer = explicit_doer
  else
    doer, doer_err = M.resolve_profile("main", nil, opts)
    if not doer then
      return nil, doer_err
    end
  end

  local watcher, watcher_err
  if explicit_watcher then
    if not list_contains(runnable, explicit_watcher) then
      return nil, ("configured profile '%s' for latchkey watcher is not runnable"):format(explicit_watcher)
    end
    watcher = explicit_watcher
  else
    watcher, watcher_err = M.resolve_profile("helper", nil, opts)
    if not watcher then
      return nil, watcher_err
    end
  end

  return {
    doer = doer,
    watcher = watcher,
    policy = raw_policy,
    max_steps = max_steps,
    doer_inherited = explicit_doer == nil,
    watcher_inherited = explicit_watcher == nil,
  }, nil
end

---Inspect an agent-buffer profile's command arguments for session-resume flags
---that could carry prior conversation history into a fresh-context audit.
---Delegates directly to agent-buffer's authoritative `ab.resume_flags(name)` API.
---@param profile_name string|nil
---@return string[] matched_flags
function M.profile_resume_flags(profile_name)
  if type(profile_name) ~= "string" or profile_name == "" then
    return {}
  end
  local ab = get_ab()
  if ab and type(ab.resume_flags) == "function" then
    return ab.resume_flags(profile_name)
  end
  return {}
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
