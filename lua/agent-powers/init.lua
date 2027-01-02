-- Public facade for agent-powers.nvim.
-- Native CLI Skill Workflow Toolkit (SDD, Fresh-Context Audit, Git-Backed LLM Wiki)
-- plus 1-to-1 background dialog Watch, built strictly on top of agent-buffer.nvim's public API.

local commands = require("agent-powers.commands")
local config = require("agent-powers.config")
local launcher = require("agent-powers.launcher")
local runtime = require("agent-powers.runtime")
local skills = require("agent-powers.skills")
local state = require("agent-powers.state")
local watch = require("agent-powers.watch")

local M = {}

local function notify(msg, level)
  vim.notify("agent-powers: " .. msg, level or vim.log.levels.INFO)
end

---List available built-in and valid declarative User Workflows with metadata (single disk scan).
---@return table[]
function M.workflows()
  local all = config.all_workflows()
  local names = vim.tbl_keys(all)
  table.sort(names)
  local out = {}
  for _, name in ipairs(names) do
    out[#out + 1] = vim.deepcopy(all[name])
  end
  return out
end

local function prune_vim_nil(tbl)
  for k, v in pairs(tbl) do
    if v == vim.NIL then
      tbl[k] = nil
    elseif type(v) == "table" then
      prune_vim_nil(v)
    end
  end
end

---Inspect or update runtime workflow options (e.g. `roles`, `mode`, `profile`, `role_notes`, `audit_storage`).
---Pass `vim.NIL` for any key inside `patch` (such as `roles.auditor = vim.NIL`) to clear a previously set value.
---@param patch? table
---@return table
function M.configure(patch)
  if type(patch) == "table" then
    config.options = vim.tbl_deep_extend("force", config.options, patch)
    prune_vim_nil(config.options)
  end
  return vim.deepcopy(config.options)
end

---Open the 3-pane floating Workflow Role Composer (`SDD`, `Audit` & `Wiki`, configuration only).
---@param opts? { on_change?: fun(kind: string, key: string, value: any), on_prepare?: fun(wf: string, mode: string), root?: string, workflow?: string }
---@return integer bufnr, integer winid
function M.presets_panel(opts)
  opts = vim.tbl_extend("force", {}, opts or {}, { api = M })
  return require("agent-powers.presets_ui").open(opts)
end

---Launch a workflow (`sdd` | `audit` | `wiki`, or a User Workflow) using its shortest CLI-native Skill invocation.
---@param workflow string
---@param opts? { root?: string, mode?: string, profile?: string, roles?: table, cli?: string, args?: string, fresh?: boolean, reuse?: boolean, submit?: boolean, dry_run?: boolean, win?: integer }
---@return integer|nil bufnr, string|nil err, table|nil plan
function M.launch(workflow, opts)
  return launcher.launch(workflow, opts)
end

M.format_invoke = launcher.format_invoke
M.effective_mode = launcher.effective_mode
M.effective_policy = watch.effective_policy
M.watch = watch.watch
M.unwatch = watch.unwatch
M.watch_status = watch.status
M.watch_list = watch.list
M.watch_count = watch.count
M.is_watcher = watch.is_watcher
M.resolve_role = runtime.resolve_profile
M.resolve_watcher = runtime.resolve_watcher
M.validate_user_workflows = config.validate_user_workflows

---Return a read-only copy of built-in workflow profile presets (`solo` | `collaborative` | `audit_focused`).
---@return table<string, table>
function M.profiles()
  return vim.deepcopy(config.PROFILES)
end

local function resolve_git_exe()
  local ok_ab, ab = pcall(require, "agent-buffer")
  if ok_ab and type(ab) == "table" and type(ab.resolve_cmd) == "function" then
    local exe = ab.resolve_cmd("git")
    if exe then
      return exe
    end
  end
  if vim.fn.executable("git") == 1 then
    return vim.fn.exepath("git")
  end
  return nil
end

---Deterministically scaffold a Git-backed Wiki vault (`raw/`, `wiki/`, `INDEX.md`, async `git init`).
---Reusable by standalone Neovim hosts as well as distributions like aVim.
---@param opts? { root?: string, silent?: boolean, on_git_done?: fun(ok: boolean) }
---@return boolean ok, string root
function M.wiki_init(opts)
  opts = opts or {}
  local root = state.normalize(opts.root or state.project_root())
  vim.fn.mkdir(root .. "/raw", "p")
  vim.fn.mkdir(root .. "/wiki", "p")

  local index_path = root .. "/INDEX.md"
  if vim.fn.filereadable(index_path) ~= 1 then
    vim.fn.writefile({
      "# Wiki Index",
      "",
      "> Master catalog of compiled pages in `wiki/`. Original sources live read-only in `raw/`.",
      "",
      "## Pages",
      "",
    }, index_path)
  end

  local has_git = vim.fn.isdirectory(root .. "/.git") == 1 or vim.fn.filereadable(root .. "/.git") == 1
  if not has_git then
    local git_exe = resolve_git_exe()
    if git_exe then
      local ok_sys = pcall(vim.system, { git_exe, "-C", root, "init" }, { text = true, timeout = 5000 }, function(res)
        local git_ok = res ~= nil and res.code == 0
        vim.schedule(function()
          if not opts.silent then
            if git_ok then
              notify("Wiki: initialized git repo in " .. root, vim.log.levels.INFO)
            else
              notify("Wiki: git init failed in " .. root, vim.log.levels.WARN)
            end
          end
          if type(opts.on_git_done) == "function" then
            opts.on_git_done(git_ok)
          end
        end)
      end)
      if not ok_sys and type(opts.on_git_done) == "function" then
        opts.on_git_done(false)
      end
    elseif type(opts.on_git_done) == "function" then
      opts.on_git_done(false)
    end
  elseif type(opts.on_git_done) == "function" then
    opts.on_git_done(true)
  end

  if not opts.silent then
    notify("Wiki: initialized raw/, wiki/, INDEX.md", vim.log.levels.INFO)
  end
  return true, root
end

---Sync bundled SKILL.md files to CLI Agent skill directories safely.
---@param opts? { scope?: string, target_dirs?: string[], project_root?: string, force?: boolean, include_runtime?: boolean }
---@return table
function M.sync_skills(opts)
  local res = skills.sync(opts)
  if type(res.failed) == "table" and #res.failed > 0 then
    notify(
      ("synced %d file(s), failed to write %d file(s): %s"):format(
        res.copied,
        #res.failed,
        table.concat(res.failed, ", ")
      ),
      vim.log.levels.ERROR
    )
  elseif #res.conflicts > 0 then
    notify(
      ("synced %d file(s), skipped %d modified conflict(s) (use :AgentPowersSyncSkills! to backup & overwrite): %s"):format(
        res.copied,
        #res.conflicts,
        table.concat(res.conflicts, ", ")
      ),
      vim.log.levels.WARN
    )
  else
    notify(("synced %d skill file(s) (%d already up to date)"):format(res.copied, res.skipped))
  end
  return res
end

---Link bundled SKILL.md directories via live Junctions (Windows) / Symlinks (POSIX)
---so editing the canonical SKILL.md updates every CLI Agent immediately.
---@param opts? { scope?: string, target_dirs?: string[], project_root?: string, force?: boolean, include_runtime?: boolean }
---@return table
function M.link_skills(opts)
  local res = skills.link(opts)
  if type(res.failed) == "table" and #res.failed > 0 then
    notify(
      ("linked %d skill(s), failed to write %d file(s): %s"):format(
        res.linked,
        #res.failed,
        table.concat(res.failed, ", ")
      ),
      vim.log.levels.ERROR
    )
  elseif #res.conflicts > 0 then
    notify(
      ("linked %d skill(s), skipped %d conflict(s) (use :AgentPowersLinkSkills! to backup & link): %s"):format(
        res.linked,
        #res.conflicts,
        table.concat(res.conflicts, ", ")
      ),
      vim.log.levels.WARN
    )
  else
    local pruned_n = type(res.pruned) == "table" and #res.pruned or 0
    notify(("linked %d skill dir(s) (%d already linked%s%s)"):format(
      res.linked,
      res.skipped,
      pruned_n > 0 and (", " .. pruned_n .. " pruned") or "",
      res.fallback_copied > 0 and (", " .. res.fallback_copied .. " copied fallback") or ""
    ))
  end
  return res
end

function M.setup(opts)
  config.setup(opts)
  commands.wire(M)
end

return M
