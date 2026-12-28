if vim.g.loaded_agent_powers then
  return
end
vim.g.loaded_agent_powers = 1

require("agent-powers.commands").wire(require("agent-powers"))
