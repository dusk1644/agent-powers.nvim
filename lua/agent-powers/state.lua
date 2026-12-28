local config = require("agent-powers.config")

local M = {}

-- Bounded per-root history limits (oldest entries trimmed while preserving monotonic audit_round_seq).
M.MAX_AUDIT_ROUNDS = 50
M.MAX_GATE_OVERRIDES = 50

local runs_cache = {} -- path_key -> { run = table|nil, mtime = string|nil }
local id_seq = 0

local function file_mtime_key(path)
  local uv = vim.uv or vim.loop
  local st = uv and uv.fs_stat(path) or nil
  if not st or not st.mtime then
    return nil
  end
  return ("%d:%d:%d"):format(st.mtime.sec or 0, st.mtime.nsec or 0, st.size or 0)
end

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

local function runs_dir()
  local dir = M.state_dir() .. "/runs"
  if vim.fn.isdirectory(dir) == 0 then
    vim.fn.mkdir(dir, "p")
  end
  return dir
end

local function legacy_store_file()
  return M.state_dir() .. "/runs.json"
end

local function run_file_for_key(key)
  return runs_dir() .. "/" .. vim.fn.sha256(key):sub(1, 16) .. ".json"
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

local function trim_list_tail(list, max_len)
  if type(list) ~= "table" or #list <= max_len then
    return
  end
  local drop = #list - max_len
  for i = 1, max_len do
    list[i] = list[i + drop]
  end
  for i = max_len + 1, #list do
    list[i] = nil
  end
end

local function trim_run_history(run)
  if type(run) ~= "table" then
    return
  end
  trim_list_tail(run.audit_rounds, M.MAX_AUDIT_ROUNDS)
  trim_list_tail(run.gate_overrides, M.MAX_GATE_OVERRIDES)
end

local function pid_is_alive(pid)
  if type(pid) ~= "number" or pid <= 0 then
    return false
  end
  local uv = vim.uv or vim.loop
  if not uv or type(uv.kill) ~= "function" then
    return false
  end
  -- libuv uv.kill(pid, 0) returns `0` when alive, or `nil, err_msg, err_name` ("ESRCH" / "EPERM") without throwing.
  local ok, res, _, err_name = pcall(uv.kill, pid, 0)
  if not ok then
    return false
  end
  if res ~= nil then
    return true
  end
  return err_name == "EPERM"
end

local function reconcile_run(run)
  local changed = false
  local my_pid = vim.fn.getpid()
  if type(run) == "table" and (run.status == "active" or run.status == "paused") and type(run.stages) == "table" then
    for stage_name, st in pairs(run.stages) do
      if type(st) == "table" and st.status == "running" then
        local owned_by_other_live_nvim = type(st.owner_pid) == "number"
          and st.owner_pid ~= my_pid
          and pid_is_alive(st.owner_pid)
        if not owned_by_other_live_nvim then
          local ok_ab, ab = pcall(require, "agent-buffer")
          local valid_buf = type(st.bufnr) == "number" and vim.api.nvim_buf_is_valid(st.bufnr)
          local same_run = valid_buf
            and vim.b[st.bufnr].agent_powers_run_id == run.id
            and vim.b[st.bufnr].agent_powers_stage == stage_name
          local info = (same_run and ok_ab and type(ab.status) == "function") and ab.status(st.bufnr) or nil
          local live = type(info) == "table" and info.status == "running"
          if not live then
            st.status = "needs_attention"
            st.bufnr = nil
            st.owner_pid = nil
            st.note = "previous session exited while stage was running — run :AgentPowersRun or :AgentPowersMarkReady"
            changed = true
          end
        end
      end
    end
  end
  return changed
end

---Read the persisted run record directly from disk, bypassing the mtime cache.
---@param file string
---@return table|nil
local function read_run_file(file)
  if vim.fn.filereadable(file) == 0 then
    return nil
  end
  local ok_read, lines = pcall(vim.fn.readfile, file)
  if not ok_read or not lines or #lines == 0 then
    return nil
  end
  local ok_json, decoded = pcall(vim.json.decode, table.concat(lines, "\n"))
  if not ok_json or type(decoded) ~= "table" then
    return nil
  end
  return decoded
end

local function write_run_file(key, run)
  trim_run_history(run)
  local file = run_file_for_key(key)
  local prev_revision = run.revision
  run.revision = (tonumber(prev_revision) or 0) + 1
  local ok_enc, encoded = pcall(vim.json.encode, run)
  if not ok_enc then
    run.revision = prev_revision
    return false, "failed to encode workflow state: " .. tostring(encoded)
  end
  local ok_w, w_err = M.write_file_atomic(file, { encoded })
  if not ok_w then
    run.revision = prev_revision
    return false, ("failed to persist workflow state to %s: %s"):format(file, tostring(w_err))
  end
  runs_cache[key] = { run = run, mtime = file_mtime_key(file) }
  return true, nil
end

local function backup_corrupt_file(file, lines)
  local bak = file .. ".corrupt-" .. os.date("%Y%m%d-%H%M%S")
  pcall(vim.fn.writefile, lines, bak)
  pcall(vim.fn.delete, file)
  vim.notify(
    "agent-powers: corrupted state file backed up to " .. bak .. " before resetting state",
    vim.log.levels.ERROR
  )
end

---One-time migration of legacy shared runs.json into isolated per-project files under runs/<hash>.json.
local function migrate_legacy_store()
  local legacy = legacy_store_file()
  if vim.fn.filereadable(legacy) ~= 1 then
    return
  end
  local ok_read, lines = pcall(vim.fn.readfile, legacy)
  if not ok_read or not lines or #lines == 0 then
    pcall(vim.fn.delete, legacy)
    return
  end
  local ok_json, decoded = pcall(vim.json.decode, table.concat(lines, "\n"))
  if not ok_json or type(decoded) ~= "table" then
    backup_corrupt_file(legacy, lines)
    return
  end
  for k, v in pairs(decoded) do
    if type(v) == "table" and type(v.root) == "string" then
      local canon = M.path_key(v.root ~= "" and v.root or k)
      local target = run_file_for_key(canon)
      if vim.fn.filereadable(target) ~= 1 then
        write_run_file(canon, v)
      end
    end
  end
  pcall(vim.fn.delete, legacy)
end

local function load_run_by_key(key)
  migrate_legacy_store()
  local file = run_file_for_key(key)
  local disk_mtime = file_mtime_key(file)
  local cached = runs_cache[key]
  if cached ~= nil and cached.mtime == disk_mtime then
    return cached.run
  end
  if vim.fn.filereadable(file) == 0 then
    runs_cache[key] = { run = nil, mtime = nil }
    return nil
  end
  local ok_read, lines = pcall(vim.fn.readfile, file)
  if not ok_read or not lines or #lines == 0 then
    runs_cache[key] = { run = nil, mtime = disk_mtime }
    return nil
  end
  local ok_json, decoded = pcall(vim.json.decode, table.concat(lines, "\n"))
  if not ok_json or type(decoded) ~= "table" then
    backup_corrupt_file(file, lines)
    runs_cache[key] = { run = nil, mtime = nil }
    return nil
  end
  if reconcile_run(decoded) then
    write_run_file(key, decoded)
  else
    runs_cache[key] = { run = decoded, mtime = disk_mtime }
  end
  return decoded
end

local function load_all_runs()
  migrate_legacy_store()
  local dir = runs_dir()
  local files = vim.fn.glob(dir .. "/*.json", false, true)
  local out = {}
  for _, file in ipairs(files) do
    local disk_mtime = file_mtime_key(file)
    local hit = nil
    for k, entry in pairs(runs_cache) do
      if type(entry) == "table" and entry.run and run_file_for_key(k) == file and entry.mtime == disk_mtime then
        hit = entry.run
        break
      end
    end
    if hit then
      out[#out + 1] = hit
    else
      local ok_r, lines = pcall(vim.fn.readfile, file)
      if ok_r and lines and #lines > 0 then
        local ok_j, decoded = pcall(vim.json.decode, table.concat(lines, "\n"))
        if ok_j and type(decoded) == "table" and type(decoded.root) == "string" then
          local key = M.path_key(decoded.root)
          if reconcile_run(decoded) then
            write_run_file(key, decoded)
          else
            runs_cache[key] = { run = decoded, mtime = disk_mtime }
          end
          out[#out + 1] = decoded
        end
      end
    end
  end
  return out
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

---Create a fresh workflow run record for a project root.
---@param root string
---@param goal string
---@param workflow_name? string
---@return table|nil run, string|nil err
function M.create_run(root, goal, workflow_name)
  root = normalize(root)
  local wf, wf_err = config.get_workflow(workflow_name)
  if not wf then
    return nil, wf_err
  end

  local stages = {}
  local stage_order = {}
  for _, def in ipairs(wf.stages) do
    stage_order[#stage_order + 1] = def.name
    stages[def.name] = {
      status = "pending", -- pending | running | awaiting_approval | approved | needs_attention
      profile = nil,
      bufnr = nil,
      round = 0,
      snapshot = nil,
      angle = nil,
      started_at = nil,
      finished_at = nil,
      note = nil,
    }
  end

  local uv = vim.uv or vim.loop
  id_seq = id_seq + 1
  local usec = math.floor((uv.hrtime() % 1000000000) / 1000)

  local run = {
    id = ("wf-%d-%06d-%03d"):format(os.time(), usec, id_seq),
    workflow = wf.name,
    workflow_description = wf.description,
    root = root,
    goal = goal or "",
    stage = stage_order[1],
    stage_order = stage_order,
    stage_defs = vim.deepcopy(wf.stages),
    status = "active", -- active | paused | done | aborted
    created_at = os.time(),
    updated_at = os.time(),
    stages = stages,
    audit_rounds = {},
    audit_round_seq = 0,
    rework_count = 0,
  }

  local key = M.path_key(root)
  local ok_save, save_err = write_run_file(key, run)
  if not ok_save then
    vim.notify("agent-powers: " .. tostring(save_err), vim.log.levels.ERROR)
    return nil, save_err
  end
  return run, nil
end

---Get the current run record for a project root (or nil).
---@param root? string
---@return table|nil
function M.get(root)
  local key = M.path_key(root or M.project_root())
  return load_run_by_key(key)
end

---Persist any mutation to a run record and fire User AgentPowersStageChange.
---Uses optimistic revision checking so a stale in-memory run cannot silently overwrite
---a newer state file written by another Neovim instance.
---@param run table
---@return boolean ok, string|nil err
function M.save(run)
  if not run or not run.root then
    return false, "invalid run"
  end
  local key = M.path_key(run.root)
  local disk_run = read_run_file(run_file_for_key(key))
  if disk_run and (disk_run.id ~= run.id or (tonumber(disk_run.revision) or 0) ~= (tonumber(run.revision) or 0)) then
    runs_cache[key] = nil
    local conflict = "workflow state changed on disk since it was loaded (another Neovim instance modified it); reload with :AgentPowersStatus and retry"
    vim.notify("agent-powers: " .. conflict, vim.log.levels.ERROR)
    return false, conflict
  end
  run.updated_at = os.time()
  local ok, err = write_run_file(key, run)
  if not ok then
    runs_cache[key] = nil
    vim.notify("agent-powers: " .. tostring(err), vim.log.levels.ERROR)
    return false, err
  end

  vim.api.nvim_exec_autocmds("User", {
    pattern = "AgentPowersStageChange",
    data = {
      id = run.id,
      root = run.root,
      stage = run.stage,
      status = run.status,
      stage_status = run.stages and run.stages[run.stage] and run.stages[run.stage].status or nil,
    },
  })
  return ok, err
end

local function match_bufnr_in_runs(runs, bufnr, tagged_id, tagged_stage)
  if tagged_id and tagged_stage then
    for _, run in ipairs(runs) do
      if run.id == tagged_id and (run.status == "active" or run.status == "paused") then
        local st = run.stages and run.stages[tagged_stage]
        if st and st.bufnr == bufnr then
          return run, tagged_stage
        end
      end
    end
  end

  -- Prefer an actively running stage (or current stage) when multiple continuous stages share a bufnr
  local fallback_run, fallback_stage = nil, nil
  for _, run in ipairs(runs) do
    if (run.status == "active" or run.status == "paused") and type(run.stages) == "table" then
      for stage_name, st in pairs(run.stages) do
        if st.bufnr == bufnr then
          if st.status == "running" then
            return run, stage_name
          end
          if not fallback_run or stage_name == run.stage then
            fallback_run, fallback_stage = run, stage_name
          end
        end
      end
    end
  end
  return fallback_run, fallback_stage
end

---Find the run owning a specific agent-buffer bufnr (prefers explicit buffer token; covers active and paused runs).
---Checks the in-memory run cache first so closing unrelated file buffers never scans disk.
---@param bufnr integer
---@return table|nil, string|nil
function M.find_by_bufnr(bufnr)
  local tagged_id = vim.api.nvim_buf_is_valid(bufnr) and vim.b[bufnr].agent_powers_run_id or nil
  local tagged_stage = vim.api.nvim_buf_is_valid(bufnr) and vim.b[bufnr].agent_powers_stage or nil

  local cached_runs = {}
  for _, entry in pairs(runs_cache) do
    if type(entry) == "table" and type(entry.run) == "table" then
      cached_runs[#cached_runs + 1] = entry.run
    end
  end
  if #cached_runs > 0 then
    local r, s = match_bufnr_in_runs(cached_runs, bufnr, tagged_id, tagged_stage)
    if r then
      return r, s
    end
  end

  if not tagged_id then
    return nil, nil
  end
  return match_bufnr_in_runs(load_all_runs(), bufnr, tagged_id, tagged_stage)
end

---List all stored workflow runs.
---@return table[]
function M.list()
  local out = load_all_runs()
  table.sort(out, function(a, b)
    return (a.updated_at or 0) > (b.updated_at or 0)
  end)
  return out
end

---Reset in-memory cache (for tests).
function M._reset_for_test()
  runs_cache = {}
  id_seq = 0
end

return M
