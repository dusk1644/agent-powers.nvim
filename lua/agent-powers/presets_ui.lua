-- Minimal 3-Pane Floating Workflow Composer for agent-powers.nvim (`:AgentPowersPresets` / `<leader>pp`).
-- Layout:
--   Pane 1 · Workflow   — Pick SDD / Audit / Wiki
--   Pane 2 · Mode       — Pick Preset (team) / Simple (solo); Wiki shows Simple only
--   Pane 3 · Roles      — Inspect & assign CLI Agents and concise role notes (Wiki shows 1 selectable Agent)
--   Footer              — Minimal single-line key legend
-- Strictly a composer & configurator: Prepare opens the Agent buffer with a prefilled Skill command
-- (never auto-submits) and lets the user type their request before pressing Enter.

local config = require("agent-powers.config")
local launcher = require("agent-powers.launcher")
local runtime = require("agent-powers.runtime")
local skills = require("agent-powers.skills")

local M = {}

local active_session = nil

local function build_workflow_items()
  local items = {
    { id = "sdd", name = "SDD", tag = "/sdd", supports_mode = true, builtin = true },
    { id = "audit", name = "Audit", tag = "/audit", supports_mode = true, builtin = true },
    { id = "latchkey", name = "Latchkey", tag = "/latchkey", supports_mode = false, supports_policy = true, builtin = true },
    { id = "wiki", name = "Wiki", tag = "/wiki", supports_mode = false, builtin = true },
  }
  local user = config.validate_user_workflows()
  for _, wf in ipairs(user.ordered or {}) do
    items[#items + 1] = {
      id = wf.name,
      name = wf.label,
      tag = "/" .. wf.skill,
      supports_mode = wf.supports_mode == true,
      role = wf.role,
      builtin = false,
    }
  end
  return items
end

local MODE_ITEMS = {
  { id = "preset", name = "Preset", sub = "Role team" },
  { id = "simple", name = "Simple", sub = "Solo agent" },
}

local POLICY_ITEMS = {
  { id = "auto", name = "Auto", sub = "Smart guard" },
  { id = "allow_all", name = "Allow All", sub = "Approve all" },
  { id = "conservative", name = "Conservative", sub = "Read & test" },
}

local ROLE_ITEMS = {
  { id = "main", name = "Main", default_note = "Plan & lead", editable = false },
  { id = "worker", name = "Worker", default_note = "Execute & code", editable = true },
  { id = "helper", name = "Helper", default_note = "Search & assist", editable = true },
  { id = "auditor", name = "Auditor", default_note = "Review & guard", editable = true },
}

local LATCHKEY_ROLE_ITEMS = {
  { id = "doer", name = "Doer", default_note = "Work & code (default: main)", editable = false, latchkey = true },
  { id = "watcher", name = "Watcher", default_note = "Watch & approve (default: helper)", editable = false, latchkey = true },
}

local WIKI_ROLE_ITEMS = {
  { id = "wiki", name = "Agent", default_note = "Wiki vault & sync", editable = true },
}

local function ensure_highlights()
  local function def(name, spec)
    spec.default = true
    vim.api.nvim_set_hl(0, name, spec)
  end

  def("AgentPowersCompBorderActive", { link = "Title" })
  def("AgentPowersCompTitleActive", { link = "FloatTitle" })
  def("AgentPowersCompSelected", { link = "Title" })
  def("AgentPowersCompBorderDim", { link = "FloatBorder" })
  def("AgentPowersCompTitleDim", { link = "Comment" })
  def("AgentPowersCompMuted", { link = "Comment" })
  def("AgentPowersCompFooter", { link = "StatusLine" })
  def("AgentPowersCompFooterKey", { link = "Title" })
  def("AgentPowersCompReady", { link = "DiagnosticOk" })
  def("AgentPowersCompWarn", { link = "WarningMsg" })
end

local function pad(str, width)
  local s = tostring(str or "")
  local w = vim.fn.strdisplaywidth(s)
  if w >= width then
    return s
  end
  return s .. string.rep(" ", width - w)
end

local function truncate(str, max_w)
  local s = tostring(str or "")
  if max_w <= 2 or vim.fn.strdisplaywidth(s) <= max_w then
    return s
  end
  local out, w = "", 0
  for _, ch in ipairs(vim.fn.split(s, "\\zs")) do
    local cw = vim.fn.strdisplaywidth(ch)
    if w + cw > max_w - 1 then
      break
    end
    out = out .. ch
    w = w + cw
  end
  return out .. "…"
end

local function make_buf(ft)
  local b = vim.api.nvim_create_buf(false, true)
  vim.bo[b].buftype = "nofile"
  vim.bo[b].bufhidden = "wipe"
  vim.bo[b].buflisted = false
  vim.bo[b].swapfile = false
  vim.bo[b].filetype = ft
  return b
end

local function compute_layout()
  local cols = math.max(66, vim.o.columns)
  local usable_h = math.max(18, vim.o.lines - vim.o.cmdheight - 1)
  local total_w = math.max(66, math.min(92, cols - 6))
  local card_outer_h = math.min(17, math.max(14, usable_h - 4))
  local total_h = card_outer_h + 1
  local origin_col = math.max(0, math.floor((cols - total_w) / 2))
  local origin_row = math.max(0, math.floor((usable_h - total_h) / 2))

  local gap = 1
  local w1_out = math.max(18, math.floor(total_w * 0.24))
  local w2_out = math.max(18, math.floor(total_w * 0.24))
  local w3_out = math.max(28, total_w - w1_out - w2_out - gap * 2)

  return {
    wf = { row = origin_row, col = origin_col, width = w1_out - 2, height = card_outer_h - 2 },
    mode = { row = origin_row, col = origin_col + w1_out + gap, width = w2_out - 2, height = card_outer_h - 2 },
    roles = { row = origin_row, col = origin_col + w1_out + w2_out + gap * 2, width = w3_out - 2, height = card_outer_h - 2 },
    footer = { row = origin_row + card_outer_h, col = origin_col, width = w1_out + w2_out + w3_out + gap * 2, height = 1 },
  }
end

local function list_contains(list, target)
  for _, v in ipairs(list or {}) do
    if v == target then
      return true
    end
  end
  return false
end

local function initial_mode_idx_for(item)
  if item.supports_policy == true then
    local pol = launcher.effective_policy()
    for i, p in ipairs(POLICY_ITEMS) do
      if p.id == pol then
        return i
      end
    end
    return 1
  end
  if item.supports_mode == false then
    return 1
  end
  return launcher.effective_mode(item.id) == "simple" and 2 or 1
end

---Close the 3-Pane Workflow Composer cleanly if open.
function M.close()
  if active_session and type(active_session.close) == "function" then
    active_session.close()
  end
end

---Open the minimal 3-Pane Floating Workflow Composer (`Workflow` · `Mode` · `Roles`).
---@param opts? { on_change?: fun(kind: string, key: string, value: any), root?: string, api?: table }
---@return integer wf_bufnr, integer wf_winid
function M.open(opts)
  opts = opts or {}
  local ap = opts.api or require("agent-powers")

  ensure_highlights()

  if active_session and not active_session.closing
    and active_session.wins.wf and vim.api.nvim_win_is_valid(active_session.wins.wf)
    and active_session.bufs.wf and vim.api.nvim_buf_is_valid(active_session.bufs.wf)
  then
    active_session.wf_items = build_workflow_items()
    if type(opts.workflow) == "string" and opts.workflow ~= "" then
      for i, item in ipairs(active_session.wf_items) do
        if item.id == opts.workflow then
          active_session.wf_idx = i
          active_session.mode_idx = initial_mode_idx_for(item)
          active_session.role_idx = 1
          break
        end
      end
    end
    vim.api.nvim_set_current_win(active_session.wins.wf)
    active_session.redraw_all()
    return active_session.bufs.wf, active_session.wins.wf
  end

  local prev_win = vim.api.nvim_get_current_win()
  if vim.api.nvim_win_is_valid(prev_win) and vim.api.nvim_win_get_config(prev_win).relative ~= "" then
    for _, w in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_win_is_valid(w) and vim.api.nvim_win_get_config(w).relative == "" then
        prev_win = w
        break
      end
    end
  end

  local layout = compute_layout()
  local ns = vim.api.nvim_create_namespace("agent_powers_composer")

  local bufs = {
    wf = make_buf("agent-powers-presets"),
    mode = make_buf("agent-powers-composer-mode"),
    roles = make_buf("agent-powers-composer-roles"),
    footer = make_buf("agent-powers-composer-footer"),
  }

  local card_border = (vim.fn.exists("+winborder") == 1 and type(vim.o.winborder) == "string" and vim.o.winborder ~= "")
      and vim.o.winborder
    or "rounded"
  local function open_card(buf, cfg, title, enter)
    local w = vim.api.nvim_open_win(buf, enter == true, {
      relative = "editor",
      row = cfg.row,
      col = cfg.col,
      width = cfg.width,
      height = cfg.height,
      style = "minimal",
      border = card_border,
      title = " " .. title .. " ",
      title_pos = "left",
      zindex = 60,
    })
    vim.wo[w].cursorline = true
    vim.wo[w].wrap = false
    vim.wo[w].number = false
    vim.wo[w].relativenumber = false
    vim.wo[w].signcolumn = "no"
    return w
  end

  local wins = {
    wf = open_card(bufs.wf, layout.wf, "1 Workflow", true),
    mode = open_card(bufs.mode, layout.mode, "2 Mode", false),
    roles = open_card(bufs.roles, layout.roles, "3 Roles", false),
    footer = vim.api.nvim_open_win(bufs.footer, false, {
      relative = "editor",
      row = layout.footer.row,
      col = layout.footer.col,
      width = layout.footer.width,
      height = 1,
      style = "minimal",
      border = "none",
      focusable = false,
      zindex = 60,
    }),
  }
  vim.wo[wins.footer].winhighlight = "Normal:AgentPowersCompFooter,NormalFloat:AgentPowersCompFooter"
  vim.wo[wins.footer].cursorline = false

  local wf_items = build_workflow_items()
  local init_wf = opts.workflow or config.options.default_workflow or "sdd"

  local session = {
    bufs = bufs,
    wins = wins,
    prev_win = prev_win,
    wf_items = wf_items,
    focus = 1,
    wf_idx = 1,
    mode_idx = 1,
    role_idx = 1,
    wf_rows = {},
    mode_rows = {},
    role_rows = {},
    closing = false,
  }
  for i, item in ipairs(session.wf_items) do
    if item.id == init_wf then
      session.wf_idx = i
      break
    end
  end
  local init_item = session.wf_items[session.wf_idx] or session.wf_items[1]
  session.mode_idx = initial_mode_idx_for(init_item)
  active_session = session

  local group = vim.api.nvim_create_augroup("agent_powers_composer_" .. bufs.wf, { clear = true })

  local function emit_change(kind, key, val)
    if type(opts.on_change) == "function" then
      pcall(opts.on_change, kind, key, val)
    end
  end

  local function close_session()
    if session.closing then
      return
    end
    session.closing = true
    pcall(vim.api.nvim_del_augroup_by_id, group)
    for _, k in ipairs({ "footer", "roles", "mode", "wf" }) do
      local w = session.wins[k]
      if w and vim.api.nvim_win_is_valid(w) then
        pcall(vim.api.nvim_win_close, w, true)
      end
    end
    local cur_win = vim.api.nvim_get_current_win()
    local was_inside = cur_win == wins.wf or cur_win == wins.mode or cur_win == wins.roles or cur_win == wins.footer
    if active_session == session then
      active_session = nil
    end
    if was_inside and session.prev_win and vim.api.nvim_win_is_valid(session.prev_win) then
      pcall(vim.api.nvim_set_current_win, session.prev_win)
    end
  end
  session.close = close_session

  local function set_lines(buf, lines, spans)
    if not vim.api.nvim_buf_is_valid(buf) then
      return
    end
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false
    vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    for _, sp in ipairs(spans or {}) do
      pcall(vim.api.nvim_buf_add_highlight, buf, ns, sp.hl, sp.row - 1, sp.s or 0, sp.e or -1)
    end
  end

  local function selected_wf()
    return session.wf_items[session.wf_idx] or session.wf_items[1]
  end

  local function visible_modes()
    local wf = selected_wf()
    if wf.supports_policy == true then
      return POLICY_ITEMS
    end
    if wf.supports_mode == false then
      return { MODE_ITEMS[2] }
    end
    return MODE_ITEMS
  end

  local function visible_roles()
    local wf = selected_wf()
    if wf.supports_policy == true then
      return LATCHKEY_ROLE_ITEMS
    end
    if wf.supports_mode == false then
      if wf.id == "wiki" then
        return WIKI_ROLE_ITEMS
      end
      local r = wf.role or "main"
      for _, item in ipairs(ROLE_ITEMS) do
        if item.id == r then
          return { item }
        end
      end
      if r == "wiki" then
        return WIKI_ROLE_ITEMS
      end
      return { ROLE_ITEMS[1] }
    end
    return ROLE_ITEMS
  end

  local function selected_mode()
    local modes = visible_modes()
    session.mode_idx = math.max(1, math.min(#modes, session.mode_idx))
    return modes[session.mode_idx] or modes[1]
  end

  local function selected_role()
    local roles_list = visible_roles()
    session.role_idx = math.max(1, math.min(#roles_list, session.role_idx))
    return roles_list[session.role_idx] or roles_list[1]
  end

  local function update_borders()
    local cur = vim.api.nvim_get_current_win()
    if cur == wins.wf then
      session.focus = 1
    elseif cur == wins.mode then
      session.focus = 2
    elseif cur == wins.roles then
      session.focus = 3
    end
    local order = { wins.wf, wins.mode, wins.roles }
    for idx, w in ipairs(order) do
      if w and vim.api.nvim_win_is_valid(w) then
        local active = (idx == session.focus)
        local bhl = active and "AgentPowersCompBorderActive" or "AgentPowersCompBorderDim"
        local thl = active and "AgentPowersCompTitleActive" or "AgentPowersCompTitleDim"
        vim.wo[w].winhighlight = ("Normal:NormalFloat,FloatBorder:%s,FloatTitle:%s"):format(bhl, thl)
      end
    end
  end

  local function redraw_wf()
    local lines, spans = { "" }, {}
    session.wf_rows = {}
    local cur_id = selected_wf().id
    for i, item in ipairs(session.wf_items) do
      local is_sel = (item.id == cur_id)
      local dot = is_sel and "●" or "○"
      lines[#lines + 1] = ("  %s %s"):format(dot, item.name)
      session.wf_rows[i] = #lines
      spans[#spans + 1] = { row = #lines, hl = is_sel and "AgentPowersCompSelected" or "Normal" }
      lines[#lines + 1] = "    " .. item.tag
      spans[#spans + 1] = { row = #lines, hl = "AgentPowersCompMuted" }
      if i < #session.wf_items then
        lines[#lines + 1] = ""
      end
    end
    set_lines(bufs.wf, lines, spans)
    if vim.api.nvim_win_is_valid(wins.wf) and session.wf_rows[session.wf_idx] then
      pcall(vim.api.nvim_win_set_cursor, wins.wf, { session.wf_rows[session.wf_idx], 2 })
    end
  end

  local function redraw_mode()
    local lines, spans = { "" }, {}
    session.mode_rows = {}
    local wf = selected_wf()
    if vim.api.nvim_win_is_valid(wins.mode) then
      pcall(vim.api.nvim_win_set_config, wins.mode, {
        title = wf.supports_policy == true and " 2 Policy " or " 2 Mode ",
        title_pos = "left",
      })
    end
    local modes = visible_modes()
    local cur_m = selected_mode().id
    for i, item in ipairs(modes) do
      local is_sel = (item.id == cur_m)
      local dot = is_sel and "●" or "○"
      lines[#lines + 1] = ("  %s %s"):format(dot, item.name)
      session.mode_rows[i] = #lines
      spans[#spans + 1] = { row = #lines, hl = is_sel and "AgentPowersCompSelected" or "Normal" }
      lines[#lines + 1] = "    " .. item.sub
      spans[#spans + 1] = { row = #lines, hl = "AgentPowersCompMuted" }
      if i < #modes then
        lines[#lines + 1] = ""
      end
    end
    set_lines(bufs.mode, lines, spans)
    if vim.api.nvim_win_is_valid(wins.mode) and session.mode_rows[session.mode_idx] then
      pcall(vim.api.nvim_win_set_cursor, wins.mode, { session.mode_rows[session.mode_idx], 2 })
    end
  end

  local function redraw_roles()
    local lines, spans = { "" }, {}
    session.role_rows = {}
    local roles_list = visible_roles()
    session.role_idx = math.max(1, math.min(#roles_list, session.role_idx))
    local inner_w = vim.api.nvim_win_is_valid(wins.roles) and vim.api.nvim_win_get_width(wins.roles) or 34
    local roles_cfg = type(config.options.roles) == "table" and config.options.roles or {}
    local lk_cfg = type(config.options.latchkey) == "table" and config.options.latchkey or {}
    local notes_cfg = type(config.options.role_notes) == "table" and config.options.role_notes or {}
    local runnable = runtime.available_profiles()
    local wf = selected_wf()
    local is_simple = wf.supports_policy ~= true and selected_mode().id == "simple"

    for i, item in ipairs(roles_list) do
      local assigned, resolved
      if item.latchkey then
        assigned = type(lk_cfg[item.id]) == "string" and lk_cfg[item.id] ~= "" and lk_cfg[item.id] or nil
        resolved = assigned
        if not resolved then
          local lk_res = runtime.resolve_latchkey()
          resolved = lk_res and lk_res[item.id] or nil
        end
      else
        assigned = type(roles_cfg[item.id]) == "string" and roles_cfg[item.id] ~= "" and roles_cfg[item.id] or nil
        resolved = assigned
        if not resolved then
          local active_profile = tostring(config.options.profile or "collaborative")
          local main_id = runtime.resolve_profile("main", nil, { profile = active_profile })
          if item.id == "auditor" and not is_simple and active_profile ~= "solo" then
            resolved = runtime.resolve_profile("auditor", main_id, { profile = active_profile })
          elseif item.id == "main" or item.id == "wiki" or not is_simple then
            resolved = runtime.resolve_profile(item.id, nil, { profile = active_profile })
          end
        end
      end

      local dimmed = is_simple and item.id ~= "main" and item.id ~= "wiki"
      local ready = resolved ~= nil and list_contains(runnable, resolved)
      local cli_txt = assigned or (resolved and (resolved .. "*") or "auto")
      local ptr = (i == session.role_idx and session.focus == 3) and "▸" or " "
      local dot = dimmed and "·" or (ready and "●" or "○")
      local left = (" %s %s  %s"):format(ptr, pad(item.name, 9), truncate(cli_txt, math.max(8, inner_w - 18)))
      local gap = math.max(1, inner_w - vim.fn.strdisplaywidth(left) - 3)
      local row1 = left .. string.rep(" ", gap) .. dot
      lines[#lines + 1] = row1
      session.role_rows[i] = #lines

      if dimmed then
        spans[#spans + 1] = { row = #lines, hl = "AgentPowersCompMuted" }
      else
        spans[#spans + 1] = { row = #lines, s = 0, e = #left, hl = i == session.role_idx and "AgentPowersCompSelected" or "Normal" }
        spans[#spans + 1] = { row = #lines, s = #row1 - #dot, e = #row1, hl = ready and "AgentPowersCompReady" or "AgentPowersCompWarn" }
      end

      local note = (not item.latchkey and type(notes_cfg[item.id]) == "string" and notes_cfg[item.id] ~= "") and notes_cfg[item.id] or item.default_note
      lines[#lines + 1] = "   " .. truncate(note, math.max(12, inner_w - 5))
      spans[#spans + 1] = { row = #lines, hl = "AgentPowersCompMuted" }
      if i < #roles_list then
        lines[#lines + 1] = ""
      end
    end
    set_lines(bufs.roles, lines, spans)
    if vim.api.nvim_win_is_valid(wins.roles) and session.role_rows[session.role_idx] then
      pcall(vim.api.nvim_win_set_cursor, wins.roles, { session.role_rows[session.role_idx], 2 })
    end
  end

  local function redraw_footer()
    local sk_desc = session.sk_desc
    if not sk_desc then
      local bundled = skills.collect({ include_runtime = true })
      local targets = skills.targets("detected")
      local installed = 0
      if targets[1] then
        for _, st in ipairs(skills.status(targets[1].dir, { include_runtime = true })) do
          if st.installed then
            installed = installed + 1
          end
        end
      end
      sk_desc = installed == #bundled and ("skills " .. installed .. "/" .. #bundled) or "link skills"
      session.sk_desc = sk_desc
    end
    local segs = session.focus == 3
        and {
          { "h/l", "panes" },
          { "j/k", "role" },
          { "↵", "assign agent" },
          { "e", "note" },
          { "g", "prepare" },
          { "K", sk_desc },
          { "q", "close" },
        }
      or {
        { "h/l", "panes" },
        { "j/k", "select" },
        { "↵", "prepare" },
        { "K", sk_desc },
        { "q", "close" },
      }
    local parts, spans = { " " }, {}
    local col = 1
    for i, s in ipairs(segs) do
      if i > 1 then
        parts[#parts + 1] = "   "
        col = col + 3
      end
      local k, d = s[1], " " .. s[2]
      spans[#spans + 1] = { row = 1, s = col, e = col + #k, hl = "AgentPowersCompFooterKey" }
      col = col + #k
      spans[#spans + 1] = { row = 1, s = col, e = col + #d, hl = "AgentPowersCompFooter" }
      col = col + #d
      parts[#parts + 1] = k .. d
    end
    set_lines(bufs.footer, { table.concat(parts) }, spans)
  end

  local function redraw_all()
    if session.closing then
      return
    end
    update_borders()
    redraw_wf()
    redraw_mode()
    redraw_roles()
    redraw_footer()
  end
  session.redraw_all = redraw_all

  local function focus_pane(idx)
    local map = { wins.wf, wins.mode, wins.roles }
    local w = map[idx]
    if w and vim.api.nvim_win_is_valid(w) then
      vim.api.nvim_set_current_win(w)
      redraw_all()
    end
  end

  local function sync_idx_from_cursor(pane_idx)
    local win_map = { wins.wf, wins.mode, wins.roles }
    local rows_map = { session.wf_rows, session.mode_rows, session.role_rows }
    local w = win_map[pane_idx]
    local rows = rows_map[pane_idx]
    if not (w and vim.api.nvim_win_is_valid(w) and type(rows) == "table" and #rows > 0) then
      return false
    end
    local cur_row = vim.api.nvim_win_get_cursor(w)[1]
    local matched = nil
    for i, r in ipairs(rows) do
      if cur_row == r or cur_row == r + 1 then
        matched = i
        break
      end
    end
    if not matched then
      return false
    end
    if pane_idx == 1 and session.wf_idx ~= matched then
      session.wf_idx = matched
      local wf = selected_wf()
      session.mode_idx = initial_mode_idx_for(wf)
      session.role_idx = math.max(1, math.min(#visible_roles(), session.role_idx))
      ap.configure({ default_workflow = wf.id })
      emit_change("workflow", "default_workflow", wf.id)
      return true
    elseif pane_idx == 2 and session.mode_idx ~= matched then
      session.mode_idx = matched
      local wf = selected_wf()
      if wf.supports_policy == true then
        local pol_id = selected_mode().id
        ap.configure({ latchkey = { policy = pol_id } })
        emit_change("latchkey_policy", "policy", pol_id)
      elseif wf.supports_mode ~= false then
        local m_id = selected_mode().id
        ap.configure({ mode = m_id, workflow_modes = { sdd = vim.NIL, audit = vim.NIL } })
        emit_change("mode", "mode", m_id)
      end
      return true
    elseif pane_idx == 3 and session.role_idx ~= matched then
      session.role_idx = matched
      return true
    end
    return false
  end

  local function prepare_selected()
    sync_idx_from_cursor(session.focus)
    local wf = selected_wf()
    local wf_id = wf.id
    local mode_id = selected_mode().id
    close_session()
    if type(opts.on_prepare) == "function" then
      opts.on_prepare(wf_id, mode_id)
    elseif wf.supports_policy == true then
      ap.launch(wf_id, { root = opts.root, policy = mode_id, submit = false })
    else
      ap.launch(wf_id, { root = opts.root, mode = wf.supports_mode ~= false and mode_id or nil, submit = false })
    end
  end

  local function pick_role_agent()
    sync_idx_from_cursor(3)
    local role = selected_role()
    local runnable = runtime.available_profiles()
    local choices = { "auto" }
    for _, name in ipairs(runnable) do
      choices[#choices + 1] = name
    end
    local prompt = role.id == "wiki" and "Assign Agent for Wiki:"
      or (role.latchkey and ("Assign Agent for Latchkey %s:"):format(role.name) or ("Assign Agent for %s:"):format(role.name))
    vim.ui.select(choices, { prompt = prompt }, function(sel)
      if not sel then
        return
      end
      local val = sel == "auto" and vim.NIL or sel
      if role.latchkey then
        ap.configure({ latchkey = { [role.id] = val } })
        emit_change("latchkey_role", role.id, val == vim.NIL and nil or val)
      else
        ap.configure({ roles = { [role.id] = val } })
        emit_change("role", role.id, val == vim.NIL and nil or val)
      end
      redraw_all()
    end)
  end

  local function edit_role_note()
    sync_idx_from_cursor(3)
    local role = selected_role()
    if not role.editable then
      vim.notify("agent-powers: Main role identity stays fixed", vim.log.levels.INFO)
      return
    end
    local cur = (config.options.role_notes and config.options.role_notes[role.id]) or role.default_note
    vim.ui.input({ prompt = ("%s note: "):format(role.name), default = cur }, function(input)
      if input == nil then
        return
      end
      local val = vim.trim(input)
      if val == "" then
        val = role.default_note
      end
      ap.configure({ role_notes = { [role.id] = val } })
      emit_change("role_note", role.id, val)
      redraw_all()
    end)
  end

  local function bind_keys(buf, idx)
    local bopts = { buffer = buf, silent = true, nowait = true }
    vim.keymap.set("n", "1", function() focus_pane(1) end, bopts)
    vim.keymap.set("n", "2", function() focus_pane(2) end, bopts)
    vim.keymap.set("n", "3", function() focus_pane(3) end, bopts)
    vim.keymap.set("n", "<Tab>", function() focus_pane((idx % 3) + 1) end, bopts)
    vim.keymap.set("n", "<S-Tab>", function() focus_pane(((idx + 1) % 3) + 1) end, bopts)
    vim.keymap.set("n", "h", function() if idx > 1 then focus_pane(idx - 1) end end, bopts)
    vim.keymap.set("n", "<C-h>", function() if idx > 1 then focus_pane(idx - 1) end end, bopts)
    vim.keymap.set("n", "l", function() if idx < 3 then focus_pane(idx + 1) end end, bopts)
    vim.keymap.set("n", "<C-l>", function() if idx < 3 then focus_pane(idx + 1) end end, bopts)

    local function step(delta)
      if idx == 1 then
        session.wf_idx = ((session.wf_idx - 1 + delta) % #session.wf_items) + 1
        local wf = selected_wf()
        session.mode_idx = initial_mode_idx_for(wf)
        session.role_idx = math.max(1, math.min(#visible_roles(), session.role_idx))
        ap.configure({ default_workflow = wf.id })
        emit_change("workflow", "default_workflow", wf.id)
      elseif idx == 2 then
        local modes = visible_modes()
        session.mode_idx = ((session.mode_idx - 1 + delta) % #modes) + 1
        local wf = selected_wf()
        if wf.supports_policy == true then
          local pol_id = selected_mode().id
          ap.configure({ latchkey = { policy = pol_id } })
          emit_change("latchkey_policy", "policy", pol_id)
        elseif wf.supports_mode ~= false then
          local m_id = selected_mode().id
          ap.configure({ mode = m_id, workflow_modes = { sdd = vim.NIL, audit = vim.NIL } })
          emit_change("mode", "mode", m_id)
        end
      else
        local roles_list = visible_roles()
        session.role_idx = ((session.role_idx - 1 + delta) % #roles_list) + 1
      end
      redraw_all()
    end

    vim.keymap.set("n", "j", function() step(1) end, bopts)
    vim.keymap.set("n", "<Down>", function() step(1) end, bopts)
    vim.keymap.set("n", "k", function() step(-1) end, bopts)
    vim.keymap.set("n", "<Up>", function() step(-1) end, bopts)

    if idx == 3 then
      vim.keymap.set("n", "<CR>", pick_role_agent, bopts)
      vim.keymap.set("n", "<2-LeftMouse>", pick_role_agent, bopts)
      vim.keymap.set("n", "e", edit_role_note, bopts)
    else
      vim.keymap.set("n", "<CR>", prepare_selected, bopts)
      vim.keymap.set("n", "<2-LeftMouse>", prepare_selected, bopts)
    end

    vim.keymap.set("n", "g", prepare_selected, bopts)
    vim.keymap.set("n", "K", function()
      ap.link_skills({ scope = "detected" })
      redraw_all()
    end, bopts)
    vim.keymap.set("n", "q", close_session, bopts)
    vim.keymap.set("n", "<Esc>", close_session, bopts)
  end

  bind_keys(bufs.wf, 1)
  bind_keys(bufs.mode, 2)
  bind_keys(bufs.roles, 3)

  vim.api.nvim_create_autocmd("CursorMoved", {
    group = group,
    buffer = bufs.wf,
    callback = function()
      if not session.closing and sync_idx_from_cursor(1) then
        redraw_all()
      end
    end,
  })
  vim.api.nvim_create_autocmd("CursorMoved", {
    group = group,
    buffer = bufs.mode,
    callback = function()
      if not session.closing and sync_idx_from_cursor(2) then
        redraw_all()
      end
    end,
  })
  vim.api.nvim_create_autocmd("CursorMoved", {
    group = group,
    buffer = bufs.roles,
    callback = function()
      if not session.closing and sync_idx_from_cursor(3) then
        redraw_all()
      end
    end,
  })
  vim.api.nvim_create_autocmd("WinEnter", {
    group = group,
    callback = function()
      if session.closing then
        return
      end
      local cur = vim.api.nvim_get_current_win()
      if cur == wins.wf or cur == wins.mode or cur == wins.roles then
        redraw_all()
      end
    end,
  })
  vim.api.nvim_create_autocmd("WinClosed", {
    group = group,
    callback = function(ev)
      if session.closing then
        return
      end
      local cw = tonumber(ev.match)
      if cw == wins.wf or cw == wins.mode or cw == wins.roles then
        vim.schedule(close_session)
      end
    end,
  })
  vim.api.nvim_create_autocmd("VimResized", {
    group = group,
    callback = function()
      vim.schedule(function()
        if session.closing then
          return
        end
        local nl = compute_layout()
        local map = { { wins.wf, nl.wf }, { wins.mode, nl.mode }, { wins.roles, nl.roles }, { wins.footer, nl.footer } }
        for _, m in ipairs(map) do
          if m[1] and vim.api.nvim_win_is_valid(m[1]) then
            pcall(vim.api.nvim_win_set_config, m[1], {
              relative = "editor",
              row = m[2].row,
              col = m[2].col,
              width = m[2].width,
              height = m[2].height,
            })
          end
        end
        redraw_all()
      end)
    end,
  })

  redraw_all()
  return bufs.wf, wins.wf
end

return M
