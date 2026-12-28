-- Thin bridge to agent-buffer.nvim (Stable Runtime).
-- Reuses live continuous Agent buffers across non-fresh-context stages via ab.send(),
-- and always spawns brand-new zero-history buffers via ab.spawn() for fresh-context audit rounds.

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
---When `avoid_profile` is set (e.g., independent auditor avoiding main), prefers a different runnable CLI.
---@param role string
---@param avoid_profile? string
---@return string|nil profile, string|nil note_or_err
function M.resolve_profile(role, avoid_profile)
  local runnable, default_prof = M.available_profiles()
  local roles_cfg = config.options.roles or {}
  local explicit = roles_cfg[role]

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

---Inspect an agent-buffer profile's command arguments for session-resume flags
---that could carry prior conversation history into a fresh-context audit stage.
---Strictly uses agent-buffer's public `ab.profile(name)` API (never imports private config modules).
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
    local is_config_kv = low == "-c" and next_arg:find("=", 1, true) ~= nil
    if (low == "-c" and not is_config_kv)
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

local SNAPSHOT_TIMEOUT_MS = 2500
local MAX_DIFF_BYTES = 1024 * 1024 -- cap diff digest input at 1 MiB so huge dirty repos stay responsive

local function is_timeout_result(res)
  return res ~= nil and (res.code == 124 or (res.code ~= 0 and (res.signal == 15 or res.signal == 9)))
end

local function parse_status_for_snapshot(stdout, is_ignored_path)
  local kept = {}
  local untracked = {}
  local has_tracked_dirty = false
  if type(stdout) ~= "string" or stdout == "" then
    return kept, untracked, has_tracked_dirty
  end
  for line in (stdout:gsub("\r\n", "\n") .. "\n"):gmatch("([^\n]*)\n") do
    if line ~= "" then
      local rel = line:sub(4):gsub('^"', ""):gsub('"$', "")
      if not (is_ignored_path and is_ignored_path(rel)) then
        kept[#kept + 1] = line
        if line:sub(1, 2) == "??" then
          -- Content hashing is bounded to the first 20 untracked files; the status list
          -- above still includes every changed path, so additions/deletions stay visible.
          if #untracked < 20 then
            untracked[#untracked + 1] = rel
          end
        else
          has_tracked_dirty = true
        end
      end
    end
  end
  return kept, untracked, has_tracked_dirty
end

local function finalize_snapshot(root, head, kept, untracked, diff_stdout, diff_total_bytes)
  local dirty = ""
  if #kept > 0 then
    local parts = { table.concat(kept, "\n") }
    if type(diff_stdout) == "string" and diff_stdout ~= "" then
      if type(diff_total_bytes) == "number" and diff_total_bytes > MAX_DIFF_BYTES then
        parts[#parts + 1] = diff_stdout .. "\n[truncated:" .. tostring(diff_total_bytes) .. "]"
      else
        parts[#parts + 1] = diff_stdout
      end
    end
    -- Include bounded content hashes for untracked files so edits inside new files change the digest
    local uv = vim.uv or vim.loop
    for _, urel in ipairs(untracked) do
      local abs = root .. "/" .. urel
      local st_fs = uv and uv.fs_stat(abs) or nil
      if st_fs and st_fs.type == "file" then
        if st_fs.size <= 32768 then
          local fd = uv.fs_open(abs, "r", 438)
          if fd then
            local data = st_fs.size > 0 and uv.fs_read(fd, st_fs.size, 0) or ""
            uv.fs_close(fd)
            parts[#parts + 1] = "??:" .. urel .. ":" .. vim.fn.sha256(data or "")
          end
        else
          parts[#parts + 1] = ("??:%s:sz=%d:mt=%d.%d"):format(
            urel,
            st_fs.size,
            st_fs.mtime and st_fs.mtime.sec or 0,
            st_fs.mtime and st_fs.mtime.nsec or 0
          )
        end
      end
    end
    local digest = vim.fn.sha256(table.concat(parts, "\n--\n")):sub(1, 6)
    dirty = "-dirty-" .. digest
  end
  if head then
    return head .. dirty
  end
  return dirty ~= "" and ("unborn" .. dirty) or "unborn-clean"
end

local function resolve_git_exe()
  local git_exe = vim.fn.executable("git") == 1 and vim.fn.exepath("git") or nil
  if not git_exe or git_exe == "" then
    return nil
  end
  return git_exe
end

---Single sync/async Git dispatch helper (avoids maintaining twin snapshot pipelines).
---When `max_bytes` is set, captures stdout via a bounded collector so giant diffs never blow up memory.
local function run_git(git_exe, root, args, timeout, max_bytes, cb)
  local cmd = { git_exe, "-C", root }
  for _, a in ipairs(args) do
    cmd[#cmd + 1] = a
  end

  local sys_opts = { text = true, timeout = timeout }
  local chunks, captured, total_bytes = {}, 0, 0
  if max_bytes then
    sys_opts.stdout = function(_, data)
      if type(data) ~= "string" or data == "" then
        return
      end
      total_bytes = total_bytes + #data
      if captured < max_bytes then
        local remain = max_bytes - captured
        local slice = #data <= remain and data or data:sub(1, remain)
        chunks[#chunks + 1] = slice
        captured = captured + #slice
      end
    end
  end

  local function finish_res(res)
    if max_bytes and res then
      res.stdout = table.concat(chunks)
      res._total_bytes = total_bytes
    end
    return res
  end

  if cb then
    local ok = pcall(vim.system, cmd, sys_opts, function(res)
      cb(finish_res(res))
    end)
    if not ok then
      cb(nil)
    end
    return nil
  end

  local ok, proc = pcall(vim.system, cmd, sys_opts)
  if not ok or not proc then
    return nil
  end
  return finish_res(proc:wait())
end

---Single snapshot pipeline powering both `capture_snapshot` (sync) and `capture_snapshot_async` (async).
---Shares one total deadline across all Git subprocesses so worst-case latency is bounded by `timeout`.
local function run_snapshot_pipeline(root, is_ignored_path, opts, cb)
  local uv = vim.uv or vim.loop
  local total_timeout = (opts and opts.timeout) or SNAPSHOT_TIMEOUT_MS
  local deadline = uv.now() + total_timeout
  local function remaining_timeout()
    return math.floor(deadline - uv.now())
  end

  local git_exe = resolve_git_exe()
  local function deliver(val)
    if cb then
      vim.schedule(function()
        cb(val)
      end)
      return nil
    end
    return val
  end
  if not git_exe then
    return deliver("nogit")
  end

  local status_args = { "-c", "core.quotepath=false", "status", "--porcelain=v1", "-uall" }
  local head_args = { "rev-parse", "--short", "HEAD" }
  local diff_args = { "diff", "HEAD", "--no-ext-diff", "--no-textconv" }

  local function after_head(res_s, res_h)
    if is_timeout_result(res_h) then
      return deliver("timeout")
    end
    local head = nil
    if res_h and res_h.code == 0 and res_h.stdout then
      local trimmed = vim.trim(res_h.stdout)
      if trimmed ~= "" then
        head = trimmed
      end
    end

    local kept, untracked, has_tracked_dirty = parse_status_for_snapshot(res_s.stdout, is_ignored_path)
    if #kept > 0 and head and has_tracked_dirty then
      local rem = remaining_timeout()
      if rem <= 0 then
        return deliver("timeout")
      end
      local function after_diff(res_d)
        if is_timeout_result(res_d) then
          return deliver("timeout")
        end
        local diff_out = (res_d and res_d.code == 0 and type(res_d.stdout) == "string") and res_d.stdout or nil
        local diff_total = res_d and res_d._total_bytes or nil
        if cb then
          vim.schedule(function()
            cb(finalize_snapshot(root, head, kept, untracked, diff_out, diff_total))
          end)
          return nil
        end
        return finalize_snapshot(root, head, kept, untracked, diff_out, diff_total)
      end
      if cb then
        run_git(git_exe, root, diff_args, rem, MAX_DIFF_BYTES, after_diff)
        return nil
      end
      return after_diff(run_git(git_exe, root, diff_args, rem, MAX_DIFF_BYTES, nil))
    end

    if cb then
      vim.schedule(function()
        cb(finalize_snapshot(root, head, kept, untracked, nil, nil))
      end)
      return nil
    end
    return finalize_snapshot(root, head, kept, untracked, nil, nil)
  end

  local function after_status(res_s)
    if is_timeout_result(res_s) then
      return deliver("timeout")
    end
    if not res_s or res_s.code ~= 0 then
      return deliver("nogit")
    end
    local rem = remaining_timeout()
    if rem <= 0 then
      return deliver("timeout")
    end
    if cb then
      run_git(git_exe, root, head_args, rem, nil, function(res_h)
        after_head(res_s, res_h)
      end)
      return nil
    end
    return after_head(res_s, run_git(git_exe, root, head_args, rem, nil, nil))
  end

  if cb then
    run_git(git_exe, root, status_args, total_timeout, nil, after_status)
    return nil
  end
  return after_status(run_git(git_exe, root, status_args, total_timeout, nil, nil))
end

---Capture a deterministic snapshot identifier for the current codebase state (git HEAD + bounded dirty digest).
---Excludes generated audit report files (via `is_ignored_path`) so consecutive blind audit rounds on
---byte-identical source trees produce the exact same snapshot digest.
---Returns `"nogit"` outside Git repositories (change detection is unavailable there) and
---`"timeout"` if any Git subprocess times out. Neither sentinel masquerades as a clean snapshot.
---@param root string
---@param is_ignored_path? fun(rel_path: string): boolean
---@param opts? { timeout?: integer }
---@return string
function M.capture_snapshot(root, is_ignored_path, opts)
  return run_snapshot_pipeline(root, is_ignored_path, opts, nil)
end

---Non-blocking variant of `capture_snapshot` for UI-thread autocmd callbacks (such as `AgentBufferExit`).
---Invokes `cb(snapshot)` on the main loop via `vim.schedule`.
---@param root string
---@param is_ignored_path? fun(rel_path: string): boolean
---@param cb fun(snapshot: string)
---@param opts? { timeout?: integer }
function M.capture_snapshot_async(root, is_ignored_path, cb, opts)
  run_snapshot_pipeline(root, is_ignored_path, opts, cb)
end

---Check whether an Agent buffer is still valid and running strictly via agent-buffer's public status() API.
---@param bufnr integer|nil
---@param expected_profile? string
---@return boolean
function M.is_buffer_running(bufnr, expected_profile)
  if type(bufnr) ~= "number" or not vim.api.nvim_buf_is_valid(bufnr) then
    return false
  end
  local ab = get_ab()
  local info = (ab and type(ab.status) == "function") and ab.status(bufnr) or nil
  if type(info) ~= "table" or info.status ~= "running" then
    return false
  end
  if expected_profile and info.profile and info.profile ~= expected_profile then
    return false
  end
  return true
end

---Deliver a follow-up stage or rework prompt into an already-running continuous Agent buffer
---via agent-buffer's public send() API (preserves continuous implementation context without respawning).
---@param bufnr integer
---@param prompt string
---@param opts? { run_id?: string, stage?: string }
---@return boolean ok, string|nil err
function M.deliver_to_agent(bufnr, prompt, opts)
  opts = opts or {}
  if not M.is_buffer_running(bufnr) then
    return false, "agent buffer is no longer running"
  end
  local ab, err = get_ab()
  if not ab or type(ab.send) ~= "function" then
    return false, err or "agent-buffer.nvim does not expose send()"
  end
  local ok_send, sent = pcall(ab.send, prompt, { bufnr = bufnr, submit = true })
  if not ok_send or not sent then
    return false, (not ok_send and tostring(sent)) or "failed to send prompt to live agent buffer"
  end
  if opts.run_id then
    vim.b[bufnr].agent_powers_run_id = opts.run_id
  end
  if opts.stage then
    vim.b[bufnr].agent_powers_stage = opts.stage
  end
  M.focus(bufnr)
  return true, nil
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

---Stop a running Agent buffer cleanly via agent-buffer's public kill() API (never bypasses runtime tracking).
---@param bufnr integer|nil
---@return boolean
function M.stop(bufnr)
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return false
  end
  local ab = get_ab()
  if ab and type(ab.kill) == "function" then
    local ok, killed = pcall(vim.api.nvim_buf_call, bufnr, function()
      return ab.kill()
    end)
    return ok == true and killed ~= false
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
