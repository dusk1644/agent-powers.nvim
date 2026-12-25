-- Built-in Skill discovery and safe sync (never silently overwrites user-modified SKILL.md).

local M = {}

local function normalize(path)
  return (path:gsub("\\", "/"):gsub("/+", "/"):gsub("/+$", ""))
end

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

local function write_atomic(dest, data)
  local uv = vim.uv or vim.loop
  local tmp = dest .. ".tmp." .. tostring(uv.hrtime())
  local fd, open_err = uv.fs_open(tmp, "w", 420)
  if not fd then
    return false, tostring(open_err)
  end
  local ok_w, w_err = uv.fs_write(fd, data, 0)
  uv.fs_close(fd)
  if not ok_w then
    pcall(uv.fs_unlink, tmp)
    return false, tostring(w_err)
  end
  local ok_r, r_err = uv.fs_rename(tmp, dest)
  if not ok_r then
    pcall(uv.fs_unlink, tmp)
    return false, tostring(r_err)
  end
  return true, nil
end

---Resolve the root directory of agent-powers.nvim.
---@return string
function M.plugin_root()
  local source = debug.getinfo(1, "S").source
  if source:sub(1, 1) == "@" then
    local file = normalize(vim.fn.fnamemodify(source:sub(2), ":p"))
    local root = file:match("^(.*)/lua/agent%-powers/skills%.lua$")
    if root then
      return root
    end
  end
  return normalize(vim.fn.getcwd())
end

---List built-in skills shipped with agent-powers.nvim.
---@return { name: string, source: string }[]
function M.builtin()
  local base = M.plugin_root() .. "/skills"
  local matches = vim.fn.glob(base .. "/*/SKILL.md", false, true)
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

---Target skill directories for each scope.
---@param scope? "all"|"agents"|"claude"|"project"
---@param project_root? string
---@return { scope: string, dir: string }[]
function M.targets(scope, project_root)
  scope = scope or "all"
  local home_agents = normalize(vim.fn.expand("~/.agents/skills"))
  local home_claude = normalize(vim.fn.expand("~/.claude/skills"))
  local proj_agents = normalize((project_root or vim.fn.getcwd()) .. "/.agents/skills")

  if scope == "agents" then
    return { { scope = "agents", dir = home_agents } }
  elseif scope == "claude" then
    return { { scope = "claude", dir = home_claude } }
  elseif scope == "project" then
    return { { scope = "project", dir = proj_agents } }
  end
  return {
    { scope = "agents", dir = home_agents },
    { scope = "claude", dir = home_claude },
  }
end

---Sync built-in SKILL.md files safely.
---Skips existing files with differing content unless opts.force == true (which backs up first).
---@param opts? { scope?: string, target_dirs?: string[], project_root?: string, force?: boolean }
---@return { copied: integer, skipped: integer, conflicts: string[], backed_up: string[], targets: string[] }
function M.sync(opts)
  opts = opts or {}
  local skills = M.builtin()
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

  local copied = 0
  local skipped = 0
  local conflicts = {}
  local backed_up = {}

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
          vim.fn.mkdir(dest_dir, "p")
        end
        if dst_data ~= nil and opts.force then
          local bak = dest_file .. ".bak." .. os.date("%Y%m%d%H%M%S")
          if write_atomic(bak, dst_data) then
            backed_up[#backed_up + 1] = bak
          end
        end
        if write_atomic(dest_file, src_data) then
          copied = copied + 1
        end
      end
    end
  end

  return {
    copied = copied,
    skipped = skipped,
    conflicts = conflicts,
    backed_up = backed_up,
    targets = dirs,
  }
end

---Check sync status of built-in skills in a target directory.
---@param target_dir string
---@return { name: string, installed: boolean, up_to_date: boolean }[]
function M.status(target_dir)
  local root = normalize(target_dir)
  local out = {}
  for _, skill in ipairs(M.builtin()) do
    local dest = root .. "/" .. skill.name .. "/SKILL.md"
    local installed = vim.fn.filereadable(dest) == 1
    local up_to_date = false
    if installed then
      up_to_date = read_binary(skill.source) == read_binary(dest)
    end
    out[#out + 1] = {
      name = skill.name,
      installed = installed,
      up_to_date = up_to_date,
    }
  end
  return out
end

return M
