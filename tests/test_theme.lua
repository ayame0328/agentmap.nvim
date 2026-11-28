-- Colors (theme.lua, DESIGN-v0.2-controls appendix F): theme = "default" with empty colors changes
-- nothing, colors / "neon" define every role, colors beat the theme, the setup_highlights() of
-- renderer / graph / anim do not wipe theme colors, bad values do not crash, show() opens and closes,
-- and apply() after :colorscheme brings the colors back.
local t = require("t")
local config = require("agentmap.config")
local theme = require("agentmap.theme")
local renderer = require("agentmap.renderer")
local graph = require("agentmap.graph")
local anim = require("agentmap.anim")

local function all_agentmap()
  local out = {}
  for name, v in pairs(vim.api.nvim_get_hl(0, {})) do
    if name:match("^AgentMap") then out[name] = v end
  end
  return out
end

local function fg(name)
  local got = vim.api.nvim_get_hl(0, { name = name, link = false })
  return got.fg and ("#%06x"):format(got.fg) or nil
end

local function base()
  renderer.setup_highlights()
  graph.setup_highlights()
  anim.setup_highlights()
end

-- 知らせを拾う
local notes = {}
local real_notify = vim.notify
vim.notify = function(msg, level) notes[#notes + 1] = { msg = msg, level = level } end

vim.o.background = "dark"

-- ------------------------------------------------------------
-- 0. 既定では何も変わらない（完了の条件）
-- ------------------------------------------------------------
t.run("default は 1 色も変えない", function()
  config.setup({})
  base()
  local before = all_agentmap()
  t.ok(next(before) ~= nil, "色の名前が定義済み")
  local defs = theme.apply()
  t.eq(defs, {}, "apply() は何も定義しない")
  t.eq(all_agentmap(), before, "apply() の前後で全部の AgentMap* が同じ")
  config.setup({ theme = "default", colors = {} })
  theme.apply()
  t.eq(all_agentmap(), before, "theme = default・colors = {} を明示しても同じ")
  t.eq(config.get().theme, "default", "既定の theme")
  t.eq(config.get().colors, {}, "既定の colors")
  t.eq(package.loaded["agentmap.theme"] ~= nil, true, "（試験では読み込み済み）")
end)

-- ------------------------------------------------------------
-- (a) colors の 1 役割
-- ------------------------------------------------------------
t.run("(a) colors.running", function()
  config.setup({ colors = { running = "#00ff9c" } })
  base()
  theme.apply()
  t.eq(fg("AgentMapRunning"), "#00ff9c", "AgentMapRunning の fg")
  local got = vim.api.nvim_get_hl(0, { name = "AgentMapRunning" })
  t.eq(got.bold, true, "running の太字は残る")
  t.ok(type(got.ctermfg) == "number", "ctermfg も入る")
  t.eq(fg("AgentMapDone"), "#3fb950", "書いていない役割（done）は既定のまま")
  -- AgentMapCtlLive は AgentMapRunning への link なので、同じ色になる
  t.eq(fg("AgentMapCtlLive"), "#00ff9c", "CtlLive も running の色に従う")
end)

-- ------------------------------------------------------------
-- (b) neon で全部の役割が定義される
-- ------------------------------------------------------------
t.run("(b) neon", function()
  config.setup({ theme = "neon" })
  base()
  local defs = theme.apply()
  for _, r in ipairs(theme.ROLES) do
    for _, g in ipairs(r.groups) do
      t.ok(defs[g[1]] ~= nil, "neon が " .. g[1] .. " を定義する")
      t.ok(fg(g[1]) ~= nil, g[1] .. " に fg がある")
    end
  end
  t.eq(fg("AgentMapRunning"), theme.THEMES.neon.running, "running")
  t.eq(fg("AgentMapFailed"), theme.THEMES.neon.failed, "failed")
  t.eq(fg("AgentMapRework"), theme.THEMES.neon.failed, "rework は failed と同じ色")
  t.eq(fg("AgentMapFlow2"), theme.THEMES.neon.light, "光の本体は light の色")
  t.eq(fg("AgentMapFlowBack2"), theme.THEMES.neon.done, "戻りの光は done の色")
  t.eq(fg("AgentMapFlowWait2"), theme.THEMES.neon.waiting, "確認待ちの光は waiting の色")
  -- anim.lua の PALETTE と同じ段の名前を全部定義する
  for _, fam in ipairs({ "AgentMapFlow", "AgentMapFlowBack", "AgentMapFlowWait" }) do
    for i = 1, 3 do t.ok(defs[fam .. i] ~= nil, fam .. i .. " を定義") end
    t.ok(defs[fam .. "4"] == nil, fam .. "4 は無い")
  end
  local got = vim.api.nvim_get_hl(0, { name = "AgentMapRunning" })
  t.ok(got.default == nil or got.default == false, "default = true を付けない")
end)

-- ------------------------------------------------------------
-- (c) colors が neon に勝つ／利用者の直の定義に neon が勝つ
-- ------------------------------------------------------------
t.run("(c) 強さの順", function()
  vim.api.nvim_set_hl(0, "AgentMapDone", { fg = "#123456" }) -- 利用者が直に定義
  config.setup({ theme = "neon", colors = { running = "#00ff9c", done = { fg = "#abcdef", italic = true } } })
  theme.apply()
  t.eq(fg("AgentMapRunning"), "#00ff9c", "colors > neon")
  t.eq(fg("AgentMapDone"), "#abcdef", "表で渡した done")
  t.eq(vim.api.nvim_get_hl(0, { name = "AgentMapDone" }).italic, true, "表の italic も入る")
  t.eq(fg("AgentMapFlowBack2"), "#abcdef", "表の done から戻りの光も作る")
  t.eq(fg("AgentMapFailed"), theme.THEMES.neon.failed, "neon > 利用者の直の定義（書いていない役割は neon）")
end)

-- ------------------------------------------------------------
-- (d) 既存の setup_highlights() を後から呼んでも消えない
-- ------------------------------------------------------------
t.run("(d) 既存の setup_highlights の後", function()
  config.setup({ theme = "neon", colors = { running = "#00ff9c" } })
  theme.apply()
  local before = all_agentmap()
  renderer.setup_highlights()
  graph.setup_highlights()
  anim.setup_highlights()
  t.eq(fg("AgentMapRunning"), "#00ff9c", "running が残る")
  t.eq(fg("AgentMapPaused"), theme.THEMES.neon.paused, "paused（graph の色）が残る")
  t.eq(fg("AgentMapCtlPass"), theme.THEMES.neon.pass, "pass（graph の link）が残る")
  t.eq(fg("AgentMapFlow2"), theme.THEMES.neon.light, "光（anim の色）が残る")
  t.eq(all_agentmap(), before, "全部の AgentMap* が同じ")
  -- background の切り替えでも anim は theme の光を上書きしない
  vim.o.background = "dark"
  anim.setup_highlights()
  t.eq(fg("AgentMapFlow2"), theme.THEMES.neon.light, "anim をもう一度呼んでも残る")
end)

-- ------------------------------------------------------------
-- 既定に戻す・明るい背景
-- ------------------------------------------------------------
t.run("default に戻すと既定の色に戻る", function()
  config.setup({ theme = "neon" })
  theme.apply()
  config.setup({})
  theme.apply()
  t.eq(fg("AgentMapRunning"), "#e3b341", "running が既定の黄に戻る")
  t.eq(fg("AgentMapPaused"), "#f0883e", "paused が既定の橙に戻る")
  t.eq(fg("AgentMapFlow2"), "#e3b341", "光が anim の既定に戻る")
  t.eq(vim.api.nvim_get_hl(0, { name = "AgentMapEdge" }).link, "Comment", "edge は Comment への link に戻る")
  t.eq(next(theme._ours), nil, "覚えている色が無い")
  -- 戻した後は、また何もしない
  local before = all_agentmap()
  theme.apply()
  t.eq(all_agentmap(), before, "戻した後の apply() は何も変えない")
end)

t.run("neon は明るい背景では当てない", function()
  vim.o.background = "light"
  base()
  config.setup({ theme = "neon", colors = { review = "#0055ff" } })
  local defs = theme.apply()
  t.ok(defs.AgentMapRunning == nil, "light では neon の running を当てない")
  t.eq(fg("AgentMapReview"), "#0055ff", "colors は明るい背景でも当てる")
  local lines = theme.sample_lines()
  t.matches(table.concat(lines, "\n"), "dark", "見本の画面で知らせる")
  vim.o.background = "dark"
  base()
  theme.apply()
  t.eq(fg("AgentMapRunning"), theme.THEMES.neon.running, "dark に戻せば neon を当てる")
  config.setup({})
  theme.apply()
end)

-- ------------------------------------------------------------
-- (e) 不正な値で落ちない
-- ------------------------------------------------------------
t.run("(e) 不正な値", function()
  notes = {}
  local c = config.setup({
    theme = "rainbow",
    colors = { running = "not-a-color", nosuch = "#ff0000", done = 42, failed = { fg = "#zzzzzz" }, review = "Red" },
  })
  t.eq(c.theme, "default", "知らない theme は default")
  t.eq(c.colors, { review = "#ff0000" }, "読める色（色の名前）だけ残る")
  t.eq(#notes, 5, "5 件知らせる")
  for _, n in ipairs(notes) do t.eq(n.level, vim.log.levels.WARN, "WARN で知らせる") end
  t.ok(pcall(theme.apply), "apply() は落ちない")
  t.eq(fg("AgentMapReview"), "#ff0000", "読めた色は当たる")
  -- 同じ setup をもう一度呼んでも知らせない（1 回だけ）
  config.setup({ theme = "rainbow", colors = { running = "not-a-color" } })
  t.eq(#notes, 5, "2 回目は知らせない")
  local c2 = config.setup({ colors = "red" })
  t.eq(c2.colors, {}, "表でない colors は捨てる")
  t.eq(c2.theme, "default", "theme は default のまま")
  -- config を通らずに変な表が来ても落ちない
  local defs = theme.resolve({ theme = "neon", colors = { running = { fg = 12, nosuch_attr = true } } })
  t.ok(type(defs) == "table", "resolve は表を返す")
  config.setup({})
  theme.apply()
end)

-- ------------------------------------------------------------
-- (f) show()
-- ------------------------------------------------------------
t.run("(f) show() が開いて閉じる", function()
  config.setup({ theme = "neon", colors = { running = "#00ff9c" } })
  theme.apply()
  local wins = #vim.api.nvim_list_wins()
  local buf, win = theme.show()
  t.ok(vim.api.nvim_win_is_valid(win), "窓が開く")
  t.eq(#vim.api.nvim_list_wins(), wins + 1, "窓が 1 つ増える")
  local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
  for _, r in ipairs(theme.ROLES) do
    t.matches(text, "\n" .. r.name .. " ", "役割 " .. r.name .. " の行")
    for _, g in ipairs(r.groups) do t.matches(text, g[1], g[1] .. " の名前") end
  end
  t.matches(text, "AgentMapRunning%s+#00ff9c", "running の今の色")
  t.matches(text, "neon", "配色の名前")
  t.matches(text, "✓12 ✗3 %?1", "縁の印の見本")
  local marks = vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true })
  local groups = {}
  for _, m in ipairs(marks) do groups[m[4].hl_group] = true end
  t.ok(groups.AgentMapRunning and groups.AgentMapFlow1 and groups.AgentMapCtlBlock, "見本がその色で描かれる")
  t.eq(vim.bo[buf].modifiable, false, "書き換えられない")
  vim.api.nvim_set_current_win(win)
  vim.api.nvim_feedkeys("q", "x", false)
  t.ok(not vim.api.nvim_win_is_valid(win), "q で閉じる")
  t.eq(#vim.api.nvim_list_wins(), wins, "窓の数が戻る")
  config.setup({})
  theme.apply()
end)

-- ------------------------------------------------------------
-- (g) :colorscheme の後に apply() で戻る
-- ------------------------------------------------------------
t.run("(g) colorscheme の切り替え", function()
  config.setup({ theme = "neon", colors = { running = "#00ff9c" } })
  base()
  theme.apply()
  -- init.lua の ColorScheme の autocmd（hl()）を通さず、apply() だけで戻ることを見る
  vim.cmd("noautocmd colorscheme default")
  base() -- init.lua の hl() と同じ順（各ファイルの既定 → apply）
  t.eq(fg("AgentMapRunning"), "#e3b341", "colorscheme で一度既定に戻る")
  theme.apply()
  t.eq(fg("AgentMapRunning"), "#00ff9c", "apply() で colors が戻る")
  t.eq(fg("AgentMapFailed"), theme.THEMES.neon.failed, "apply() で neon が戻る")
  t.eq(fg("AgentMapFlow2"), theme.THEMES.neon.light, "光も戻る")
  config.setup({})
  theme.apply()
end)

-- ------------------------------------------------------------
-- 色の計算
-- ------------------------------------------------------------
t.run("色の計算", function()
  t.eq(theme.parse_color("#ABCDEF"), "#abcdef", "大文字は小文字に")
  t.eq(theme.parse_color("#abc"), nil, "3 桁は受けない")
  t.eq(theme.parse_color(""), nil, "空")
  t.eq(theme.cterm_of("#000000"), 16, "黒")
  t.eq(theme.cterm_of("#ffffff"), 231, "白")
  t.eq(theme.cterm_of("#00ff00"), 46, "緑")
  t.eq(theme.cterm_of("#808080"), 244, "灰")
end)

vim.notify = real_notify
t.done()
