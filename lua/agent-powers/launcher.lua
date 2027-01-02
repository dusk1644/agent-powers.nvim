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

---Format the shortest native Skill invocation for `cli_profile`.
---When `mode` (`"simple"` | `"preset"`) is supplied, includes `[...]` inline so both the user
---and Agent see the exact collaboration posture immediately.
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
  local allow_tag = (not def) or def.supports_mode ~= false
  if allow_tag and (mode == "preset" or mode == "simple") then
    tag = "[" .. mode .. "]"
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

---Launch a workflow using a concise CLI-native Skill invocation (`/sdd`, `$sdd`, `/audit`, `/wiki`).
---@param workflow string
---@param opts? { root?: string, mode?: string, profile?: string, roles?: table, cli?: string, args?: string, fresh?: boolean, reuse?: boolean, submit?: boolean, dry_run?: boolean, win?: integer }
---@return integer|nil bufnr, string|nil err, table|nil plan
function M.launch(workflow, opts)
  opts = opts or {}
  local def, def_err = config.get_workflow(workflow)
  if not def then
    local msg = def_err or ("unknown workflow '%s'"):format(tostring(workflow))
    vim.notify("agent-powers: " .. msg, vim.log.levels.ERROR)
    return nil, msg, nil
  end
  workflow = def.name

  local root = state.normalize(opts.root or state.project_root())
  local role = def.role
  local is_fresh = def.fresh == true or opts.fresh == true
  local active_profile = tostring(opts.profile or config.options.profile or "collaborative")
  local resolve_opts = {
    roles = opts.roles,
    profile = active_profile,
  }

  local main_cli = runtime.resolve_profile("main", nil, resolve_opts)
  local avoid_for_auditor = (active_profile ~= "solo") and main_cli or nil
  local cli_profile, prof_note
  local mode = def.supports_mode == false and "simple" or M.effective_mode(workflow, opts.mode)

  if type(opts.cli) == "string" and opts.cli ~= "" then
    cli_profile = opts.cli
  elseif role == "auditor" then
    cli_profile, prof_note = runtime.resolve_profile("auditor", avoid_for_auditor, resolve_opts)
  else
    cli_profile, prof_note = runtime.resolve_profile(role, nil, resolve_opts)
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
    AVIM_USER_WORKFLOWS_DIR = config.user_workflows_dir(),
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

  local should_submit = opts.submit == true
  local invoke = M.format_invoke(workflow, cli_profile, opts.args, mode)
  local plan = {
    workflow = workflow,
    skill = def.skill,
    mode = mode,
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
        ("agent-powers: profile '%s' (%s) includes session-resume flag(s) (%s); stripped automatically for fresh-context session"):format(
          tostring(cli_profile),
          tostring(workflow),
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

  if opts.defer_insert ~= true and #vim.api.nvim_list_uis() > 0 then
    pcall(vim.cmd, "startinsert")
  end
  return bufnr, nil, plan
end

return M
