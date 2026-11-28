-- The map's flow direction from the UI side (DESIGN-v0.2-vertical §5.1, §5.3, §5.4, §9.2; appendix F:
-- the default is "down"): config.direction and its check, the `V` key (map <-> list, notices, the direction
-- kept across flows and runs), the `?` list, the width the map is laid out for (open = "tab" with other
-- windows in the same tab, the detail window, open = "vsplit"), redrawing on WinResized only when that width
-- changes, `n` / Enter / `c` on the top-to-bottom map, and the flow light on its lines.
--   Parts that read layout.dir or need the top-to-bottom map come from graph.lua (L1); they fail until it is in.
local t = require("t")
local here = vim.g.agentmap_test_dir
vim.o.columns, vim.o.lines = 200, 50

local config = require("agentmap.config")
local i18n = require("agentmap.i18n")
local keymaps = require("agentmap.keymaps")
local graph = require("agentmap.graph")
local renderer = require("agentmap.renderer")
local anim = require("agentmap.anim")
local ui = require("agentmap.ui")

local notes = {}
vim.notify = function(m) notes[#notes + 1] = tostring(m) end
local function count_noted(s)
  local n = 0
  for _, m in ipairs(notes) do if m:find(s, 1, true) then n = n + 1 end end
  return n
end
local function feed(keys)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "mx", false)
end
local function bufname() return vim.api.nvim_buf_get_name(0) end
local function map_win()
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_get_buf(w) == ui.buf then return w end
  end
end
local function focus_map() vim.api.nvim_set_current_win(map_win()) end
local function to_box(id)
  local r = renderer.rows_of(ui.cache, id)
  vim.api.nvim_win_set_cursor(map_win(), { r[1] + 1, r.starts[r[1] + 1] + 4 })
end

-- ------------------------------------------------------------
-- 1. 設定（§5.1・付録 F）: 既定は "down"、知らない値は既定に戻す
-- ------------------------------------------------------------
t.eq(config.defaults.direction, "down", "既定の値は down")
t.eq(config.setup({}).direction, "down", "書かなければ down")
t.eq(config.setup({ direction = "down" }).direction, "down", "down")
t.eq(config.setup({ direction = "right" }).direction, "right", "right")
t.eq(config.setup({ direction = "auto" }).direction, "auto", "auto")
t.eq(config.setup({ direction = "sideways" }).direction, "down", "知らない値は既定（down）")
t.eq(config.setup({ direction = 3 }).direction, "down", "文字列でない値も既定")
config.setup({})

-- ------------------------------------------------------------
-- 4. キーの一覧（§5.4）: V は v の次
-- ------------------------------------------------------------
local iv, iV
for i, k in ipairs(keymaps.MAP_KEYS) do
  if k[1] == "v" then iv = i elseif k[1] == "V" then iV = i end
end
t.ok(iv ~= nil and iV == iv + 1, "MAP_KEYS の V は v の次（v=" .. tostring(iv) .. " V=" .. tostring(iV) .. "）")
t.eq(keymaps.MAP_KEYS[iV or 1][2], "keymaps.help_dir", "V の説明の鍵")
local help = keymaps.help_lines()
t.ok(vim.tbl_contains(help, "  V        Switch the flow: left→right ↔ top→bottom"), "? の一覧に V の行（en）")
i18n.setup("ja")
t.ok(vim.tbl_contains(keymaps.help_lines(), "  V        流れの向きの切替（横 ↔ 縦）"), "? の一覧に V の行（ja）")
i18n.setup("en")

-- ------------------------------------------------------------
-- 図を開く（既定: open = "tab"）
-- ------------------------------------------------------------
local function fixture(run_id)
  local s = dofile(here .. "/fixtures/state_small.lua")
  if run_id then s.run_id = run_id end
  return { dir = vim.fn.tempname(), sid = s.run_id, state = s }
end
local run = fixture()
ui.open_map(run)
t.ok(ui.buf ~= nil and bufname():find("agentmap://map/", 1, true) ~= nil, "図が開く")
t.eq(vim.fn.maparg("V", "n", false, true).buffer, 1, "V は図のバッファ専用の割り当て")

-- ------------------------------------------------------------
-- 5. 幅の決め方（§5.3）
-- ------------------------------------------------------------
t.eq(#vim.api.nvim_tabpage_list_wins(0), 1, "タブに図だけ")
t.eq(ui.view.width, vim.o.columns - 1, "tab・図だけ → vim.o.columns - 1")
ui.open_detail("a1")
t.eq(#vim.api.nvim_tabpage_list_wins(0), 2, "詳細の窓が同じタブに開く")
t.ok(vim.api.nvim_win_get_width(map_win()) < vim.o.columns - 1, "図の窓は詳細のぶん狭くなる")
ui.refresh({ aux = false })
t.eq(ui.view.width, vim.o.columns - 1, "図と詳細だけ → 今と同じ vim.o.columns - 1（組み替わらない）")
t.eq(ui.map_width(map_win()), vim.o.columns - 1, "map_width も同じ数")
do -- 浮き窓が開いていても、図と詳細だけの扱いのまま
  local fb = vim.api.nvim_create_buf(false, true)
  local fw = vim.api.nvim_open_win(fb, false, { relative = "editor", row = 1, col = 1, width = 20, height = 3 })
  t.eq(ui.map_width(map_win()), vim.o.columns - 1, "図と詳細＋浮き窓 → vim.o.columns - 1 のまま")
  vim.api.nvim_win_close(fw, true)
end
ui.close_aux()
focus_map()

-- 同じタブに利用者がほかの窓を並べる（左に端末などを開いた形）
vim.cmd("leftabove vnew")
local other = vim.api.nvim_get_current_win()
local mw = map_win()
vim.api.nvim_win_set_width(mw, 40)
t.eq(vim.api.nvim_win_get_width(mw), 40, "図の窓を 40 桁にした")
ui.refresh({ aux = false })
t.eq(ui.view.width, 39, "ほかの窓と並べた図の窓 40 桁 → view.width 39")

-- 6. WinResized（headless では画面を描かないので自分では起きない。起きたときと同じに autocmd を流す）
local calls = 0
local orig_layout = graph.layout
graph.layout = function(...)
  calls = calls + 1
  return orig_layout(...)
end
vim.api.nvim_win_set_width(mw, 60)
vim.api.nvim_exec_autocmds("WinResized", {})
t.eq(calls, 1, "境を動かした → graph.layout が 1 回")
t.eq(ui.view.width, 59, "動かしたあとの view.width")
vim.api.nvim_exec_autocmds("WinResized", {})
t.eq(calls, 1, "幅が同じなら描き直さない")
vim.api.nvim_win_set_height(other, 10) -- 高さだけ変わった（幅は同じ）
vim.api.nvim_exec_autocmds("WinResized", {})
t.eq(calls, 1, "高さだけ変わっても描き直さない")

-- ほかの窓がある所で詳細を開く: 詳細の幅は足さず、図の窓の幅 − 1（図が図の窓に収まる）
focus_map()
ui.open_detail("a1")
local mw_now = vim.api.nvim_win_get_width(mw)
vim.api.nvim_exec_autocmds("WinResized", {})
t.eq(ui.view.width, mw_now - 1, "ほかの窓＋図＋詳細 → 図の窓の幅 − 1（" .. mw_now .. " − 1）")
t.eq(ui.map_width(mw), mw_now - 1, "map_width も図の窓の幅 − 1")
-- 浮き窓が開いていても数は変わらない（浮き窓は数えない）
local fbuf = vim.api.nvim_create_buf(false, true)
local fwin = vim.api.nvim_open_win(fbuf, false, { relative = "editor", row = 1, col = 1, width = 20, height = 3 })
t.eq(ui.map_width(mw), mw_now - 1, "浮き窓があっても図の窓の幅 − 1")
ui.close_aux()
focus_map()
-- 詳細を閉じたら元の幅（図の窓の幅 − 1）に戻る
vim.api.nvim_exec_autocmds("WinResized", {})
t.eq(ui.view.width, vim.api.nvim_win_get_width(mw) - 1, "詳細を閉じたら図の窓の幅 − 1 に戻る")
vim.api.nvim_win_close(fwin, true)

-- 再現（レビューの指摘 1）: 端末の右に 60 桁の図、箱 1 つが入る幅で詳細を開く → 描いた図が図の窓に収まる
config.setup({})
vim.api.nvim_win_set_width(mw, 60)
vim.api.nvim_exec_autocmds("WinResized", {})
focus_map()
ui.open_detail("a1")
vim.api.nvim_exec_autocmds("WinResized", {})
local mw_det = vim.api.nvim_win_get_width(mw)
t.ok(mw_det >= 30, "図の窓は箱 1 つが入る幅（" .. mw_det .. "）")
t.eq(ui.layout.dir, "down", "縦向きの図")
t.ok(ui.layout.width <= mw_det, "描いた図の幅 " .. tostring(ui.layout.width) .. " ≤ 図の窓 " .. mw_det)
ui.close_aux()
focus_map()
calls = 0
vim.cmd("only")
vim.api.nvim_exec_autocmds("WinResized", {})
t.eq(calls, 1, "図だけに戻した → 描き直す")
t.eq(ui.view.width, vim.o.columns - 1, "図だけに戻すと vim.o.columns - 1")
graph.layout = orig_layout

-- open = "vsplit": 今のまま（図の窓の幅 − 1。詳細の幅は足さない）
config.setup({ open = "vsplit" })
vim.cmd("leftabove vnew")
vim.api.nvim_win_set_width(map_win(), 50)
ui.refresh({ aux = false })
t.eq(ui.view.width, 49, "vsplit → 図の窓の幅 − 1")
focus_map()
ui.open_detail("a1")
ui.refresh({ aux = false })
t.eq(ui.view.width, vim.api.nvim_win_get_width(map_win()) - 1, "vsplit で詳細を開いても図の窓の幅 − 1（今と同じ）")
ui.close_aux()
focus_map()
vim.cmd("only")
config.setup({})
ui.refresh({ aux = false })

-- ------------------------------------------------------------
-- 2. V（§5.4・付録 F: 既定が縦なので、V で横、もう一度で縦）
-- ------------------------------------------------------------
focus_map()
t.run("V の切り替え", function()
  t.eq(ui.layout.mode, "box", "既定は箱の図")
  t.eq(ui.layout.dir, "down", "既定は縦（layout.dir。L1）")
  notes = {}
  feed("V")
  t.eq(ui.view.direction, "right", "V → right")
  t.eq(ui.view.mode, "box", "V のあとは view.mode = box")
  t.eq(ui.layout.dir, "right", "横向きで描いた")
  t.eq(count_noted("Map flows left to right"), 1, "知らせは 1 回（横）")
  t.eq(#notes, 1, "知らせは 1 行だけ")
  feed("V")
  t.eq(ui.view.direction, "down", "もう一度 V → down")
  t.eq(ui.layout.dir, "down", "縦向きで描いた")
  t.eq(count_noted("Map flows top to bottom"), 1, "知らせは 1 回（縦）")
  feed("v")
  t.eq(ui.layout.mode, "tree", "v で一覧")
  t.eq(ui.view.direction, "down", "v は view.direction を消さない")
  feed("V")
  t.eq({ ui.layout.mode, ui.view.direction }, { "box", "down" }, "一覧で V → 前に選んだ向き（down）の箱の図")
  ui.view.direction = "right"
  feed("v")
  feed("V")
  t.eq({ ui.layout.mode, ui.view.direction, ui.layout.dir }, { "box", "right", "right" }, "一覧で V → 前に選んだ向き（right）")
  -- 何も選んでいない一覧から V → down
  ui.view.direction, ui.view.mode = nil, "tree"
  ui.refresh({ aux = false })
  t.eq(ui.layout.mode, "tree", "一覧にした")
  feed("V")
  t.eq({ ui.layout.mode, ui.view.direction }, { "box", "down" }, "何も選んでいない一覧から V → down")
  -- 設定が right で何も選んでいない図から V → down
  config.setup({ direction = "right" })
  ui.view.direction, ui.view.mode = nil, nil
  ui.refresh({ aux = false })
  t.eq(ui.layout.dir, "right", "設定 right の図は横")
  feed("V")
  t.eq({ ui.view.direction, ui.layout.dir }, { "down", "down" }, "設定 right の図で V → down")
  config.setup({})
end)
-- layout.dir に頼らない分（L1 の前でも確かめられる）
ui.view.direction, ui.view.mode = "down", "tree"
ui.refresh({ aux = false })
notes = {}
ui.toggle_direction()
t.eq({ ui.view.mode, ui.view.direction }, { "box", "down" }, "toggle_direction: 一覧 → 前に選んだ向きの箱の図")
t.eq(#notes, 1, "toggle_direction の知らせは 1 行")
t.eq(notes[1], "AgentMap: Map flows top to bottom", "知らせの文（ui.dir_down）")

-- ------------------------------------------------------------
-- 3. 流れや run を替えても view.direction は残る（§5.4）
-- ------------------------------------------------------------
ui.view.direction = "right"
ui.set_flow("c0ffee02-0000-4000-8000-000000000002")
t.eq(ui.view.direction, "right", "set_flow のあとも残る")
ui.set_flow(nil)
t.eq(ui.view.direction, "right", "流れを戻しても残る")
ui.open_map(fixture("run-direction-other"))
t.eq(ui.view.direction, "right", "別の run を開いても残る")
t.eq(ui.view.root, "ROOT", "run を替えると root は作り直す")
ui.view.direction = "down"
ui.open_map(run)
t.eq(ui.view.direction, "down", "元の run に戻しても残る")

-- ------------------------------------------------------------
-- 7. 縦向きの図で n / Enter / c（§6）
-- ------------------------------------------------------------
ui.view.direction, ui.view.mode = "down", "box"
ui.refresh({ aux = false })
focus_map()
t.run("縦向きの図の操作", function()
  t.eq(ui.layout.dir, "down", "縦向きの図（L1）")
  local want = {}
  for _, id in ipairs(ui.layout.order or {}) do
    if ui.layout.nodes[id] and id ~= "START" and id ~= "END" and id:sub(1, 6) ~= "stage:" then want[#want + 1] = id end
  end
  t.ok(#want >= 4, "箱が 4 つ以上（" .. #want .. "）")
  t.eq(want[1], "ROOT", "order の最初の箱は ROOT")
  to_box("ROOT")
  local nlines = vim.api.nvim_buf_line_count(ui.buf)
  local seen = { ui.current_id() }
  for _ = 2, #want do
    feed("n")
    seen[#seen + 1] = ui.current_id()
  end
  t.eq(seen, want, "n で layout.order の順に進む")
  t.eq(vim.api.nvim_buf_line_count(ui.buf), nlines, "n で行が減らない")
  feed("n")
  t.eq(ui.current_id(), "ROOT", "最後の次は ROOT に戻る")
  to_box("a1")
  feed("<CR>")
  t.ok(bufname():find("agentmap://detail/a1", 1, true) ~= nil, "Enter で詳細: " .. bufname())
  ui.close_aux()
  focus_map()
  to_box("a1")
  feed("c")
  t.ok(bufname():find("agentmap://controls/a1", 1, true) ~= nil, "c で制御の一覧: " .. bufname())
  ui.close_aux()
  focus_map()
end)

-- ------------------------------------------------------------
-- 8. 縦向きの図の光（§4.3。anim.lua は変えない）
-- ------------------------------------------------------------
t.run("縦向きの図の光", function()
  ui.refresh({ aux = false })
  t.eq(ui.layout.dir, "down", "縦向きの図（L1）")
  t.ok(anim._running(), "RUNNING の箱があれば光のタイマーが動く")
  anim.step(true)
  local marks = vim.api.nvim_buf_get_extmarks(ui.buf, renderer.anim_ns, 0, -1, { details = true })
  t.ok(#marks > 0, "光の印がある（" .. #marks .. "）")
  local LINE = {}
  for _, ch in ipairs(vim.fn.split("─│┌┐└┘├┤┬┴┼▼", "\\zs")) do LINE[ch] = true end
  local bad = {}
  for _, m in ipairs(marks) do
    local row, col, d = m[2], m[3], m[4]
    local line = vim.api.nvim_buf_get_lines(ui.buf, row, row + 1, false)[1] or ""
    local cell = line:sub(col + 1, d.end_col)
    if not LINE[cell] then bad[#bad + 1] = ("%d:%d %q"):format(row + 1, col, cell) end
  end
  t.eq(bad, {}, "光の印は全部線の文字の上")
end)

-- ------------------------------------------------------------
-- 9. 横にずれたまま残らない（最終確認の指摘 1）: 図が窓に収まるなら左端を見せる
-- ------------------------------------------------------------
local function leftcol(w) return vim.api.nvim_win_call(w, function() return vim.fn.winsaveview().leftcol end) end
local function set_leftcol(w, n) vim.api.nvim_win_call(w, function() vim.fn.winrestview({ leftcol = n }) end) end
-- 図の幅（見出しの 2 行は凡例なので窓より広くてよい。比べるのは graph が並べた図の幅）
local function widest() return ui.layout.width or 0 end
config.setup({})
ui.close_aux()
focus_map()
vim.cmd("silent! only")
ui.view.direction, ui.view.mode = "down", "box"
vim.cmd("leftabove vnew")
local lc_other = vim.api.nvim_get_current_win()
local lmw = map_win()
vim.api.nvim_win_set_width(lmw, 50)
vim.api.nvim_exec_autocmds("WinResized", {})
ui.refresh({ aux = false })
focus_map()
t.run("V で横にして縦へ戻すと leftcol = 0", function()
  to_box("ROOT")
  feed("n")
  local id = ui.current_id()
  t.ok(id ~= "ROOT" and id ~= nil, "n で子の箱へ（" .. tostring(id) .. "）")
  feed("V")
  t.eq(ui.layout.dir, "right", "横にした")
  -- 画面つきでは、横向きの図が窓より広いので Neovim が横にずらす（headless では描かないので同じ状態を作る）
  if leftcol(lmw) == 0 then set_leftcol(lmw, 4) end
  local row = vim.api.nvim_win_get_cursor(lmw)[1]
  feed("V")
  t.eq(ui.layout.dir, "down", "縦に戻した")
  t.ok(widest() <= vim.api.nvim_win_get_width(lmw), "縦の図は窓に収まる（" .. widest() .. "）")
  t.eq(leftcol(lmw), 0, "縦に戻したら leftcol = 0")
  t.eq(ui.current_id(), id, "カーソルが指す箱は同じ")
  -- 描き直しでカーソルの行を変えない（収まっている図で leftcol だけを戻す）
  set_leftcol(lmw, 3)
  row = vim.api.nvim_win_get_cursor(lmw)[1]
  ui.refresh({ aux = false })
  t.eq(leftcol(lmw), 0, "描き直しでも leftcol = 0")
  t.eq(vim.api.nvim_win_get_cursor(lmw)[1], row, "カーソルの行は変わらない")
  t.eq(ui.current_id(), id, "カーソルが指す箱は変わらない")
end)
t.run("窓が一時的に狭くなった後も leftcol = 0", function()
  vim.api.nvim_win_set_width(lmw, 20)
  vim.api.nvim_exec_autocmds("WinResized", {})
  set_leftcol(lmw, 3)
  vim.api.nvim_win_set_width(lmw, 50)
  vim.api.nvim_exec_autocmds("WinResized", {})
  t.eq(leftcol(lmw), 0, "幅 50 に戻したら leftcol = 0")
end)
t.run("図が窓より広いときは leftcol を触らない", function()
  ui.view.direction = "right"
  ui.refresh({ aux = false })
  t.ok(widest() > vim.api.nvim_win_get_width(lmw), "横向きの図は窓より広い（" .. widest() .. "）")
  -- カーソルを右の方の列に置いてから横にずらす（カーソルが画面の外に出ないように）
  local line = vim.api.nvim_buf_get_lines(ui.buf, 5, 6, false)[1] or ""
  pcall(vim.api.nvim_win_set_cursor, lmw, { 6, math.min(#line, 60) })
  set_leftcol(lmw, 20)
  local before = leftcol(lmw)
  t.ok(before > 0, "横にずらした（" .. before .. "）")
  ui.refresh({ aux = false })
  t.eq(leftcol(lmw), before, "描き直しても leftcol はそのまま")
  ui.view.direction = "down"
  ui.refresh({ aux = false })
end)

-- ------------------------------------------------------------
-- 10. 詳細を閉じたら図の窓の幅を戻す・開いた間も図が 1 列は見える（最終確認の指摘 2）
-- ------------------------------------------------------------
local function setup_side(width)
  ui.close_aux()
  focus_map()
  vim.cmd("silent! only")
  vim.cmd("leftabove vnew")
  vim.api.nvim_win_set_width(map_win(), width)
  vim.api.nvim_exec_autocmds("WinResized", {})
  focus_map()
  return map_win()
end
local function mwidth() return vim.api.nvim_win_get_width(map_win()) end
t.ok(ui.min_map_width() >= 31, "図の窓の 1 列ぶんの幅（" .. ui.min_map_width() .. "）")
t.run("ほかの窓＋幅 50 の図 → 詳細を開いて閉じると 50", function()
  setup_side(50)
  t.eq(mwidth(), 50, "開く前 50")
  ui.open_detail("a1")
  vim.api.nvim_exec_autocmds("WinResized", {})
  t.ok(mwidth() >= ui.min_map_width(), "開いた間も 1 列ぶん以上（" .. mwidth() .. "）")
  ui.close_aux()
  vim.api.nvim_exec_autocmds("WinResized", {})
  t.eq(mwidth(), 50, "閉じたら 50")
  t.eq(ui.view.width, 49, "view.width も 49")
end)
t.run("open = vsplit でも 50 に戻る", function()
  config.setup({ open = "vsplit" })
  setup_side(50)
  ui.open_detail("a1")
  ui.close_aux()
  t.eq(mwidth(), 50, "vsplit: 閉じたら 50")
  config.setup({})
end)
t.run("noequalalways でも開いた間は 1 列ぶん以上", function()
  vim.o.equalalways = false
  setup_side(50)
  ui.open_detail("a1")
  vim.api.nvim_exec_autocmds("WinResized", {})
  t.ok(mwidth() >= ui.min_map_width(), "noequalalways: 開いた間 " .. mwidth())
  t.ok(ui.layout.width <= mwidth(), "描いた図は窓に収まる")
  ui.close_aux()
  t.eq(mwidth(), 50, "noequalalways: 閉じたら 50")
  vim.o.equalalways = true
end)
t.run("詳細を開いた間に利用者が幅を変えたら、その幅を尊重", function()
  setup_side(50)
  ui.open_detail("a1")
  vim.api.nvim_win_set_width(map_win(), 70)
  vim.api.nvim_exec_autocmds("WinResized", {})
  ui.close_aux()
  t.eq(mwidth(), 70, "利用者が選んだ 70 のまま")
end)
t.run("詳細の中身を替えてから閉じても最初の幅", function()
  setup_side(50)
  ui.open_detail("a1")
  ui.open_detail("a2")
  t.ok(bufname():find("agentmap://detail/a2", 1, true) ~= nil, "詳細が a2 に替わった")
  ui.close_aux()
  t.eq(mwidth(), 50, "閉じたら 50")
end)
t.run("タブに図と詳細だけのときは今までと同じ", function()
  ui.close_aux()
  focus_map()
  vim.cmd("silent! only")
  ui.refresh({ aux = false })
  t.eq(mwidth(), vim.o.columns, "開く前 " .. vim.o.columns)
  ui.open_detail("a1")
  vim.api.nvim_exec_autocmds("WinResized", {})
  t.eq(mwidth(), vim.o.columns - 90 - 1, "開いた間は詳細 90 と境 1 を引いた幅")
  t.eq(ui.view.width, vim.o.columns - 1, "view.width は vim.o.columns - 1")
  ui.close_aux()
  t.eq(mwidth(), vim.o.columns, "閉じたら " .. vim.o.columns)
  t.eq(ui.view.width, vim.o.columns - 1, "view.width は vim.o.columns - 1")
end)
ui.close_aux()
focus_map()
vim.cmd("silent! only")

anim.stop()
ui.close()
t.done()
