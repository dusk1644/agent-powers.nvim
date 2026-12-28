-- Locate the plugin root from a Lua module's source path so sibling asset folders
-- (prompts/, skills/) resolve regardless of cwd or how the plugin was installed.

local M = {}

local uv = vim.uv or vim.loop

---@param source string `debug.getinfo(1, "S").source`
---@param suffix string path relative to the plugin root, e.g. "lua/agent-powers/prompts.lua"
---@return string|nil
function M.plugin_root_from_source(source, suffix)
  if type(source) ~= "string" or source:sub(1, 1) ~= "@" then
    return nil
  end
  local raw = vim.fn.fnamemodify(source:sub(2), ":p")
  local real = (uv and type(uv.fs_realpath) == "function") and uv.fs_realpath(raw) or nil
  local file = (real or raw):gsub("\\", "/")
  local escaped = suffix:gsub("([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1")
  local root = file:match("^(.*)/" .. escaped .. "$")
  return (root and root ~= "") and root or nil
end

return M
