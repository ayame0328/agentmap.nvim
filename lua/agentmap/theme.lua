-- agentmap/theme.lua ... color themes and per-role color overrides (DESIGN-v0.2-controls appendix F).
--   Maps each role ("running", "failed", "light", ...) to the highlight groups that draw it, holds the
--   "neon" palette, and defines the groups from config `theme` / `colors`. Loaded only when called
--   (init.lua's hl() and :AgentMapColors); with theme = "default" and empty colors it does nothing.
--   renderer / graph / anim keep their own setup_highlights(); apply() runs after them and overrides.
--   役割 → 色の名前の対応表はここが正本。動きや常駐の処理は無い（色を定義するだけ）。
local M = {}

-- ------------------------------------------------------------
-- 役割と色の名前（付録 F の表）
-- ------------------------------------------------------------
-- groups: { 色の名前, 文字列で色を渡されたときに足す飾り }
M.ROLES = {
  { name = "pending", groups = { { "AgentMapPending", {} } } },
  { name = "running", groups = { { "AgentMapRunning", { bold = true } } } },
  { name = "review", groups = { { "AgentMapReview", {} } } },
  { name = "done", groups = { { "AgentMapDone", {} } } },
  { name = "failed", groups = { { "AgentMapFailed", { bold = true, underline = true } }, { "AgentMapRework", {} } } },
  { name = "waiting", groups = { { "AgentMapWaiting", { bold = true } } } },
  { name = "paused", groups = { { "AgentMapPaused", { bold = true } } } },
  { name = "pass", groups = { { "AgentMapCtlPass", {} } } },
  { name = "blocked", groups = { { "AgentMapCtlBlock", {} } } },
  { name = "unknown", groups = { { "AgentMapCtlUnknown", {} } } },
  { name = "edge", groups = { { "AgentMapEdge", {} } } },
  { name = "header", groups = { { "AgentMapHeader", { bold = true } } } },
  -- 矢印の光。anim.lua の PALETTE と同じ 3 段（1 = 先頭、2 = 本体、3 = 尾）
  { name = "light", groups = { { "AgentMapFlow1", {} }, { "AgentMapFlow2", {} }, { "AgentMapFlow3", {} } } },
}

-- 光の 3 系統。light は前向きの光。戻り（Back）と確認待ち（Wait）は done / waiting の色から作る
local FLOW_FAMILIES = { light = "AgentMapFlow", done = "AgentMapFlowBack", waiting = "AgentMapFlowWait" }

local ROLE_SET = {}
for _, r in ipairs(M.ROLES) do ROLE_SET[r.name] = r end

--- Sorted list of role names.
---@return string[]
function M.role_names()
  local out = {}
  for _, r in ipairs(M.ROLES) do out[#out + 1] = r.name end
  return out
end

--- True when `name` is a known role.
function M.is_role(name)
  return ROLE_SET[name] ~= nil
end

-- ------------------------------------------------------------
-- 配色
-- ------------------------------------------------------------
-- default は空（何もしない）。neon は暗い背景向け：黒地に彩度の高い緑・赤・シアン・紫
M.THEMES = {
  default = {},
  neon = {
    pending = "#5f6f8a",
    running = "#00f0ff",
    review = "#2979ff",
    done = "#39ff14",
    failed = "#ff1744",
    waiting = "#d500f9",
    paused = "#ffab00",
    pass = "#39ff14",
    blocked = "#ff1744",
    unknown = "#ffea00",
    edge = "#1f6f8b",
    header = "#ff2bd6",
    light = "#00f0ff",
  },
}

-- 明るい背景では当てない配色（蛍光色は白地で読めないため）
local DARK_ONLY = { neon = true }

--- True when `name` is a known theme.
function M.is_theme(name)
  return type(name) == "string" and M.THEMES[name] ~= nil
end

-- ------------------------------------------------------------
-- 色の計算
-- ------------------------------------------------------------
--- "#rrggbb" or a color name → lower-case "#rrggbb", or nil when it cannot be read as a color.
function M.parse_color(v)
  if type(v) ~= "string" then return nil end
  if v:match("^#%x%x%x%x%x%x$") then return v:lower() end
  if v:match("^#") or v == "" then return nil end
  local ok, n = pcall(vim.api.nvim_get_color_by_name, v)
  if ok and type(n) == "number" and n >= 0 then return ("#%06x"):format(n) end
  return nil
end

local function rgb(hex)
  return tonumber(hex:sub(2, 3), 16), tonumber(hex:sub(4, 5), 16), tonumber(hex:sub(6, 7), 16)
end

local function hex_of(r, g, b)
  local c = function(x) return math.max(0, math.min(255, math.floor(x + 0.5))) end
  return ("#%02x%02x%02x"):format(c(r), c(g), c(b))
end

-- a と b を t（0〜1、b の割合）で混ぜる
local function mix(a, b, t)
  local r1, g1, b1 = rgb(a)
  local r2, g2, b2 = rgb(b)
  return hex_of(r1 + (r2 - r1) * t, g1 + (g2 - g1) * t, b1 + (b2 - b1) * t)
end

local CUBE = { 0, 95, 135, 175, 215, 255 }
local ANSI8 = { "#000000", "#cd0000", "#00cd00", "#cdcd00", "#0000ee", "#cd00cd", "#00cdcd", "#e5e5e5" }

local function dist(r, g, b, hex)
  local r2, g2, b2 = rgb(hex)
  return (r - r2) ^ 2 + (g - g2) ^ 2 + (b - b2) ^ 2
end

-- 端末が 16 色未満と名乗るときだけ true（UI が無い headless では 256 色として扱う）
local function under16()
  if vim.o.termguicolors then return false end
  local ui = vim.api.nvim_list_uis()[1]
  local n = ui and tonumber(ui.term_colors) or nil
  return n ~= nil and n < 16
end

--- Nearest terminal color index for "#rrggbb": 0-7 when the terminal reports fewer than 16 colors,
--- otherwise 16-255 (the 6x6x6 cube or the gray ramp).
function M.cterm_of(hex)
  local r, g, b = rgb(hex)
  if under16() then
    local best, bi = math.huge, 0
    for i, h in ipairs(ANSI8) do
      local d = dist(r, g, b, h)
      if d < best then best, bi = d, i - 1 end
    end
    return bi
  end
  local function step(x)
    local bi, bd = 1, math.huge
    for i, v in ipairs(CUBE) do
      if math.abs(x - v) < bd then bi, bd = i, math.abs(x - v) end
    end
    return bi - 1
  end
  local ri, gi, bi = step(r), step(g), step(b)
  local cube = 16 + 36 * ri + 6 * gi + bi
  local cd = dist(r, g, b, hex_of(CUBE[ri + 1], CUBE[gi + 1], CUBE[bi + 1]))
  local gray = math.max(0, math.min(23, math.floor(((r + g + b) / 3 - 8) / 10 + 0.5)))
  local gv = 8 + gray * 10
  local gd = dist(r, g, b, hex_of(gv, gv, gv))
  return gd < cd and (232 + gray) or cube
end

local function background_hex()
  local ok, n = pcall(vim.api.nvim_get_hl, 0, { name = "Normal", link = false })
  if ok and type(n) == "table" and type(n.bg) == "number" then return ("#%06x"):format(n.bg) end
  return vim.o.background == "light" and "#ffffff" or "#000000"
end

-- ------------------------------------------------------------
-- 定義の組み立て
-- ------------------------------------------------------------
-- 文字列の色 → 1 つの色の名前の定義
local function from_hex(hex, extra)
  local v = vim.deepcopy(extra or {})
  v.fg, v.ctermfg = hex, M.cterm_of(hex)
  return v
end

-- 表で渡された定義（nvim_set_hl の形）。default は外し、fg が文字列で ctermfg が無ければ足す
local function from_table(tbl)
  local v = vim.deepcopy(tbl)
  v.default = nil
  if type(v.fg) == "string" then
    local hex = M.parse_color(v.fg)
    v.fg = hex or v.fg
    if hex and v.ctermfg == nil then v.ctermfg = M.cterm_of(hex) end
  end
  return v
end

-- 1 色から光の 3 段を作る：1 = 先頭（白か黒へ寄せて太字）、2 = その色、3 = 背景へ寄せた尾
local function flow_steps(prefix, hex)
  local light_bg = vim.o.background == "light"
  local head = mix(hex, light_bg and "#000000" or "#ffffff", 0.6)
  local tail = mix(hex, background_hex(), 0.55)
  -- 16 色未満の端末では先頭を反転で見せる（anim.lua と同じ）
  local low = under16()
  return {
    [prefix .. "1"] = low and { bold = true, reverse = true } or from_hex(head, { bold = true }),
    [prefix .. "2"] = from_hex(hex),
    [prefix .. "3"] = from_hex(tail),
  }
end

-- 役割 1 つ分の { 色の名前 = 定義 }
local function defs_of(role, value)
  local out = {}
  local r = ROLE_SET[role]
  if not r then return out end
  if type(value) == "string" then
    local hex = M.parse_color(value)
    if not hex then return out end
    if role == "light" then return flow_steps("AgentMapFlow", hex) end
    for _, g in ipairs(r.groups) do out[g[1]] = from_hex(hex, g[2]) end
    if FLOW_FAMILIES[role] then
      for k, v in pairs(flow_steps(FLOW_FAMILIES[role], hex)) do out[k] = v end
    end
  elseif type(value) == "table" then
    local v = from_table(value)
    for _, g in ipairs(r.groups) do out[g[1]] = vim.deepcopy(v) end
    -- 表で渡された done / waiting は、fg が読めれば光の系統もその色から作る
    local hex = type(v.fg) == "string" and M.parse_color(v.fg) or nil
    if hex and FLOW_FAMILIES[role] and role ~= "light" then
      for k, s in pairs(flow_steps(FLOW_FAMILIES[role], hex)) do out[k] = s end
    end
  end
  return out
end

--- The group definitions `apply()` would set for this configuration, as { group = attrs }.
--- Order of strength: `colors` > `theme`. Empty for theme = "default" with empty colors,
--- and the theme part is left out when the theme is dark-only and 'background' is "light".
---@param cfg? table { theme = string, colors = table } (default: config.get())
---@return table
function M.resolve(cfg)
  cfg = cfg or require("agentmap.config").get()
  local out = {}
  local name = type(cfg.theme) == "string" and cfg.theme or "default"
  local pal = M.THEMES[name] or {}
  if DARK_ONLY[name] and vim.o.background == "light" then pal = {} end
  for _, r in ipairs(M.ROLES) do
    if pal[r.name] ~= nil then
      for k, v in pairs(defs_of(r.name, pal[r.name])) do out[k] = v end
    end
  end
  -- colors は配色の後に重ねる（強さの順）。light より done / waiting を後に書いた人でも同じになるよう、
  -- 役割の順で重ねる
  local colors = type(cfg.colors) == "table" and cfg.colors or {}
  for _, r in ipairs(M.ROLES) do
    if colors[r.name] ~= nil then
      for k, v in pairs(defs_of(r.name, colors[r.name])) do out[k] = v end
    end
  end
  return out
end

-- ------------------------------------------------------------
-- 適用
-- ------------------------------------------------------------
local ours = {} -- 色の名前 → apply() が定義した直後の nvim_get_hl（戻すときの目印）
local warned = {}

local function warn_once(key, vars)
  local msg = require("agentmap.i18n").t(key, vars)
  if warned[msg] then return end
  warned[msg] = true
  vim.notify("AgentMap: " .. msg, vim.log.levels.WARN)
end

local function current(name)
  local ok, got = pcall(vim.api.nvim_get_hl, 0, { name = name, link = true })
  return ok and got or {}
end

-- 前に当てた色を外して、各ファイルの既定を定義し直す（利用者が後から定義した色の名前は触らない）
local function release(names)
  local any = false
  for _, name in ipairs(names) do
    if ours[name] and vim.deep_equal(current(name), ours[name]) then
      -- nvim_set_hl(0, name, {}) で空にした後は default = true の link が付かないので :highlight clear
      pcall(vim.cmd, "highlight clear " .. name)
      any = true
    end
    ours[name] = nil
  end
  if not any then return end
  local ok, r = pcall(require, "agentmap.renderer")
  if ok and r.setup_highlights then pcall(r.setup_highlights) end
  local okg, g = pcall(require, "agentmap.graph")
  if okg and type(g.setup_highlights) == "function" then pcall(g.setup_highlights) end
end

--- Define the highlight groups from config `theme` and `colors` (appendix F).
--- Does nothing with theme = "default" and empty colors, unless an earlier apply() set groups:
--- those are then given back to the defaults of renderer / graph / anim.
--- Groups are set without `default = true`, so they win over a color scheme; call this after the
--- setup_highlights() of renderer / graph / anim (init.lua's hl() does).
---@return table the definitions that were set ({ group = attrs })
function M.apply()
  local defs = M.resolve()
  local gone = {}
  for name in pairs(ours) do
    if defs[name] == nil then gone[#gone + 1] = name end
  end
  if #gone > 0 then release(gone) end
  if next(defs) == nil then return defs end
  for name, val in pairs(defs) do
    local ok, err = pcall(vim.api.nvim_set_hl, 0, name, val)
    if ok then
      ours[name] = current(name)
    else
      ours[name] = nil
      warn_once("theme.bad_value", { name = name, err = tostring(err) })
    end
  end
  return defs
end

-- ------------------------------------------------------------
-- 見本の画面
-- ------------------------------------------------------------
local function color_text(name)
  local ok, got = pcall(vim.api.nvim_get_hl, 0, { name = name, link = false })
  if ok and type(got) == "table" and type(got.fg) == "number" then return ("#%06x"):format(got.fg) end
  return "-"
end

local function pad(s, w)
  local n = vim.fn.strdisplaywidth(s)
  return n >= w and (s .. " ") or (s .. string.rep(" ", w - n))
end

--- Build the lines and highlights of the color sample screen.
---@return string[] lines, table marks ({ row0, col0, col1, group })
function M.sample_lines()
  local i18n = require("agentmap.i18n")
  local cfg = require("agentmap.config").get()
  local lines, marks = {}, {}
  local name = type(cfg.theme) == "string" and cfg.theme or "default"
  lines[#lines + 1] = i18n.t("theme.show_title", { theme = name })
  if DARK_ONLY[name] and vim.o.background == "light" then
    lines[#lines + 1] = i18n.t("theme.show_dark_only", { theme = name })
  end
  lines[#lines + 1] = ""
  local w1, w2 = 10, 20
  lines[#lines + 1] = pad(i18n.t("theme.col_role"), w1) .. pad(i18n.t("theme.col_group"), w2)
    .. pad(i18n.t("theme.col_color"), 9) .. i18n.t("theme.col_sample")
  local sample = i18n.t("theme.sample")
  for _, r in ipairs(M.ROLES) do
    for gi, g in ipairs(r.groups) do
      local head = pad(gi == 1 and r.name or "", w1) .. pad(g[1], w2) .. pad(color_text(g[1]), 9)
      local s = (r.name == "light") and "━━━━━━" or sample
      lines[#lines + 1] = head .. s
      marks[#marks + 1] = { #lines - 1, #head, #head + #s, g[1] }
    end
  end
  -- 箱の縁の印（graph.lua §6.1 と同じ字）
  lines[#lines + 1] = ""
  local mk = (cfg.controls and cfg.controls.marks) or {}
  local label = pad(i18n.t("theme.marks_label"), w1 + w2 + 9)
  local line, col = label .. "└ ", #label + #"└ "
  for _, p in ipairs({ { mk.pass or "✓", "12", "AgentMapCtlPass" }, { mk.block or "✗", "3", "AgentMapCtlBlock" },
    { mk.unknown or "?", "1", "AgentMapCtlUnknown" } }) do
    local s = p[1] .. p[2]
    marks[#marks + 1] = { #lines, col, col + #s, p[3] }
    line = line .. s .. " "
    col = col + #s + 1
  end
  lines[#lines + 1] = line .. "───┘"
  marks[#marks + 1] = { #lines - 1, #label, #label + #"└ ", "AgentMapEdge" }
  lines[#lines + 1] = ""
  lines[#lines + 1] = i18n.t("theme.show_hint")
  return lines, marks
end

local ns = vim.api.nvim_create_namespace("agentmap_theme")

--- Open a scratch window listing every role: role name, group name, current color and a sample
--- drawn in that color, plus a sample of the box-edge marks. `q` / <Esc> closes it.
--- Change the config and open it again to see the result.
---@return integer buf, integer win
function M.show()
  pcall(M.apply) -- 今の設定を当ててから並べる（設定を変えて開き直せば、そのまま見える）
  local lines, marks = M.sample_lines()
  local b = vim.api.nvim_create_buf(false, true)
  vim.bo[b].bufhidden = "wipe"
  vim.api.nvim_buf_set_lines(b, 0, -1, false, lines)
  for _, m in ipairs(marks) do
    pcall(vim.api.nvim_buf_set_extmark, b, ns, m[1], m[2], { end_col = m[3], hl_group = m[4] })
  end
  vim.bo[b].modifiable = false
  vim.bo[b].filetype = "agentmap-colors"
  local width = 0
  for _, l in ipairs(lines) do width = math.max(width, vim.fn.strdisplaywidth(l)) end
  width = math.min(width + 2, math.max(20, vim.o.columns - 4))
  local height = math.min(#lines, math.max(3, vim.o.lines - 4))
  local win = vim.api.nvim_open_win(b, true, {
    relative = "editor", width = width, height = height,
    row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1),
    col = math.max(0, math.floor((vim.o.columns - width) / 2)),
    style = "minimal", border = "rounded", title = " AgentMap colors ", title_pos = "center",
  })
  for _, k in ipairs({ "q", "<Esc>" }) do
    vim.keymap.set("n", k, function() pcall(vim.api.nvim_win_close, win, true) end, { buffer = b, nowait = true })
  end
  return b, win
end

M._warned = warned
M._ours = ours

return M
