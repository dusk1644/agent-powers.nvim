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
    if not vim.tbl_contains(runnable, explicit) then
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
    local fallback = (default_prof and vim.tbl_contains(runnable, default_prof)) and default_prof or runnable[1]
    return fallback, "single-profile fallback: using fresh-context session on " .. fallback .. " (no alternate CLI profile available)"
  end

  if default_prof and vim.tbl_contains(runnable, default_prof) then
    return default_prof, nil
  end
  return runnable[1], nil
end

---Resolve a runnable CLI Agent profile for a 1-to-1 background dialog Watcher.
---Precedence:
---  1. Explicit `opts.watcher` / `opts.watch.watcher` / `config.options.watch.watcher`
---  2. Explicit `roles.helper` (from `opts.roles` or `config.options.roles`)
---  3. First runnable profile NOT in `avoid_profiles` (heterogeneous default without hardcoding a CLI)
---  4. `default_profile` (if runnable) or `runnable[1]` (single-CLI fallback)
---@param avoid_profiles? string|string[]
---@param opts? { watcher?: string, watch?: table, roles?: table }
---@return string|nil profile, string|nil err
function M.resolve_watcher(avoid_profiles, opts)
  opts = opts or {}
  local cfg_w = type(config.options.watch) == "table" and config.options.watch or {}
  local ov_w = type(opts.watch) == "table" and opts.watch or {}
  local roles_cfg = type(opts.roles) == "table" and opts.roles or (config.options.roles or {})

  local runnable, default_prof = M.available_profiles()
  if #runnable == 0 then
    return nil, "no runnable CLI Agent profile found for watcher"
  end

  local explicit_watcher = (type(opts.watcher) == "string" and opts.watcher ~= "") and opts.watcher
    or ((type(ov_w.watcher) == "string" and ov_w.watcher ~= "") and ov_w.watcher)
    or ((type(cfg_w.watcher) == "string" and cfg_w.watcher ~= "") and cfg_w.watcher or nil)
  if explicit_watcher then
    if not vim.tbl_contains(runnable, explicit_watcher) then
      return nil, ("configured profile '%s' for dialog watcher is not runnable"):format(explicit_watcher)
    end
    return explicit_watcher, nil
  end

  local explicit_helper = (type(roles_cfg.helper) == "string" and roles_cfg.helper ~= "") and roles_cfg.helper or nil
  if explicit_helper then
    if not vim.tbl_contains(runnable, explicit_helper) then
      return nil, ("configured profile '%s' for role 'helper' is not runnable"):format(explicit_helper)
    end
    return explicit_helper, nil
  end

  local avoid_set = {}
  if type(avoid_profiles) == "string" and avoid_profiles ~= "" then
    avoid_set[avoid_profiles] = true
  elseif type(avoid_profiles) == "table" then
    for _, p in ipairs(avoid_profiles) do
      if type(p) == "string" and p ~= "" then
        avoid_set[p] = true
      end
    end
  end

  if default_prof and vim.tbl_contains(runnable, default_prof) and not avoid_set[default_prof] then
    return default_prof, nil
  end
  for _, name in ipairs(runnable) do
    if not avoid_set[name] then
      return name, nil
    end
  end
  if default_prof and vim.tbl_contains(runnable, default_prof) then
    return default_prof, nil
  end
  return runnable[1], nil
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
