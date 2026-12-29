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

---Inspect an agent-buffer profile's command arguments for session-resume flags
---that could carry prior conversation history into a fresh-context audit.
---Strictly uses agent-buffer's public `ab.profile(name)` API.
---@param profile_name string|nil
---@return string[] matched_flags
function M.profile_resume_flags(profile_name)
  if type(profile_name) ~= "string" or profile_name == "" then
    return {}
  end
  local ab = get_ab()
  if not ab or type(ab.profile) ~= "function" then
    return {}
  end
  local prof = ab.profile(profile_name)
  if type(prof) ~= "table" or type(prof.cmd) ~= "table" then
    return {}
  end
  local flags = {}
  local seen = {}
  for i = 2, #prof.cmd do
    local arg = tostring(prof.cmd[i] or "")
    local low = arg:lower()
    local next_arg = tostring(prof.cmd[i + 1] or "")
    local is_bare_continue = low == "-c" and (next_arg == "" or next_arg:match("^%-") ~= nil)
    if is_bare_continue
      or low == "-r"
      or low == "--continue"
      or low == "--resume"
      or low == "resume"
      or low == "--last"
      or low:match("^%-%-resume=")
      or low:match("^%-%-continue=")
    then
      if not seen[arg] then
        seen[arg] = true
        flags[#flags + 1] = arg
      end
    end
  end
  return flags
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
