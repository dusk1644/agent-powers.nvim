local config = require("agent-powers.config")
local state = require("agent-powers.state")

local M = {}

local panel_buf = nil

local STATUS_ICONS = {
  pending = "[ ]",
  running = "[>]",
  awaiting_approval = "[?]",
  approved = "[x]",
  needs_attention = "[!]",
}

local function render_lines(run, root)
  local ap = require("agent-powers")
  local lines = {
    "",
    "  agent-powers  ·  Spec-Driven, Audit-Centered Workflow",
    "  ────────────────────────────────────────────────────────────────",
    "  Project: " .. root,
  }

  local line_stage = {}
  local line_artifact = {}

  if not run then
    lines[#lines + 1] = "  Status:  No active workflow for this project"
    lines[#lines + 1] = ""
    lines[#lines + 1] = "  Press [s] to start default workflow (" .. (config.options.default_workflow or "sdd") .. ") or [W] to pick a preset."
    lines[#lines + 1] = "  Press [k] to sync built-in skills · [q] to close."
    return lines, line_stage, line_artifact
  end

  local wf_name = run.workflow or "sdd"
  lines[#lines + 1] = ("  Workflow: %s   Run: %s   Status: %s   Current: %s"):format(wf_name, run.id, run.status, run.stage)
  lines[#lines + 1] = "  Goal:     " .. (run.goal ~= "" and run.goal or "(not specified)")
  if (run.rework_count or 0) > 0 then
    lines[#lines + 1] = ("  Rework:   %d pass(es)"):format(run.rework_count)
  end
  lines[#lines + 1] = ""
  lines[#lines + 1] = "  Stages (Human-in-the-Loop gates; Fresh-Context Audit loops until converged):"
  lines[#lines + 1] = ""

  for idx, def in ipairs(config.resolve_stages(run)) do
    local stage = def.name
    local st = run.stages[stage] or { status = "pending" }
    local icon = STATUS_ICONS[st.status] or "[ ]"
    local pointer = (run.stage == stage and run.status == "active") and "▶" or " "
    local role = def.role or "main"
    local prof = st.profile or "auto"
    local buf_tag = st.bufnr and ("@" .. tostring(st.bufnr)) or ""
    local round_tag = (def.fresh_context and (st.round or 0) > 0) and (" #" .. tostring(st.round)) or ""
    local artifact = vim.fs.basename(ap.artifact_path(stage, root, run))
    local row = ("  %s %d. %s %-11s  role:%-8s  agent:%-10s  artifact:%s  (%s)"):format(
      pointer,
      idx,
      icon,
      stage .. round_tag,
      role,
      prof .. buf_tag,
      artifact,
      st.status
    )
    lines[#lines + 1] = row
    line_stage[#lines] = stage
    if st.note and st.note ~= "" then
      lines[#lines + 1] = "         note: " .. st.note
    end
  end

  if type(run.audit_rounds) == "table" and #run.audit_rounds > 0 then
    lines[#lines + 1] = ""
    lines[#lines + 1] = ("  Fresh-Context Audit History (%d round%s):"):format(
      #run.audit_rounds,
      #run.audit_rounds == 1 and "" or "s"
    )
    for _, ar in ipairs(run.audit_rounds) do
      local fname = vim.fs.basename(ar.artifact or "")
      lines[#lines + 1] = ("    #%d  %-7s  agent:%-8s  focus:%-15s  snap:%-14s  %s (%s)"):format(
        ar.round or 0,
        ar.stage or "audit",
        tostring(ar.profile or "auto"),
        tostring(ar.angle or "all"),
        tostring(ar.snapshot or "-"),
        fname,
        tostring(ar.status or "?")
      )
      line_artifact[#lines] = ar.artifact
    end
  end

  lines[#lines + 1] = ""
  lines[#lines + 1] = "  Actions: [r] run  [n] new fresh audit round  [b] rework/fix findings  [m] mark ready"
  lines[#lines + 1] = "           [a] approve gate  [A] approve & run next  [o] artifact  [f] focus  [x/u/X] pause/resume/abort  [W] workflow  [q] close"
  return lines, line_stage, line_artifact
end

---Open or reuse the visual workflow panel.
---@param root? string
---@return integer bufnr
function M.open(root)
  local ap = require("agent-powers")
  root = root or state.project_root()

  local buf
  if panel_buf and vim.api.nvim_buf_is_valid(panel_buf) then
    buf = panel_buf
    local existing_win = nil
    for _, w in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_win_get_buf(w) == buf then
        existing_win = w
        break
      end
    end
    if existing_win then
      vim.api.nvim_set_current_win(existing_win)
    else
      vim.api.nvim_set_current_buf(buf)
    end
  else
    buf = vim.api.nvim_create_buf(false, true)
    panel_buf = buf
    vim.api.nvim_set_current_buf(buf)
    vim.bo[buf].buftype = "nofile"
    vim.bo[buf].bufhidden = "wipe"
    vim.bo[buf].buflisted = false
    vim.bo[buf].swapfile = false
    vim.bo[buf].filetype = "agent-powers-status"
  end

  local win = vim.api.nvim_get_current_win()
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = "no"
  vim.wo[win].cursorline = true
  vim.wo[win].wrap = false

  local line_stage = {}
  local line_artifact = {}
  local run = state.get(root)
  local function redraw()
    if not vim.api.nvim_buf_is_valid(buf) then
      return
    end
    run = state.get(root)
    local lines
    lines, line_stage, line_artifact = render_lines(run, root)
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false

    local ns = vim.api.nvim_create_namespace("agent_powers_ui")
    vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    vim.api.nvim_buf_add_highlight(buf, ns, "Title", 1, 0, -1)
    vim.api.nvim_buf_add_highlight(buf, ns, "Comment", 2, 0, -1)
  end

  redraw()

  local function selected_stage()
    local lnum = vim.api.nvim_win_get_cursor(0)[1]
    return line_stage[lnum] or (run and run.stage) or "spec"
  end

  local function open_selected_artifact()
    local lnum = vim.api.nvim_win_get_cursor(0)[1]
    if line_artifact[lnum] and vim.fn.filereadable(line_artifact[lnum]) == 1 then
      vim.cmd.edit(vim.fn.fnameescape(line_artifact[lnum]))
      return
    end
    ap.open_artifact(selected_stage(), root)
  end

  local bopts = { buffer = buf, silent = true, nowait = true }
  vim.keymap.set("n", "s", function()
    local function prompt_new()
      vim.ui.input({ prompt = "Workflow goal: " }, function(input)
        if input ~= nil then
          ap.start(input, { root = root })
          redraw()
        end
      end)
    end
    local cur = state.get(root)
    if cur and (cur.status == "active" or cur.status == "paused") then
      vim.ui.select({ "Cancel", "Overwrite current workflow (" .. cur.stage .. ")" }, {
        prompt = "Active workflow exists:",
      }, function(choice)
        if choice and choice:sub(1, 9) == "Overwrite" then
          prompt_new()
        end
      end)
      return
    end
    prompt_new()
  end, bopts)
  vim.keymap.set("n", "W", function()
    ap.pick_and_start({ root = root, open_panel = true })
  end, bopts)
  vim.keymap.set("n", "r", function()
    -- Always run the current active stage (never allow skipping ahead to future rows)
    ap.run_stage(nil, { root = root })
    redraw()
  end, bopts)
  vim.keymap.set("n", "n", function()
    ap.audit_round({ root = root })
    redraw()
  end, bopts)
  vim.keymap.set("n", "b", function()
    ap.rework({ root = root, auto_run = false })
    redraw()
  end, bopts)
  vim.keymap.set("n", "m", function()
    ap.mark_ready({ root = root })
    redraw()
  end, bopts)
  vim.keymap.set("n", "a", function()
    ap.approve({ root = root, auto_run = false })
    redraw()
  end, bopts)
  vim.keymap.set("n", "A", function()
    ap.approve({ root = root, auto_run = true })
    redraw()
  end, bopts)
  vim.keymap.set("n", "o", open_selected_artifact, bopts)
  vim.keymap.set("n", "<CR>", open_selected_artifact, bopts)
  vim.keymap.set("n", "<2-LeftMouse>", open_selected_artifact, bopts)
  vim.keymap.set("n", "f", function()
    ap.focus(selected_stage(), root)
  end, bopts)
  vim.keymap.set("n", "x", function()
    ap.stop({ root = root, abort = false })
    redraw()
  end, bopts)
  vim.keymap.set("n", "u", function()
    ap.resume({ root = root })
    redraw()
  end, bopts)
  vim.keymap.set("n", "X", function()
    vim.ui.select({ "Cancel", "Abort workflow permanently" }, { prompt = "Confirm abort:" }, function(choice)
      if choice and choice:sub(1, 5) == "Abort" then
        ap.stop({ root = root, abort = true })
        redraw()
      end
    end)
  end, bopts)
  vim.keymap.set("n", "k", function()
    ap.sync_skills({ scope = "all", project_root = root })
  end, bopts)
  vim.keymap.set("n", "q", function()
    if #vim.api.nvim_list_wins() > 1 then
      vim.cmd("close")
    else
      vim.cmd("enew")
    end
  end, bopts)

  local group = vim.api.nvim_create_augroup("agent_powers_panel_" .. buf, { clear = true })
  vim.api.nvim_create_autocmd("User", {
    group = group,
    pattern = "AgentPowersStageChange",
    callback = function()
      vim.schedule(redraw)
    end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = group,
    buffer = buf,
    callback = function()
      if panel_buf == buf then
        panel_buf = nil
      end
    end,
  })

  return buf
end

return M
