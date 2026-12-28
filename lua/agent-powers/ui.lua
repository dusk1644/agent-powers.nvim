local config = require("agent-powers.config")
local docs = require("agent-powers.docs")
local state = require("agent-powers.state")

local M = {}

local panel_bufs = {} -- path_key(root) -> bufnr

local STATUS_ICONS = {
  pending = "[ ]",
  running = "[>]",
  awaiting_approval = "[?]",
  approved = "[x]",
  needs_attention = "[!]",
}

local function pad_display(text, width)
  local s = tostring(text or "")
  local w = vim.fn.strdisplaywidth(s)
  if w >= width then
    return s
  end
  return s .. string.rep(" ", width - w)
end

local function format_elapsed(started_at)
  if type(started_at) ~= "number" or started_at <= 0 then
    return nil
  end
  local delta = math.max(0, os.time() - started_at)
  if delta < 60 then
    return "<1m"
  end
  local mins = math.floor(delta / 60)
  if mins < 60 then
    return ("%dm"):format(mins)
  end
  return ("%dh%02dm"):format(math.floor(mins / 60), mins % 60)
end

local function render_lines(run, root, win_width)
  local discovered = docs.discover_docs(root, run)
  local sep_w = math.max(36, math.min(78, (win_width or 82) - 4))
  local lines = {
    "",
    "  agent-powers  ·  Specify deeply · Implement continuously · Audit independently",
    "  " .. string.rep("─", sep_w),
    "  Project: " .. root,
    "  Docs:    " .. (#discovered > 0 and table.concat(discovered, ", ") or "(none discovered yet — run spec stage)"),
  }

  local line_stage = {}
  local line_artifact = {}
  local row_kind = {}

  if not run then
    lines[#lines + 1] = "  Status:  No active workflow for this project"
    lines[#lines + 1] = ""
    lines[#lines + 1] = "  Press [s] to start default workflow (" .. (config.options.default_workflow or "sdd") .. ") or [W] to pick a preset."
    lines[#lines + 1] = "  Press [k] to sync built-in skills · [q] to close."
    return lines, line_stage, line_artifact, row_kind
  end

  local wf_name = run.workflow or "sdd"
  lines[#lines + 1] = ("  Workflow: %s   Run: %s   Status: %s   Current: %s"):format(wf_name, run.id, run.status, run.stage)
  row_kind[#lines] = "section"
  lines[#lines + 1] = "  Goal:     " .. (run.goal ~= "" and run.goal or "(not specified)")
  if (run.rework_count or 0) > 0 then
    lines[#lines + 1] = ("  Rework:   %d pass(es)"):format(run.rework_count)
  end
  local ok_ap, ap_mod = pcall(require, "agent-powers")
  if ok_ap and type(ap_mod.next_step_hint) == "function" then
    lines[#lines + 1] = "  Next:     " .. ap_mod.next_step_hint(root)
    row_kind[#lines] = "stage:awaiting_approval"
  end
  lines[#lines + 1] = ""
  lines[#lines + 1] = "  Stages (Human-in-the-Loop gates; independent Blind Full Audits until risk converges):"
  row_kind[#lines] = "section"
  lines[#lines + 1] = ""

  local defs = config.resolve_stages(run) or {}
  for idx, def in ipairs(defs) do
    local stage = def.name
    local st = run.stages[stage] or { status = "pending" }
    local icon = STATUS_ICONS[st.status] or "[ ]"
    local pointer = (run.stage == stage and run.status == "active") and "▶" or " "
    local role = def.role or "main"
    local prof = st.profile or "auto"
    local buf_tag = st.bufnr and ("@" .. tostring(st.bufnr)) or ""
    local round_tag = (def.fresh_context and (st.round or 0) > 0) and (" #" .. tostring(st.round)) or ""
    local artifact = vim.fs.basename(docs.artifact_path(stage, root, run))
    local forced_tag = st.forced_evidence and " [forced]" or ""
    local elapsed = st.status == "running" and format_elapsed(st.started_at) or nil
    local status_display = elapsed and (st.status .. " · " .. elapsed) or tostring(st.status)
    local row = ("  %s %d. %s %s  role:%s  agent:%s  artifact:%s  (%s)%s"):format(
      pointer,
      idx,
      icon,
      pad_display(stage .. round_tag, 11),
      pad_display(role, 8),
      pad_display(prof .. buf_tag, 10),
      artifact,
      status_display,
      forced_tag
    )
    lines[#lines + 1] = row
    line_stage[#lines] = stage
    row_kind[#lines] = "stage:" .. tostring(st.status)
    if st.note and st.note ~= "" then
      lines[#lines + 1] = "         note: " .. st.note
      row_kind[#lines] = "muted"
    end
  end

  if type(run.audit_rounds) == "table" and #run.audit_rounds > 0 then
    lines[#lines + 1] = ""
    lines[#lines + 1] = ("  Fresh-Context Audit History (%d round%s):"):format(
      #run.audit_rounds,
      #run.audit_rounds == 1 and "" or "s"
    )
    row_kind[#lines] = "section"
    for _, ar in ipairs(run.audit_rounds) do
      local fname = vim.fs.basename(ar.artifact or "")
      local conv = docs.read_convergence_summary(ar.artifact)
      local conv_tag = conv and ("  [" .. conv .. "]") or ""
      local warn_tag = ar.modified_tree and "  [!TREE MODIFIED]" or ""
      lines[#lines + 1] = ("    #%d  %s  agent:%s  focus:%s  snap:%s  %s (%s)%s%s"):format(
        ar.round or 0,
        pad_display(ar.stage or "audit", 7),
        pad_display(tostring(ar.profile or "auto"), 8),
        pad_display(tostring(ar.angle or "full"), 15),
        pad_display(tostring(ar.snapshot or "-"), 14),
        fname,
        tostring(ar.status or "?"),
        conv_tag,
        warn_tag
      )
      line_artifact[#lines] = ar.artifact
      row_kind[#lines] = ar.modified_tree and "warn" or "stage:" .. tostring(ar.status or "")
    end
  end

  if type(run.gate_overrides) == "table" and #run.gate_overrides > 0 then
    lines[#lines + 1] = ""
    lines[#lines + 1] = ("  Gate Overrides (%d forced):"):format(#run.gate_overrides)
    row_kind[#lines] = "section"
    for _, ov in ipairs(run.gate_overrides) do
      local when_str = ov.at and os.date("%Y-%m-%d %H:%M", ov.at) or "?"
      local note_str = ov.note and (" — " .. ov.note) or ""
      lines[#lines + 1] = ("    [!FORCED] stage:%s  by:%s  at:%s  missing:%s%s"):format(
        tostring(ov.stage or "?"),
        tostring(ov.by or "human"),
        tostring(when_str),
        tostring(ov.missing or "evidence"),
        note_str
      )
      row_kind[#lines] = "warn"
    end
  end

  lines[#lines + 1] = ""
  lines[#lines + 1] = "  Actions: [r] run  [n] new fresh audit round  [b] rework/fix findings  [m] mark ready"
  row_kind[#lines] = "muted"
  lines[#lines + 1] = "           [a] approve gate  [A] approve & run next  [o] artifact  [f] focus  [x/u/X] pause/resume/abort  [W] workflow  [q] close"
  row_kind[#lines] = "muted"
  return lines, line_stage, line_artifact, row_kind
end

---Open or reuse the visual workflow panel.
---Stays strictly standalone (picks up `AVim*` highlight groups when present without requiring aVim modules).
---@param root? string
---@param api? table Public `agent-powers` module table (injected to avoid circular require)
---@return integer bufnr
function M.open(root, api)
  local ap = api or require("agent-powers")
  root = root or state.project_root()

  local target_win = vim.api.nvim_get_current_win()
  local prev_buf = vim.api.nvim_win_get_buf(target_win)
  local from_panel = vim.api.nvim_buf_is_valid(prev_buf) and vim.bo[prev_buf].filetype == "agent-powers-status"
  local saved_wo = (from_panel and vim.b[prev_buf].agent_powers_saved_wo) or {
    number = vim.wo[target_win].number,
    relativenumber = vim.wo[target_win].relativenumber,
    signcolumn = vim.wo[target_win].signcolumn,
    cursorline = vim.wo[target_win].cursorline,
    wrap = vim.wo[target_win].wrap,
  }

  local root_key = state.path_key(root)
  local existing_panel = panel_bufs[root_key]
  local buf
  if existing_panel and vim.api.nvim_buf_is_valid(existing_panel) then
    buf = existing_panel
    local existing_win = nil
    for _, w in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_win_get_buf(w) == buf then
        existing_win = w
        break
      end
    end
    if existing_win then
      vim.api.nvim_set_current_win(existing_win)
      if type(vim.b[buf].agent_powers_saved_wo) == "table" then
        saved_wo = vim.b[buf].agent_powers_saved_wo
      end
    else
      vim.b[buf].agent_powers_saved_wo = saved_wo
      vim.api.nvim_set_current_buf(buf)
    end
  else
    buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].buftype = "nofile"
    vim.bo[buf].bufhidden = "wipe"
    vim.bo[buf].buflisted = false
    vim.bo[buf].swapfile = false
    vim.bo[buf].filetype = "agent-powers-status"
    panel_bufs[root_key] = buf
    vim.b[buf].agent_powers_saved_wo = saved_wo
    vim.api.nvim_set_current_buf(buf)
  end

  local win = vim.api.nvim_get_current_win()
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = "no"
  vim.wo[win].cursorline = true
  vim.wo[win].wrap = false

  local leave_group = vim.api.nvim_create_augroup("agent_powers_panel_leave_" .. buf, { clear = true })
  vim.api.nvim_create_autocmd("BufWinLeave", {
    group = leave_group,
    buffer = buf,
    once = true,
    callback = function()
      pcall(vim.api.nvim_del_augroup_by_id, leave_group)
      -- Restore synchronously before the incoming buffer's ftplugin or panel open() applies its own window options.
      if not vim.api.nvim_win_is_valid(win) then
        return
      end
      pcall(function()
        vim.wo[win].number = saved_wo.number
        vim.wo[win].relativenumber = saved_wo.relativenumber
        vim.wo[win].signcolumn = saved_wo.signcolumn
        vim.wo[win].cursorline = saved_wo.cursorline
        vim.wo[win].wrap = saved_wo.wrap
      end)
    end,
    desc = "Restore window options when leaving agent-powers workflow board",
  })

  local line_stage = {}
  local line_artifact = {}
  local run = state.get(root)
  local ns = vim.api.nvim_create_namespace("agent_powers_ui")
  local function redraw()
    if not vim.api.nvim_buf_is_valid(buf) then
      return
    end
    run = state.get(root)
    local cur_w = vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_width(win) or 82
    local lines, row_kind
    lines, line_stage, line_artifact, row_kind = render_lines(run, root, cur_w)

    local function pick_hl(preferred, fallback)
      return vim.fn.hlexists(preferred) == 1 and preferred or fallback
    end
    local hl_title = pick_hl("AVimTitle", "Title")
    local hl_border = pick_hl("AVimBorder", "Comment")
    local hl_section = pick_hl("AVimSection", "Directory")
    local hl_muted = pick_hl("AVimMuted", "Comment")
    local hl_active = pick_hl("AVimBadgeActive", "DiagnosticOk")
    local hl_warn = pick_hl("AVimBadgeGate", "WarningMsg")
    local hl_err = pick_hl("AVimBadgeError", "ErrorMsg")

    local spans_by_row = {
      [2] = { { hl = hl_title, start_col = 0, end_col = -1 } },
      [3] = { { hl = hl_border, start_col = 0, end_col = -1 } },
    }
    for i, l in ipairs(lines) do
      local kind = row_kind[i]
      if l:find("[!TREE MODIFIED]", 1, true) or l:find("[!FORCED]", 1, true) or kind == "warn" then
        spans_by_row[i] = { { hl = hl_warn, start_col = 0, end_col = -1 } }
      elseif kind == "section" then
        spans_by_row[i] = { { hl = hl_section, start_col = 0, end_col = -1 } }
      elseif kind == "muted" then
        spans_by_row[i] = { { hl = hl_muted, start_col = 0, end_col = -1 } }
      elseif kind == "stage:running" or kind == "stage:approved" then
        spans_by_row[i] = { { hl = hl_active, start_col = 0, end_col = -1 } }
      elseif kind == "stage:awaiting_approval" then
        spans_by_row[i] = { { hl = hl_warn, start_col = 0, end_col = -1 } }
      elseif kind == "stage:needs_attention" then
        spans_by_row[i] = { { hl = hl_err, start_col = 0, end_col = -1 } }
      end
    end

    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false
    vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    for row_1based, spans in pairs(spans_by_row) do
      for _, sp in ipairs(spans) do
        vim.api.nvim_buf_add_highlight(buf, ns, sp.hl, row_1based - 1, sp.start_col, sp.end_col)
      end
    end
  end

  redraw()

  local function selected_stage()
    local lnum = vim.api.nvim_win_get_cursor(0)[1]
    return line_stage[lnum] or (run and run.stage) or "spec"
  end

  local function open_selected_artifact()
    local lnum = vim.api.nvim_win_get_cursor(0)[1]
    if line_artifact[lnum] and vim.fn.filereadable(line_artifact[lnum]) == 1 then
      docs.open_file(line_artifact[lnum])
      return
    end
    if not run then
      vim.notify("agent-powers: no active workflow — press [s] to start one or [W] to pick a preset", vim.log.levels.INFO)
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
  local function confirm_approve(auto_run)
    local cur = state.get(root)
    local cur_st = cur and cur.stages and cur.stages[cur.stage] or nil
    if cur and cur.status == "active" and cur_st and cur_st.status == "running" then
      local action_label = auto_run
          and "Approve running stage & send next prompt (confirm agent is idle at prompt)"
        or "Approve running stage now (confirm agent is finished)"
      vim.ui.select({ "Cancel", action_label }, {
        prompt = ("Stage '%s' is still marked running:"):format(tostring(cur.stage)),
      }, function(choice)
        if choice and choice ~= "Cancel" then
          ap.approve({ root = root, auto_run = auto_run })
          redraw()
        end
      end)
      return
    end
    ap.approve({ root = root, auto_run = auto_run })
    redraw()
  end

  vim.keymap.set("n", "a", function()
    confirm_approve(false)
  end, bopts)
  vim.keymap.set("n", "A", function()
    confirm_approve(true)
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
      if panel_bufs[root_key] == buf then
        panel_bufs[root_key] = nil
      end
    end,
  })

  return buf
end

return M
