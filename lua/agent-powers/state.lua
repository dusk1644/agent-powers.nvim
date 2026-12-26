local config = require("agent-powers.config")

local M = {}

local runs_by_root = nil
local run_history = nil
local id_seq = 0
local MAX_HISTORY_PER_ROOT = 20

local function normalize(path)
  return (path:gsub("\\", "/"):gsub("/+", "/"):gsub("/+$", ""))
end

function M.state_dir()
  local override = vim.g.agent_powers_state_dir
  local dir = (type(override) == "string" and override ~= "")
      and normalize(override)
    or normalize(vim.fn.stdpath("state") .. "/agent-powers")
  if vim.fn.isdirectory(dir) == 0 then
    vim.fn.mkdir(dir, "p")
  end
  return dir
end

local function store_file()
  return M.state_dir() .. "/runs.json"
end

local function history_file()
  return M.state_dir() .. "/history.json"
end

local function load_history()
  if run_history ~= nil then
    return run_history
  end
  run_history = {}
  local file = history_file()
  if vim.fn.filereadable(file) == 0 then
    return run_history
  end
  local ok_read, lines = pcall(vim.fn.readfile, file)
  if not ok_read or not lines or #lines == 0 then
    return run_history
  end
  local ok_json, decoded = pcall(vim.json.decode, table.concat(lines, "\n"))
  if ok_json and type(decoded) == "table" then
    run_history = decoded
  end
  return run_history
end

local function save_history()
  local hist = load_history()
  local ok_enc, encoded = pcall(vim.json.encode, hist)
  if ok_enc then
    pcall(vim.fn.writefile, { encoded }, history_file())
  end
end

local function archive_run(prev)
  if type(prev) ~= "table" or not prev.id then
    return
  end
  local hist = load_history()
  local copy = vim.deepcopy(prev)
  copy.archived_at = os.time()
  if copy.status == "active" or copy.status == "paused" then
    copy.status = "superseded"
  end
  table.insert(hist, 1, copy)

  -- Enforce per-project cap so one busy repository never evicts another project's history
  local counts = {}
  local kept = {}
  for _, item in ipairs(hist) do
    local rkey = item.root and normalize(item.root) or ""
    counts[rkey] = (counts[rkey] or 0) + 1
    if counts[rkey] <= MAX_HISTORY_PER_ROOT then
      kept[#kept + 1] = item
    end
  end
  run_history = kept
  save_history()
end

local function load_store()
  if runs_by_root ~= nil then
    return runs_by_root
  end
  runs_by_root = {}
  local file = store_file()
  if vim.fn.filereadable(file) == 0 then
    return runs_by_root
  end
  local ok_read, lines = pcall(vim.fn.readfile, file)
  if not ok_read or not lines or #lines == 0 then
    return runs_by_root
  end
  local ok_json, decoded = pcall(vim.json.decode, table.concat(lines, "\n"))
  if ok_json and type(decoded) == "table" then
    runs_by_root = decoded
  end
  return runs_by_root
end

---@return boolean ok, string|nil err
local function save_store()
  local store = load_store()
  local ok_enc, encoded = pcall(vim.json.encode, store)
  if not ok_enc then
    local msg = "failed to encode workflow state: " .. tostring(encoded)
    vim.notify("agent-powers: " .. msg, vim.log.levels.ERROR)
    return false, msg
  end
  local ok_write, res = pcall(vim.fn.writefile, { encoded }, store_file())
  if not ok_write or res == -1 then
    local msg = "failed to persist workflow state to " .. store_file()
    vim.notify("agent-powers: " .. msg, vim.log.levels.ERROR)
    return false, msg
  end
  return true, nil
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
    rework_count = 0,
  }

  local store = load_store()
  if store[root] then
    archive_run(store[root])
  end
  store[root] = run
  save_store()
  return run, nil
end

---Get the current run record for a project root (or nil).
---@param root? string
---@return table|nil
function M.get(root)
  local key = normalize(root or M.project_root())
  local store = load_store()
  return store[key]
end

---Persist any mutation to a run record and fire User AgentPowersStageChange.
---@param run table
---@return boolean ok, string|nil err
function M.save(run)
  if not run or not run.root then
    return false, "invalid run"
  end
  run.updated_at = os.time()
  local store = load_store()
  store[normalize(run.root)] = run
  local ok, err = save_store()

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

---Find the run owning a specific agent-buffer bufnr (prefers explicit buffer token; covers active and paused runs).
---@param bufnr integer
---@return table|nil, string|nil
function M.find_by_bufnr(bufnr)
  local store = load_store()
  local tagged_id = vim.api.nvim_buf_is_valid(bufnr) and vim.b[bufnr].agent_powers_run_id or nil
  local tagged_stage = vim.api.nvim_buf_is_valid(bufnr) and vim.b[bufnr].agent_powers_stage or nil

  if tagged_id and tagged_stage then
    for _, run in pairs(store) do
      if run.id == tagged_id and (run.status == "active" or run.status == "paused") then
        local st = run.stages and run.stages[tagged_stage]
        if st and st.bufnr == bufnr then
          return run, tagged_stage
        end
      end
    end
  end

  for _, run in pairs(store) do
    if (run.status == "active" or run.status == "paused") and type(run.stages) == "table" then
      for stage_name, st in pairs(run.stages) do
        if st.bufnr == bufnr then
          return run, stage_name
        end
      end
    end
  end
  return nil, nil
end

---List all stored workflow runs.
---@return table[]
function M.list()
  local store = load_store()
  local out = {}
  for _, run in pairs(store) do
    out[#out + 1] = run
  end
  table.sort(out, function(a, b)
    return (a.updated_at or 0) > (b.updated_at or 0)
  end)
  return out
end

---List archived workflow runs (optionally filtered by project root), newest first.
---@param root? string
---@return table[]
function M.history(root)
  local hist = load_history()
  if not root then
    return vim.deepcopy(hist)
  end
  local key = normalize(root)
  local out = {}
  for _, item in ipairs(hist) do
    if item.root and normalize(item.root) == key then
      out[#out + 1] = vim.deepcopy(item)
    end
  end
  return out
end

---Reset in-memory cache (for tests).
function M._reset_for_test()
  runs_by_root = nil
  run_history = nil
  id_seq = 0
end

return M
