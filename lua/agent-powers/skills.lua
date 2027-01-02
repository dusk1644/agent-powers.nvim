-- Built-in Skill discovery and safe link/sync installer.
-- Discovers agent-powers built-in skills (`sdd`, `audit`, `wiki`, `workflow`, `engineering-principles`)
-- plus sibling/loaded agent-buffer runtime skills (`buffer`), targeting detected CLI Agent
-- skill roots cleanly without silently overwriting user-modified SKILL.md files.

local config = require("agent-powers.config")
local paths = require("agent-powers.paths")
local runtime = require("agent-powers.runtime")
local state = require("agent-powers.state")

local M = {}

local normalize = state.normalize

local function read_binary(path)
  local uv = vim.uv or vim.loop
  local fd = uv.fs_open(path, "r", 438)
  if not fd then
    return nil
  end
  local stat = uv.fs_fstat(fd)
  local data = stat and stat.size > 0 and uv.fs_read(fd, stat.size, 0) or ""
  uv.fs_close(fd)
  return data
end

local write_atomic = state.write_file_atomic

local function scan_skills_in(dir)
  local norm_dir = (type(dir) == "string" and dir ~= "") and normalize(dir) or nil
  if not norm_dir or vim.fn.isdirectory(norm_dir) ~= 1 then
    return {}
  end
  local matches = vim.fn.glob(norm_dir .. "/*/SKILL.md", false, true)
  table.sort(matches)
  local out = {}
  for _, file in ipairs(matches) do
    local norm = normalize(file)
    local name = vim.fs.basename(vim.fs.dirname(norm))
    if name and name ~= "" then
      out[#out + 1] = {
        name = name,
        source = norm,
      }
    end
  end
  return out
end

---Resolve the root directory of agent-powers.nvim.
---@return string
function M.plugin_root()
  return paths.plugin_root_from_source(debug.getinfo(1, "S").source, "lua/agent-powers/skills.lua")
    or normalize(vim.fn.getcwd())
end

---Resolve the root directory of agent-buffer.nvim when loaded or installed as a sibling.
---@return string|nil
function M.runtime_root()
  local ok_ab, ab = pcall(require, "agent-buffer")
  if ok_ab and type(ab) == "table" and type(ab.setup) == "function" then
    local info = debug.getinfo(ab.setup, "S")
    local root = info and paths.plugin_root_from_source(info.source, "lua/agent-buffer/init.lua") or nil
    if root and vim.fn.isdirectory(root .. "/skills") == 1 then
      return root
    end
  end
  local sibling = normalize(vim.fs.dirname(M.plugin_root()) .. "/agent-buffer.nvim")
  if vim.fn.isdirectory(sibling .. "/skills") == 1 then
    return sibling
  end
  return nil
end

---List built-in skills shipped directly with agent-powers.nvim.
---@return { name: string, source: string }[]
function M.builtin()
  return scan_skills_in(M.plugin_root() .. "/skills")
end

---List runtime skills shipped by agent-buffer.nvim (e.g. `buffer`).
---@return { name: string, source: string }[]
function M.runtime_skills()
  local ab_root = M.runtime_root()
  if not ab_root then
    return {}
  end
  return scan_skills_in(ab_root .. "/skills")
end

---List skills declared in configured `extra_skill_dirs` (e.g. host skills like `avim`).
---@return { name: string, source: string }[]
function M.extra_dir_skills()
  local dirs = type(config.options.extra_skill_dirs) == "table" and config.options.extra_skill_dirs or {}
  local out = {}
  for _, dir in ipairs(dirs) do
    for _, sk in ipairs(scan_skills_in(dir)) do
      out[#out + 1] = sk
    end
  end
  return out
end

---List skills discovered from declarative User Workflows (`<user_workflows_dir>/<name>/SKILL.md`).
---@return { name: string, source: string }[]
function M.user_workflow_skills()
  local res = config.validate_user_workflows()
  local out = {}
  for _, wf in ipairs(res.ordered or {}) do
    if type(wf.skill) == "string" and type(wf.skill_path) == "string" then
      out[#out + 1] = {
        name = wf.skill,
        source = wf.skill_path,
      }
    end
  end
  return out
end

---List skills to install (bundled, runtime, configured extra dirs, and user workflows).
---@param opts? { include_runtime?: boolean, include_extra?: boolean, include_user?: boolean, only?: string|string[], extra_skills?: { name: string, source: string }[] }
---@return { name: string, source: string }[]
function M.collect(opts)
  opts = opts or {}
  local seen = {}
  local out = {}
  local function push(list)
    for _, sk in ipairs(list or {}) do
      if type(sk) == "table" and type(sk.name) == "string" and sk.name ~= "" and not seen[sk.name] then
        seen[sk.name] = true
        out[#out + 1] = sk
      end
    end
  end
  push(M.builtin())
  if opts.include_runtime ~= false then
    push(M.runtime_skills())
  end
  if opts.include_extra ~= false then
    push(M.extra_dir_skills())
  end
  if opts.include_user ~= false then
    push(M.user_workflow_skills())
  end
  if type(opts.extra_skills) == "table" then
    push(opts.extra_skills)
  end

  if opts.only ~= nil then
    local allow = {}
    if type(opts.only) == "string" then
      allow[opts.only] = true
    elseif type(opts.only) == "table" then
      for _, n in ipairs(opts.only) do
        allow[n] = true
      end
    end
    local filtered = {}
    for _, sk in ipairs(out) do
      if allow[sk.name] then
        filtered[#filtered + 1] = sk
      end
    end
    return filtered
  end
  return out
end

local function profile_skill_dir(profile_name)
  if type(profile_name) ~= "string" or profile_name == "" then
    return nil
  end
  local ok_ab, ab = pcall(require, "agent-buffer")
  if ok_ab and type(ab) == "table" and type(ab.profile) == "function" then
    local prof = ab.profile(profile_name)
    if type(prof) == "table" and type(prof.skill_dir) == "string" and prof.skill_dir ~= "" then
      return normalize(vim.fn.expand(prof.skill_dir))
    end
  end
  return nil
end

---Target skill directories for each scope.
---`"detected"` scans installed CLI Agents (via `agent-buffer.runnable_profiles()` and each
---profile's `skill_dir` metadata) plus existing user CLI config roots so skills are installed
---for every active CLI without hardcoding CLI lists or creating unused home directories.
---@param scope? "detected"|"all"|"agents"|"claude"|"gemini"|"project"
---@param project_root? string
---@return { scope: string, dir: string }[]
function M.targets(scope, project_root)
  scope = (type(scope) == "string" and vim.trim(scope) ~= "") and vim.trim(scope) or "detected"
  local home_agents = normalize(vim.fn.expand("~/.agents/skills"))
  local home_claude = normalize(vim.fn.expand("~/.claude/skills"))
  local home_gemini = normalize(vim.fn.expand("~/.gemini/config/skills"))
  local proj_agents = normalize((project_root or vim.fn.getcwd()) .. "/.agents/skills")

  if scope == "agents" then
    return { { scope = "agents", dir = home_agents } }
  elseif scope == "claude" then
    return { { scope = "claude", dir = home_claude } }
  elseif scope == "gemini" then
    return { { scope = "gemini", dir = home_gemini } }
  elseif scope == "project" then
    return { { scope = "project", dir = proj_agents } }
  elseif scope == "all" then
    return {
      { scope = "agents", dir = home_agents },
      { scope = "claude", dir = home_claude },
      { scope = "gemini", dir = home_gemini },
    }
  elseif scope ~= "detected" then
    vim.notify(
      ("agent-powers: unknown skill scope '%s' (expected detected|all|agents|claude|gemini|project)"):format(scope),
      vim.log.levels.WARN
    )
    return {}
  end

  local out = {}
  local seen = {}
  local key_agents = state.path_key(home_agents)
  local key_claude = state.path_key(home_claude)
  local key_gemini = state.path_key(home_gemini)

  local function push_target(label, dir)
    local k = state.path_key(dir)
    if not seen[k] then
      seen[k] = true
      out[#out + 1] = { scope = label, dir = dir }
    end
  end

  if vim.fn.isdirectory(normalize(vim.fn.expand("~/.agents"))) == 1 then
    push_target("agents", home_agents)
  end
  if vim.fn.isdirectory(normalize(vim.fn.expand("~/.claude"))) == 1 then
    push_target("claude", home_claude)
  end
  if vim.fn.isdirectory(normalize(vim.fn.expand("~/.gemini/config"))) == 1 then
    push_target("gemini", home_gemini)
  end

  local runnable = runtime.available_profiles() or {}
  for _, name in ipairs(runnable) do
    local dir = profile_skill_dir(name) or home_agents
    local k = state.path_key(dir)
    local label = name
    if k == key_agents then
      label = "agents"
    elseif k == key_claude then
      label = "claude"
    elseif k == key_gemini then
      label = "gemini"
    end
    push_target(label, dir)
  end

  if #out == 0 then
    out[1] = { scope = "agents", dir = home_agents }
  end
  return out
end

---Return the primary skill directory read by a specific CLI profile (data-driven via `profile.skill_dir`).
---@param profile_name? string
---@param project_root? string
---@return string
function M.target_for_profile(profile_name, project_root)
  local declared = profile_skill_dir(profile_name)
  if declared then
    return declared
  end
  return M.targets("agents", project_root)[1].dir
end

local function resolve_target_dirs(opts)
  local dirs = {}
  if type(opts.target_dirs) == "table" and #opts.target_dirs > 0 then
    for _, d in ipairs(opts.target_dirs) do
      dirs[#dirs + 1] = normalize(d)
    end
  else
    for _, t in ipairs(M.targets(opts.scope, opts.project_root)) do
      dirs[#dirs + 1] = t.dir
    end
  end
  return dirs
end

local function copy_references(src_dir, dest_dir)
  local src_refs = src_dir .. "/references"
  if vim.fn.isdirectory(src_refs) ~= 1 then
    return
  end
  local dst_refs = dest_dir .. "/references"
  pcall(vim.fn.mkdir, dst_refs, "p")
  for _, rf in ipairs(vim.fn.glob(src_refs .. "/*", false, true)) do
    if vim.fn.filereadable(rf) == 1 then
      local rdata = read_binary(rf)
      if rdata then
        write_atomic(dst_refs .. "/" .. vim.fs.basename(rf), rdata)
      end
    end
  end
end

---Sync built-in SKILL.md files safely.
---Skips existing files with differing content unless opts.force == true (which backs up first).
---@param opts? { scope?: string, target_dirs?: string[], project_root?: string, force?: boolean, include_runtime?: boolean, only?: string|string[], extra_skills?: table[] }
---@return { copied: integer, skipped: integer, conflicts: string[], failed: string[], backed_up: string[], targets: string[], skills: string[] }
function M.sync(opts)
  opts = opts or {}
  local skills = M.collect(opts)
  local dirs = resolve_target_dirs(opts)

  local copied = 0
  local skipped = 0
  local conflicts = {}
  local failed = {}
  local backed_up = {}
  local skill_names = {}
  for _, sk in ipairs(skills) do
    skill_names[#skill_names + 1] = sk.name
  end

  for _, target_root in ipairs(dirs) do
    for _, skill in ipairs(skills) do
      local dest_dir = target_root .. "/" .. skill.name
      local dest_file = dest_dir .. "/SKILL.md"
      local src_data = read_binary(skill.source) or ""
      local dst_data = vim.fn.filereadable(dest_file) == 1 and read_binary(dest_file) or nil

      if dst_data ~= nil and dst_data == src_data then
        skipped = skipped + 1
      elseif dst_data ~= nil and dst_data ~= src_data and not opts.force then
        conflicts[#conflicts + 1] = dest_file
      else
        if vim.fn.isdirectory(dest_dir) == 0 then
          pcall(vim.fn.mkdir, dest_dir, "p")
        end
        local backup_ok = true
        if dst_data ~= nil and opts.force then
          local bak = dest_file .. ".bak." .. os.date("%Y%m%d%H%M%S")
          if write_atomic(bak, dst_data) then
            backed_up[#backed_up + 1] = bak
          else
            backup_ok = false
            failed[#failed + 1] = dest_file
          end
        end
        if backup_ok then
          if write_atomic(dest_file, src_data) then
            copied = copied + 1
            copy_references(normalize(vim.fs.dirname(skill.source)), dest_dir)
          else
            failed[#failed + 1] = dest_file
          end
        end
      end
    end
  end

  return {
    copied = copied,
    skipped = skipped,
    conflicts = conflicts,
    failed = failed,
    backed_up = backed_up,
    targets = dirs,
    skills = skill_names,
  }
end

local function realpath_norm(p)
  local uv = vim.uv or vim.loop
  local rp = uv and uv.fs_realpath(p) or nil
  return rp and normalize(rp) or nil
end

---Link built-in skill directories into target CLI skill roots as live Junctions (Windows)
---or Symlinks (POSIX) so editing the canonical `SKILL.md` updates every CLI Agent at once.
---Never silently overwrites existing user directories unless `opts.force == true`.
---@param opts? { scope?: string, target_dirs?: string[], project_root?: string, force?: boolean, include_runtime?: boolean, only?: string|string[], extra_skills?: table[] }
---@return { linked: integer, skipped: integer, conflicts: string[], failed: string[], backed_up: string[], pruned: string[], fallback_copied: integer, targets: string[], skills: string[] }
function M.link(opts)
  opts = opts or {}
  local uv = vim.uv or vim.loop
  local skills = M.collect(opts)
  local dirs = resolve_target_dirs(opts)

  local linked = 0
  local skipped = 0
  local fallback_copied = 0
  local conflicts = {}
  local failed = {}
  local backed_up = {}
  local skill_names = {}
  for _, sk in ipairs(skills) do
    skill_names[#skill_names + 1] = sk.name
  end

  local owned_prefixes = {}
  local seen_owned = {}
  local function add_owned(dir)
    if type(dir) ~= "string" or dir == "" then
      return
    end
    local logical = state.path_key(normalize(dir)) .. "/"
    if not seen_owned[logical] then
      seen_owned[logical] = true
      owned_prefixes[#owned_prefixes + 1] = logical
    end
    local real = realpath_norm(dir)
    if type(real) == "string" and real ~= "" then
      local real_key = state.path_key(real) .. "/"
      if not seen_owned[real_key] then
        seen_owned[real_key] = true
        owned_prefixes[#owned_prefixes + 1] = real_key
      end
    end
  end
  add_owned(M.plugin_root() .. "/skills")
  add_owned(config.user_workflows_dir())
  add_owned(type(M.runtime_root()) == "string" and M.runtime_root() ~= "" and (M.runtime_root() .. "/skills") or nil)
  local extra_dirs = type(config.options.extra_skill_dirs) == "table" and config.options.extra_skill_dirs or {}
  for _, dir in ipairs(extra_dirs) do
    add_owned(dir)
  end
  local function is_owned_target(norm_target)
    for _, pref in ipairs(owned_prefixes) do
      if norm_target:sub(1, #pref) == pref then
        return true
      end
    end
    return false
  end
  local pruned = {}

  for _, target_root in ipairs(dirs) do
    if vim.fn.isdirectory(target_root) == 0 then
      pcall(vim.fn.mkdir, target_root, "p")
    else
      -- Sweep dangling links that previously pointed to retired bundled, runtime, or user-workflow skills.
      local scan = uv.fs_scandir(target_root)
      while scan do
        local name, ftype = uv.fs_scandir_next(scan)
        if not name then
          break
        end
        if ftype == "link" or ftype == nil then
          local full = target_root .. "/" .. name
          local st = uv.fs_lstat(full)
          if st and st.type == "link" and realpath_norm(full) == nil then
            local raw_target = uv.fs_readlink(full)
            if type(raw_target) == "string" and raw_target ~= "" then
              local norm_target = state.path_key(normalize(raw_target:gsub("^\\\\%?\\", "")))
              if is_owned_target(norm_target) then
                if uv.fs_unlink(full) or uv.fs_rmdir(full) then
                  pruned[#pruned + 1] = full
                end
              end
            end
          end
        end
      end
    end
    for _, skill in ipairs(skills) do
      local src_dir = normalize(vim.fs.dirname(skill.source))
      local src_real = realpath_norm(src_dir) or src_dir
      local dest_dir = target_root .. "/" .. skill.name
      local lstat = uv.fs_lstat(dest_dir)

      if lstat then
        local dst_real = realpath_norm(dest_dir)
        if dst_real and state.path_key(dst_real) == state.path_key(src_real) then
          skipped = skipped + 1
        elseif lstat.type == "link" and dst_real == nil then
          -- Dangling symlink/junction: remove cleanly so live-link self-heals without blocking launch
          if uv.fs_unlink(dest_dir) or uv.fs_rmdir(dest_dir) then
            lstat = nil
          else
            failed[#failed + 1] = dest_dir
          end
        elseif not opts.force then
          conflicts[#conflicts + 1] = dest_dir
        else
          -- Store forced directory backups outside `<target_root>/*/SKILL.md` so CLI Agents do not discover duplicates.
          local bak_dir = target_root .. "/.backups"
          pcall(vim.fn.mkdir, bak_dir, "p")
          local bak = bak_dir .. "/" .. skill.name .. ".bak." .. os.date("%Y%m%d%H%M%S")
          local ok_mv = uv.fs_rename(dest_dir, bak)
          if ok_mv then
            backed_up[#backed_up + 1] = bak
            lstat = nil
          else
            failed[#failed + 1] = dest_dir
          end
        end
      end

      if not lstat then
        local is_win = vim.fn.has("win32") == 1 or vim.fn.has("win64") == 1
        local flags = is_win and { dir = true, junction = true } or { dir = true }
        local ok_link = uv.fs_symlink(src_dir, dest_dir, flags)
        if ok_link then
          linked = linked + 1
        else
          -- Graceful fallback to atomic copy when filesystem disallows links/junctions
          pcall(vim.fn.mkdir, dest_dir, "p")
          local src_data = read_binary(skill.source) or ""
          local dest_file = dest_dir .. "/SKILL.md"
          if write_atomic(dest_file, src_data) then
            fallback_copied = fallback_copied + 1
            copy_references(src_dir, dest_dir)
          else
            failed[#failed + 1] = dest_file
          end
        end
      end
    end
  end

  return {
    linked = linked,
    skipped = skipped,
    conflicts = conflicts,
    failed = failed,
    backed_up = backed_up,
    pruned = pruned,
    fallback_copied = fallback_copied,
    targets = dirs,
    skills = skill_names,
  }
end

---Check sync status of bundled skills in a target directory.
---@param target_dir string
---@param opts? { include_runtime?: boolean }
---@return { name: string, installed: boolean, up_to_date: boolean, linked: boolean }[]
function M.status(target_dir, opts)
  local root = normalize(target_dir)
  local out = {}
  for _, skill in ipairs(M.collect(opts)) do
    local src_dir = normalize(vim.fs.dirname(skill.source))
    local dest_dir = root .. "/" .. skill.name
    local dest = dest_dir .. "/SKILL.md"
    local installed = vim.fn.filereadable(dest) == 1
    local src_real = realpath_norm(src_dir)
    local dst_real = realpath_norm(dest_dir)
    local is_linked = src_real ~= nil and dst_real ~= nil and state.path_key(src_real) == state.path_key(dst_real)
    local up_to_date = false
    if installed then
      up_to_date = is_linked or (read_binary(skill.source) == read_binary(dest))
    end
    out[#out + 1] = {
      name = skill.name,
      installed = installed,
      up_to_date = up_to_date,
      linked = is_linked,
    }
  end
  return out
end

return M
