-- Prompt template loader. Built-in workflow prompts live as plain Markdown files under
-- `prompts/` so they can be reviewed and diffed like product copy instead of Lua string
-- concatenation. `{name}` placeholders are filled in two stages: preset-level lines first
-- (`render`), then run/stage context later in `docs.stage_prompt`.

local paths = require("agent-powers.paths")

local M = {}

local cache = {}

local function prompts_dir()
  local root = paths.plugin_root_from_source(debug.getinfo(1, "S").source, "lua/agent-powers/prompts.lua")
  return (root or (vim.fn.getcwd():gsub("\\", "/"))) .. "/prompts"
end

---Read a prompt template by name (cached after first read).
---@param name string
---@return string
function M.read(name)
  local cached = cache[name]
  if cached ~= nil then
    return cached
  end
  local file = prompts_dir() .. "/" .. name .. ".md"
  local ok, lines = pcall(vim.fn.readfile, file)
  if not ok or type(lines) ~= "table" then
    error(("agent-powers: missing prompt template '%s' (%s)"):format(name, file))
  end
  local text = table.concat(lines, "\n")
  cache[name] = text
  return text
end

---Render a template, substituting only the keys present in `vars`.
---Unknown `{name}` placeholders stay intact for later stage-level interpolation
---(e.g. `{docs}`, `{goal}`, `{artifact}`).
---@param name string
---@param vars? table<string, string>
---@return string
function M.render(name, vars)
  local text = M.read(name)
  if type(vars) ~= "table" then
    return text
  end
  return (text:gsub("{([%w_]+)}", function(key)
    local value = vars[key]
    if value == nil then
      return "{" .. key .. "}"
    end
    return value
  end))
end

return M
