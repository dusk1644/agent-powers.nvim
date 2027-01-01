-- Path normalization, state-isolated audit directory resolution, and atomic file writes.

local M = {}

local IS_WINDOWS = vim.fn.has("win32") == 1 or vim.fn.has("win64") == 1

function M.normalize(path)
  local norm = tostring(path or ""):gsub("\\", "/")
  local is_unc = norm:sub(1, 2) == "//"
  norm = norm:gsub("/+", "/")
  if is_unc then
    norm = "/" .. norm
  end
  if norm == "/" or norm:match("^%a:/$") then
    return norm
  end
  return (norm:gsub("/+$", ""))
end

local normalize = M.normalize

---Canonical store key for a project root (case-insensitive on Windows, case-sensitive on POSIX).
---@param path string
---@return string
function M.path_key(path)
  local norm = normalize(path)
  return IS_WINDOWS and norm:lower() or norm
end

function M.state_dir_path()
  local override = vim.g.agent_powers_state_dir
  if type(override) == "string" and override ~= "" then
    return normalize(override)
  end
  return normalize(vim.fn.stdpath("state") .. "/agent-powers")
end

function M.state_dir()
  local dir = M.state_dir_path()
  if vim.fn.isdirectory(dir) == 0 then
    vim.fn.mkdir(dir, "p")
  end
  return dir
end

---Read-only isolated audit report directory for a project root under `stdpath("state")/agent-powers/audits/<hash>`.
---Does not create directories on disk so dry-run planning remains side-effect-free.
---@param root string
---@return string
function M.audit_dir_path(root)
  local key = M.path_key(root)
  return M.state_dir_path() .. "/audits/" .. vim.fn.sha256(key):sub(1, 16)
end

---Read-only isolated latchkey handoff log directory for a project root under
---`stdpath("state")/agent-powers/latchkey/<hash>`. Side-effect-free for dry-run planning.
---@param root string
---@return string
function M.latchkey_dir_path(root)
  local key = M.path_key(root)
  return M.state_dir_path() .. "/latchkey/" .. vim.fn.sha256(key):sub(1, 16)
end

---Resolve project root (nearest .git upward or cwd).
---@param start_path? string
---@return string
function M.project_root(start_path)
  local base = normalize(start_path or vim.fn.getcwd())
  local found = vim.fs.find(".git", { path = base, upward = true })
  if found and found[1] then
    return normalize(vim.fs.dirname(found[1]))
  end
  return base
end

---Atomically write `data` (string or string[]) to `path` via sibling temp file + rename.
---Retries transient rename contention (e.g. Windows antivirus/concurrent reader) and never falls back
---to non-atomic direct truncation on failure.
---@param path string
---@param data string|string[]
---@return boolean ok, string|nil err
function M.write_file_atomic(path, data)
  local uv = vim.uv or vim.loop
  local payload = type(data) == "table" and (table.concat(data, "\n") .. "\n") or tostring(data or "")
  local tmp = path .. ".tmp-" .. tostring(uv.hrtime()) .. "-" .. tostring(vim.fn.getpid())
  local fd, open_err = uv.fs_open(tmp, "w", 420)
  if not fd then
    return false, tostring(open_err)
  end
  local offset = 0
  local total = #payload
  while offset < total do
    local chunk = offset == 0 and payload or payload:sub(offset + 1)
    local written, w_err = uv.fs_write(fd, chunk, offset)
    if not written or written <= 0 then
      uv.fs_close(fd)
      pcall(uv.fs_unlink, tmp)
      return false, tostring(w_err or "short write")
    end
    offset = offset + written
  end
  uv.fs_close(fd)

  local last_err = nil
  for attempt = 1, 5 do
    local ok_ren, ren_err = uv.fs_rename(tmp, path)
    if ok_ren then
      return true, nil
    end
    last_err = ren_err
    if attempt < 5 and type(uv.sleep) == "function" then
      uv.sleep(10 * attempt)
    end
  end
  pcall(uv.fs_unlink, tmp)
  return false, tostring(last_err or "atomic rename failed")
end

return M
