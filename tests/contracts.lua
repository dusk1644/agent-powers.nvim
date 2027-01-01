-- Headless contract & boundary test suite for agent-powers.nvim:
--   - Public API boundary (zero private agent-buffer.* submodule imports or vim.b.agent_buffer reads)
--   - Workflow config validation & healthcheck error reporting
--   - Atomic write safety & path normalization invariants
--   - Detected-CLI skill targeting & explicit scope resolution
--   - Command-vs-docs drift guard across README.md, README.zh-CN.md, and doc/agent-powers.txt

local function assert_eq(actual, expected, label)
  if actual ~= expected then
    error(("FAIL [%s]: expected %s, got %s"):format(label, vim.inspect(expected), vim.inspect(actual)))
  end
end

local function assert_true(cond, label)
  if not cond then
    error("FAIL [" .. label .. "]: expected truthy value")
  end
end

local script = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p"):gsub("\\", "/")
local ap_root = script:match("^(.*)/tests/contracts%.lua$")
assert_true(ap_root ~= nil, "resolve agent-powers.nvim root")
local parent = vim.fs.dirname(ap_root)
local ab_root = parent .. "/agent-buffer.nvim"

vim.opt.rtp:prepend(ab_root)
vim.opt.rtp:prepend(ap_root)

local tmp_state = vim.fn.tempname()
local tmp_proj = vim.fn.tempname()
vim.fn.mkdir(tmp_proj, "p")
vim.g.agent_powers_state_dir = tmp_state

local ok_test, test_err = pcall(function()
  local ab = require("agent-buffer")
  ab.setup()

  local ap = require("agent-powers")
  local config = require("agent-powers.config")
  local health = require("agent-powers.health")
  local runtime = require("agent-powers.runtime")
  local skills = require("agent-powers.skills")
  local state = require("agent-powers.state")

  -- 1. Public API boundary: agent-powers Lua modules MUST NOT import private agent-buffer.* submodules
  --    or read internal vim.b[...].agent_buffer directly.
  local lua_files = vim.fn.glob(ap_root .. "/lua/agent-powers/*.lua", false, true)
  assert_true(#lua_files >= 8, "found agent-powers Lua modules")
  for _, file in ipairs(lua_files) do
    local content = table.concat(vim.fn.readfile(file), "\n")
    assert_true(
      content:find('require%s*%(?%s*["\']agent%-buffer%.') == nil,
      "module " .. vim.fs.basename(file) .. " must not import private agent-buffer.* submodules"
    )
    assert_true(
      content:find("%.agent_buffer") == nil,
      "module " .. vim.fs.basename(file) .. " must not read internal vim.b.agent_buffer"
    )
  end

  -- 2. Workflow validation & healthcheck error reporting (including malformed user workflow.json)
  local bad_uwf = tmp_state .. "/bad_user_wfs"
  vim.fn.mkdir(bad_uwf .. "/broken", "p")
  vim.fn.writefile({ '{"label":"Broken","typo_field":1}' }, bad_uwf .. "/broken/workflow.json")
  vim.fn.writefile({ "# Broken" }, bad_uwf .. "/broken/SKILL.md")
  ap.setup({ default_workflow = "missing_workflow_xyz", user_workflows_dir = bad_uwf })
  local bad_wf, bad_err = config.get_workflow("missing_workflow_xyz")
  assert_eq(bad_wf, nil, "get_workflow returns nil for unknown workflow")
  assert_true(type(bad_err) == "string" and bad_err:find("unknown workflow", 1, true) ~= nil, "get_workflow returns descriptive error")

  local orig_health = vim.health
  local health_errors = {}
  vim.health = {
    start = function() end,
    ok = function() end,
    info = function() end,
    warn = function() end,
    error = function(msg) health_errors[#health_errors + 1] = tostring(msg) end,
  }
  health.check()
  vim.health = orig_health
  local health_err_text = table.concat(health_errors, "\n")
  assert_true(health_err_text:find("missing_workflow_xyz", 1, true) ~= nil, "healthcheck reports invalid default_workflow")
  assert_true(health_err_text:find("typo_field", 1, true) ~= nil, "healthcheck reports invalid workflow.json errors")

  ap.setup({ user_workflows_dir = tmp_state .. "/empty_user_wfs" })
  assert_eq(#ap.workflows(), 4, "workflows() exposes built-in sdd, audit, latchkey, wiki")

  -- 3. Atomic write safety & path normalization invariants
  assert_eq(state.normalize("//server/share/"), "//server/share", "state.normalize preserves UNC prefix")
  assert_eq(state.normalize("C:\\"), "C:/", "state.normalize preserves Windows drive root")
  local dir_target = tmp_proj .. "/cannot_overwrite_dir"
  vim.fn.mkdir(dir_target, "p")
  local ok_atomic, atomic_err = state.write_file_atomic(dir_target, { "data" })
  assert_eq(ok_atomic, false, "write_file_atomic returns false when rename cannot overwrite directory")
  assert_true(type(atomic_err) == "string" and atomic_err ~= "", "write_file_atomic returns error message")

  -- 4. Detected-CLI skill targets respect detected runnable profiles & explicit scopes
  local orig_avail = runtime.available_profiles
  runtime.available_profiles = function() return { "claude", "codex", "agy" }, "claude" end
  local det_targets = skills.targets("detected")
  local seen_scopes = {}
  for _, t in ipairs(det_targets) do
    seen_scopes[t.scope] = true
  end
  assert_eq(seen_scopes.claude, true, "detected targets include claude when claude is runnable")
  assert_eq(seen_scopes.agents, true, "detected targets include agents when codex is runnable")
  assert_eq(seen_scopes.gemini, true, "detected targets include gemini when agy is runnable")
  runtime.available_profiles = orig_avail

  assert_eq(skills.targets("project", tmp_proj)[1].scope, "project", "explicit project scope resolves to project root")
  assert_eq(skills.targets("claude")[1].scope, "claude", "explicit claude scope resolves cleanly")

  -- 5. Command-vs-docs drift guard: every live :AgentPowers* command (and its bang capability)
  --    must stay documented across README.md, README.zh-CN.md, and doc/agent-powers.txt
  local ap_readme_en = table.concat(vim.fn.readfile(ap_root .. "/README.md"), "\n")
  local ap_readme_zh = table.concat(vim.fn.readfile(ap_root .. "/README.zh-CN.md"), "\n")
  local ap_help_doc = table.concat(vim.fn.readfile(ap_root .. "/doc/agent-powers.txt"), "\n")
  local live_ap_cmds = vim.api.nvim_get_commands({})
  local ap_cmd_count = 0
  for cname, cdef in pairs(live_ap_cmds) do
    if cname:match("^AgentPowers") then
      ap_cmd_count = ap_cmd_count + 1
      for label, doc_txt in pairs({
        ["README.md"] = ap_readme_en,
        ["README.zh-CN.md"] = ap_readme_zh,
        ["doc/agent-powers.txt"] = ap_help_doc,
      }) do
        assert_true(doc_txt:find(":" .. cname, 1, true) ~= nil, label .. " documents command :" .. cname)
        if cdef.bang then
          local has_bang = doc_txt:find(":" .. cname .. "[!]", 1, true) ~= nil
            or doc_txt:find(":" .. cname .. "!", 1, true) ~= nil
          assert_true(has_bang, label .. " documents bang (!) support for :" .. cname)
        end
      end
    end
  end
  assert_eq(ap_cmd_count, 4, "exactly 4 authoritative :AgentPowers* commands registered")
end)

vim.fn.delete(tmp_state, "rf")
vim.fn.delete(tmp_proj, "rf")

if not ok_test then
  error(test_err)
end

print("agent-powers.nvim contracts test PASSED")
